import json
import logging
import os
import sys
from urllib.parse import urlencode

import scrapy
from scrapy import signals


_EMITTED = False


def emit(payload: dict) -> None:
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


SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(SCRIPT_DIR)
# Overridable so tests can run a different captured Product/Crosses response
# (e.g. one that mixes crossTypes) through the exact production collector
# without touching the default capture other assertions depend on.
ALL_CROSSES_FIXTURE = os.environ.get(
    "ROSSKO_CROSSES_FIXTURE",
    os.path.join(REPO_ROOT, "tests", "fixtures", "rossko-crosses-allcrosses.sample.json"),
)


def emit_fixture_file_case() -> None:
    """ROSSKO_CONTRACT_CASE=fixture_file: run the captured production
    Product/Crosses response through the exact production collector, so the
    "analogs come from allCrosses" contract is asserted without the network.
    """
    try:
        with open(ALL_CROSSES_FIXTURE, "r", encoding="utf-8") as fh:
            fixture = json.load(fh)
        data = fixture.get("data")
        crosses = collect_crosses(data)
    except Exception:
        emit(error_payload("unexpected", False))
        return

    emit({
        "ok": True,
        "analogs": [
            {
                "article": cross.get("partNumber"),
                "brand": cross.get("brandName"),
                "guid": cross.get("guid"),
            }
            for cross in crosses
        ],
        "bucketCounts": {
            "allCrosses": len(data.get("allCrosses") or []),
            "crosses": len(data.get("crosses") or []),
        },
    })


def emit_contract_case(product_id: str) -> None:
    contract_case = os.getenv("ROSSKO_CONTRACT_CASE", "")
    if contract_case == "fixture_file":
        emit_fixture_file_case()
        return
    payloads = {
        "success": {
            "ok": True,
            "analogs": [
                {
                    "original_id": product_id,
                    "article": "OFFLINE-ANALOG",
                    "brand": "ROSSKO",
                    "name": "Offline contract analog",
                    "cross_type": "analog",
                    "guid": "contract-analog-guid",
                    "stocks": [
                        {
                            "basePrice": 1000,
                            "name": "Offline warehouse",
                            "tariffDeliveryTimingWithTimezone": {
                                "start": "2026-07-18T09:00:00+05:00",
                                "end": "2026-07-18T18:00:00+05:00",
                            },
                        }
                    ],
                    "source": "crosses_api",
                }
            ],
        },
        "empty": {"ok": True, "analogs": []},
        "retryable_network": error_payload("network", True),
        "nonretryable_http": error_payload("unexpected", False),
    }
    emit(
        payloads.get(
            contract_case,
            error_payload("invalid_contract_case", False),
        )
    )


def _cross_key(cross: dict) -> str:
    """Dedupe identity for a Crosses entry: its own guid when present, else the
    brand + part number pair."""
    guid = str(cross.get("guid") or "").strip()
    if guid:
        return f"guid:{guid}"
    brand = str(cross.get("brandName") or "").strip().casefold()
    part_number = str(cross.get("partNumber") or "").strip().casefold()
    return f"bp:{brand}:{part_number}"


# `allCrosses`/`crosses` mix genuine interchangeable analogs (crossType
# Replacement, and PairDetail -- the same part's opposite-side sibling) with
# entries whose crossType is IncludedInAggregate: a sub-component of the
# searched assembly (e.g. a control arm's bushing), not something a customer
# can swap in for the whole arm. Surfacing those as "analogs" of the arm sold
# a different repair than the customer asked for, so only the allow-listed
# types are collected -- an unrecognized crossType is dropped rather than
# assumed compatible.
_GENUINE_ANALOG_CROSS_TYPES = {"replacement", "pairdetail"}


def _is_genuine_analog_cross(cross: dict) -> bool:
    cross_type = str(cross.get("crossType") or "").strip().casefold()
    return cross_type in _GENUINE_ANALOG_CROSS_TYPES


def collect_crosses(data: dict) -> list:
    """Return the analog entries of a Product/Crosses response.

    `allCrosses` is the complete analog list the ns.rossko.ru front end renders
    -- `crosses` is only the subset Rossko itself stocks, which is why this
    bridge used to under-report analogs. `allCrosses` is read first and any
    `crosses` entry it does not already contain is appended, so the result can
    never be smaller than the previous behavior even if a future response
    inverts the relationship between the two buckets.
    """
    result = []
    seen = set()
    for bucket in ("allCrosses", "crosses"):
        entries = data.get(bucket)
        if not isinstance(entries, list):
            continue
        for cross in entries:
            if not isinstance(cross, dict):
                continue
            if not _is_genuine_analog_cross(cross):
                continue
            key = _cross_key(cross)
            if key in seen:
                continue
            seen.add(key)
            result.append(cross)
    return result


def mask_headers(headers: dict) -> dict:
    masked = dict(headers or {})
    for key in list(masked):
        if any(part in str(key).lower() for part in ("auth", "token", "cookie", "session")):
            value = str(masked[key])
            masked[key] = value[:6] + "..." + value[-4:] if len(value) > 10 else "********"
    return masked


class RosskoCrossesSpider(scrapy.Spider):
    name = "rossko_crosses_spider"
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

    def __init__(self, product_id="", auth_session="", *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.product_id = product_id or ""
        self.auth_session = auth_session or ""

    async def start(self):
        params = {
            "CurrencyCode": "398",
            "uin": "",
            "extendedCrosses": "false",
            "includeRepairKits": "false",
            "tariffTimings": "true",
            "filterBySelectedStock": "",
            "newCart": "true",
            "addressGuid": os.getenv(
                "ROSSKO_ADDRESS_GUID", "432e97fb-61a7-2fb8-4cf8-167af30cc583"
            ),
            "deliveryType": "000000002",
            "searchByCategory": "true",
        }
        headers = {
            "User-Agent": self.custom_settings["USER_AGENT"],
            "Accept": "*/*",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": "https://ns.rossko.ru/",
            "Origin": "https://ns.rossko.ru",
            "Authorization-Domain": "https://ns.rossko.ru",
            "Authorization-Session": self.auth_session,
            # The live ns.rossko.ru front end always identifies itself with
            # Source: frontend on Product/* calls (rossko_productcard.py sends
            # it too). Omitting it made this the only Crosses caller that did
            # not match the captured browser request.
            "Source": "frontend",
            "Sec-Fetch-Site": "same-site",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Dest": "empty",
        }
        url = f"https://productcard.rossko.ru/api/Product/Crosses/{self.product_id}?{urlencode(params)}"
        self.logger.debug("Prepared crosses request url=%s headers=%s", url, mask_headers(headers))
        yield scrapy.Request(url=url, headers=headers, callback=self.parse_crosses, errback=self.on_request_error, dont_filter=True)

    def on_request_error(self, failure):
        self.logger.error("Crosses request failed: %s", failure.getErrorMessage())
        emit(error_payload("network", True))

    def parse_crosses(self, response):
        self.logger.debug("Crosses API status=%s headers=%s", response.status, mask_headers(dict(response.headers)))
        if not 200 <= response.status < 300:
            emit(classify_http_status(response.status))
            return
        try:
            data = json.loads(response.text)
            if not isinstance(data, dict):
                raise ValueError("crosses payload must be an object")
            crosses = collect_crosses(data)
            result = [
                {
                    "original_id": self.product_id,
                    "article": cross.get("partNumber"),
                    "brand": cross.get("brandName"),
                    "name": cross.get("goodsName"),
                    "cross_type": cross.get("crossType"),
                    "guid": cross.get("guid"),
                    "market_group_name": cross.get("marketGroupName"),
                    "stocks": cross.get("stocks", []) or [],
                    "source": "crosses_api",
                }
                for cross in crosses
            ]
            self.logger.info(
                "Extracted %d analog(s) for %r (allCrosses=%d, crosses=%d)",
                len(result),
                self.product_id,
                len(data.get("allCrosses") or []),
                len(data.get("crosses") or []),
            )
            emit({"ok": True, "analogs": result})
        except json.JSONDecodeError as exc:
            self.logger.error("JSON decode error: %s", exc)
            emit(error_payload("unexpected", False))
        except Exception as exc:
            self.logger.exception("Unexpected parsing error: %s", exc)
            emit(error_payload("unexpected", False))


settings = {
    "USER_AGENT": RosskoCrossesSpider.custom_settings["USER_AGENT"],
    "LOG_LEVEL": "ERROR",
    "ROBOTSTXT_OBEY": False,
    "TELNETCONSOLE_ENABLED": False,
    "DOWNLOAD_DELAY": 1,
    "DOWNLOAD_TIMEOUT": 30,
}


def main() -> None:
    if len(sys.argv) < 2 or not sys.argv[1].strip():
        emit(error_payload("missing_args", False))
        return
    product_id = sys.argv[1].strip()
    if os.getenv("ROSSKO_CONTRACT_TEST") == "1":
        emit_contract_case(product_id)
        return
    import scrapy as scrapy_package

    version = tuple(int(part) for part in scrapy_package.__version__.split(".")[:2])
    if version < (2, 13):
        emit(error_payload("unexpected", False))
        return
    auth_session = os.getenv("ROSSKO_AUTH_SESSION", "")
    from scrapy.crawler import CrawlerProcess

    logging.getLogger("scrapy").propagate = False
    logging.getLogger("scrapy").disabled = True
    logging.getLogger().setLevel(logging.CRITICAL)
    process = CrawlerProcess(settings)
    process.crawl(RosskoCrossesSpider, product_id=product_id, auth_session=auth_session)
    process.start()
    if not _EMITTED:
        emit(error_payload("network", True))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"rossko_analogs failed: {exc}", file=sys.stderr)
        emit(error_payload("unexpected", False))
