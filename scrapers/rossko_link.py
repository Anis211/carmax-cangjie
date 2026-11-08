import json
import logging
import os
import sys
import time
from urllib.parse import urlencode

import scrapy
from scrapy import signals


_EMITTED = False


def emit(payload: dict) -> None:
    """Write the process contract exactly once, leaving diagnostics on stderr."""
    global _EMITTED
    if _EMITTED:
        return
    _EMITTED = True
    sys.stdout.buffer.write(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
    sys.stdout.buffer.write(b"\n")
    sys.stdout.flush()


def error_payload(error: str, retryable: bool) -> dict:
    return {"ok": False, "error": error, "retryable": retryable}


def classify_http_status(status: int) -> dict:
    if status in (401, 403):
        return error_payload("auth_expired", False)
    if status == 429:
        return error_payload("rate_limited", True)
    if status >= 500:
        return error_payload("network", True)
    return error_payload("unexpected", False)


def emit_contract_case(article: str) -> None:
    contract_case = os.getenv("ROSSKO_CONTRACT_CASE", "")
    payloads = {
        "success": {
            "ok": True,
            "products": [
                {
                    "name": "Offline contract part",
                    "brand": "ROSSKO",
                    "id": "contract-product-id",
                    "article": article,
                }
            ],
        },
        "empty": {"ok": True, "products": []},
        "retryable_network": error_payload("network", True),
        "nonretryable_http": error_payload("unexpected", False),
    }
    emit(
        payloads.get(
            contract_case,
            error_payload("invalid_contract_case", False),
        )
    )


def mask_headers(headers: dict) -> dict:
    """Return a copy of headers with sensitive values masked."""
    if not headers:
        return {}
    masked = dict(headers)
    for key in list(masked.keys()):
        if any(part in str(key).lower() for part in ("auth", "token", "cookie", "session")):
            value = str(masked[key])
            masked[key] = value[:6] + "..." + value[-4:] if len(value) > 10 else "********"
    return masked


class RosskoSpider(scrapy.Spider):
    name = "rossko_spider"
    custom_settings = {
        "LOG_LEVEL": "DEBUG",
        "LOG_STDOUT": False,
        "ROBOTSTXT_OBEY": False,
        "DOWNLOAD_DELAY": 1,
        "DOWNLOAD_TIMEOUT": 30,
        "RETRY_ENABLED": True,
        "RETRY_TIMES": 2,
        "HTTPERROR_ALLOW_ALL": True,
        "USER_AGENT": (
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
            "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
        ),
    }

    def __init__(self, candidates=None, auth_session: str = "", *args, **kwargs):
        super().__init__(*args, **kwargs)
        if isinstance(candidates, str):
            candidates = candidates.split("|")
        self.candidates = [str(value).strip() for value in (candidates or []) if str(value).strip()]
        self.candidate_index = 0
        self.article_number = self.candidates[0] if self.candidates else ""
        self.auth_session = auth_session or ""
        self._t0 = None
        self._requests_made = 0
        self._responses_ok = 0
        self._responses_err = 0
        self.logger.debug("Initialized RosskoSpider with %d candidate(s)", len(self.candidates))

    @classmethod
    def from_crawler(cls, crawler, *args, **kwargs):
        spider = super().from_crawler(crawler, *args, **kwargs)
        crawler.signals.connect(spider.spider_opened, signal=signals.spider_opened)
        crawler.signals.connect(spider.spider_closed, signal=signals.spider_closed)
        return spider

    def spider_opened(self, spider):
        self._t0 = time.time()
        self.logger.debug("Spider opened: %s", spider.name)

    def spider_closed(self, spider):
        elapsed = (time.time() - self._t0) if self._t0 else 0.0
        self.logger.debug(
            "Spider closed: %s | duration=%.3fs, requests=%d, responses_ok=%d, responses_err=%d",
            spider.name,
            elapsed,
            self._requests_made,
            self._responses_ok,
            self._responses_err,
        )

    def _request_for_candidate(self, index: int):
        self.candidate_index = index
        self.article_number = self.candidates[index]

        params = {
            "searchString": self.article_number,
            "CurrencyCode": "398",
            "tariffTimings": "true",
            "addressGuid": os.getenv(
                "ROSSKO_ADDRESS_GUID", "432e97fb-61a7-2fb8-4cf8-167af30cc583"
            ),
            "deliveryType": "000000002",
            "newCart": "true",
            "isFullTextSearch": "false",
            "sid": os.getenv("ROSSKO_SID", "9d4ef8b18226f3324534a1c40f136918"),
            "oemCatalog": "true",
        }
        headers = {
            "User-Agent": (
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
            ),
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": "https://ns.rossko.ru/",
            "Origin": "https://ns.rossko.ru",
            "Authorization-Domain": "https://ns.rossko.ru",
            "Authorization-Session": self.auth_session,
            "Sec-Fetch-Site": "same-site",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Dest": "empty",
        }
        url = f"https://searchresult.rossko.ru/api/Search?{urlencode(params)}"
        safe_headers = mask_headers(headers)
        self.logger.debug("Prepared request url=%s", url)
        self.logger.debug("Request params=%s", params)
        self.logger.debug("Request headers=%s", safe_headers)

        self._requests_made += 1
        return scrapy.Request(
            url=url,
            headers=headers,
            callback=self.parse_api_response,
            errback=self.on_request_error,
            dont_filter=True,
            meta={
                "t_req": time.time(),
                "desc": "search_api",
                "sanitized_headers": safe_headers,
            },
        )

    def start_requests(self):
        if self.candidates:
            yield self._request_for_candidate(0)

    def on_request_error(self, failure):
        request = failure.request
        self._responses_err += 1
        elapsed = time.time() - request.meta.get("t_req", time.time())
        self.logger.error(
            "Request failed (%s): %s | url=%s | elapsed=%.3fs",
            request.meta.get("desc", ""),
            failure.getErrorMessage(),
            request.url,
            elapsed,
        )
        self.logger.debug("Failed request headers=%s", request.meta.get("sanitized_headers"))
        emit(error_payload("network", True))

    def parse_api_response(self, response):
        started_at = response.meta.get("t_req")
        elapsed = (time.time() - started_at) if started_at else -1.0
        self.logger.debug(
            "API response: status=%s | url=%s | elapsed=%.3fs | size=%d bytes",
            response.status,
            response.url,
            elapsed,
            len(response.body or b""),
        )
        self.logger.debug("Response headers=%s", mask_headers(dict(response.headers)))

        if not 200 <= response.status < 300:
            self._responses_err += 1
            self.logger.warning("Non-2xx HTTP status=%s", response.status)
            emit(classify_http_status(response.status))
            return None

        try:
            data = json.loads(response.text)
            search_results = []
            for group in data.get("results", []) or []:
                search_results.extend(group.get("searchResults", []) or [])

            if not search_results:
                self._responses_ok += 1
                next_index = self.candidate_index + 1
                if next_index < len(self.candidates):
                    self.logger.info(
                        "No results for candidate %r; trying candidate %r",
                        self.article_number,
                        self.candidates[next_index],
                    )
                    return self._request_for_candidate(next_index)
                emit({"ok": True, "products": []})
                return None

            products = [
                {
                    "name": (product.get("goodsName") or "").strip(),
                    "brand": (product.get("brandName") or "").strip(),
                    "id": (product.get("id") or "").strip(),
                    "article": (product.get("article") or "").strip(),
                    # Keep OEM stock/delivery details so the caller can show
                    # the requested original part as a purchasable offer.
                    "stocks": product.get("stocks") or [],
                }
                for product in search_results
            ]
            self._responses_ok += 1
            self.logger.info("Extracted %d item(s) for %r", len(products), self.article_number)
            emit({"ok": True, "products": products})
        except json.JSONDecodeError as exc:
            self._responses_err += 1
            self.logger.error("JSON decode error: %s", exc)
            emit(error_payload("unexpected", False))
        except Exception as exc:
            self._responses_err += 1
            self.logger.exception("Unexpected parsing error: %s", exc)
            emit(error_payload("unexpected", False))
        return None


settings = {
    "USER_AGENT": (
        "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/138.0.0.0 Mobile Safari/537.36"
    ),
    "TELNETCONSOLE_ENABLED": False,
    "LOG_ENABLED": False,
    "ROBOTSTXT_OBEY": False,
    "DOWNLOAD_DELAY": 0.8,
    "DOWNLOAD_TIMEOUT": 30,
}


def main() -> None:
    raw_candidates = sys.argv[1] if len(sys.argv) > 1 else ""
    candidates = [value.strip() for value in raw_candidates.split("|") if value.strip()]
    if not candidates:
        emit(error_payload("missing_args", False))
        return

    if os.getenv("ROSSKO_CONTRACT_TEST") == "1":
        emit_contract_case(candidates[0])
        return

    auth_session = os.getenv("ROSSKO_AUTH_SESSION", "")
    from scrapy.crawler import CrawlerProcess

    logging.getLogger("scrapy").propagate = False
    logging.getLogger("scrapy").disabled = True
    logging.getLogger().setLevel(logging.CRITICAL)

    process = CrawlerProcess(settings)
    process.crawl(RosskoSpider, candidates=candidates, auth_session=auth_session)
    process.start()
    if not _EMITTED:
        emit(error_payload("network", True))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"rossko_link failed: {exc}", file=sys.stderr)
        emit(error_payload("unexpected", False))
