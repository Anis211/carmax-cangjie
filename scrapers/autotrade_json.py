# autotrade_search.py
from scrapy.utils.reactor import install_reactor
install_reactor("twisted.internet.asyncioreactor.AsyncioSelectorReactor")

import scrapy
import json
import sys
from scrapy.crawler import CrawlerProcess
import logging

# Safe log slice (not printed to stdout, used for internal error handling if needed)
SLICE = 2000  


def _body_text(response):
    """The body as text. Autotrade serves cp1251 without always saying so, and
    Scrapy's guess turns its Russian error messages into mojibake: try UTF-8
    strictly, then cp1251."""
    body = getattr(response, "body", b"") or b""
    for encoding in ("utf-8", "cp1251"):
        try:
            return body.decode(encoding)
        except UnicodeDecodeError:
            continue
    return body.decode("utf-8", "replace")

class AutotradeSearchSpider(scrapy.Spider):
    name = "autotrade_search_spider"
    custom_settings = {
        # Иначе HttpErrorMiddleware молча отбрасывает 403 от DDoS-Guard,
        # parse_result не вызывается, процесс отдаёт пустой stdout, и Node
        # трактует постоянную блокировку как временный сбой. См. autotrade_auth.py.
        "HTTPERROR_ALLOW_ALL": True,
        "USER_AGENT": (
            "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) "
            "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36"
        ),
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "DOWNLOAD_DELAY": 0.5,
    }

    def __init__(
        self,
        auth_key=":auth_key",
        q="CRG-32",  # Default search query
        ddg8="",
        ddg9="",
        ddg10="",
        ddg1="",
        lang="ru",
        sessid="",
        series="",
        logindt='',
        referer="",
        *args, **kwargs
    ):
        super().__init__(*args, **kwargs)
        self.auth_key = auth_key
        self.q = q

        # Individual cookies
        self.ddg8 = ddg8
        self.ddg9 = ddg9
        self.ddg10 = ddg10
        self.ddg1 = ddg1
        self.lang = lang
        self.sessid = sessid
        self.series = series
        self.logindt = logindt

        # Construct a referer that looks like a real user search
        self.referer = (
            referer
            or f"https://sklad.autotrade.kz/search/?type=article&q={self.q}&mode=by_full_article&page=1&limit=20&cross=1&replace=1&bycross=0&related=1"
        )
        self._emitted = False

    # ---------- helpers ----------
    def _emit_once(self, payload):
        if getattr(self, "_emitted", False):
            return
        # IMPORTANT: Write strictly JSON to stdout so Node.js can parse it
        sys.stdout.buffer.write(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
        self._emitted = True

    def _url(self):
        return "https://sklad.autotrade.kz/api_proxy.php"

    def _headers(self):
        return {
            "Accept": "application/json, text/javascript, */*; q=0.01",
            "Accept-Language": "ru,en;q=0.9",
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "Origin": "https://sklad.autotrade.kz",
            "Referer": self.referer,
            "User-Agent": self.settings.get("USER_AGENT"),
            "X-Requested-With": "XMLHttpRequest",
        }

    def _cookies(self):
        cookies = {
            "__ddg8_": self.ddg8,
            "__ddg9_": self.ddg9,
            "__ddg10_": self.ddg10,
            "__ddg1_": self.ddg1,
            "lang": self.lang,
            "sessid": self.sessid,
            "series": self.series,
            "login": "artyr_kz@mail.ru", # Default login from your context
            "logindt": self.logindt,
            "currency_rus": "KZT",
            "jscss_refresh_last_time": "1763521693" # Added from your cookies
        }
        # Filter out empty cookies to be safe
        return {k: v for k, v in cookies.items() if v}

    def _payload(self):
        """
        Constructs the 'getItemsByQuery' payload.
        """
        body = {
            "auth_key": self.auth_key,
            "method": "getItemsByQuery",
            "params": {
                "q": self.q,
                "mode": "by_full_article",
                "page": 1,
                "limit": 20,
                "cross": 1,
                "replace": 1,
                "bycross": 0,
                "related": 1
            },
            "search_requests": "article"
        }
        
        # The API expects the JSON object to be stringified inside the 'data' form field
        return {"data": json.dumps(body, ensure_ascii=False)}

    # ---------- flow ----------
    def start_requests(self):
        yield scrapy.FormRequest(
            url=self._url(),
            headers=self._headers(),
            cookies=self._cookies(),
            formdata=self._payload(),
            method="POST",
            callback=self.parse_result,
            errback=self._errback,
            dont_filter=True,
        )

    def _errback(self, failure):
        # DNS, TLS and dropped connections never reach a response callback.
        # Without this they still exit with empty stdout -- the exact
        # "silence looks transient" shape HTTPERROR_ALLOW_ALL was added to kill.
        self._emit_once({
            "ok": False,
            "error": "request_failed",
            "retryable": True,
            "detail": str(failure)[:500],
        })

    def parse_result(self, response):
        # С HTTPERROR_ALLOW_ALL не-2xx теперь доходит сюда, а не исчезает.
        # Server и фрагмент тела нужны, чтобы isPermanentVendorError() на
        # стороне Node опознал WAF и не повторял запрос.
        if not (200 <= response.status < 300):
            server = response.headers.get("Server", b"")
            self._emit_once({
                "ok": False,
                "error": "http_error",
                # 5xx: worth another attempt. 4xx: a verdict. See autotrade_auth.py.
                "retryable": response.status >= 500,
                "status": response.status,
                "url": response.url,
                "server": server.decode("utf-8", "replace") if isinstance(server, (bytes, bytearray)) else str(server),
                "body_snippet": _body_text(response)[:500],
            })
            return
        text = _body_text(response)
        try:
            data = json.loads(text)
        except Exception:
            # If JSON parsing fails, return the raw text status
            self._emit_once({"ok": False, "status": response.status, "raw": text[:SLICE]})
            return
        self._emit_once(data)


# -------- runner --------
if __name__ == "__main__":
    # Argument Mapping:
    # 1: auth_key
    # 2: q (Search Query)
    # 3: __ddg8_
    # 4: __ddg9_
    # 5: __ddg10_
    # 6: __ddg1_
    # 7: lang
    # 8: sessid
    # 9: series
    # 10: logindt
    # 11: referer

    # Default values extracted from your provided JSON
    auth_key        = sys.argv[1] if len(sys.argv) > 1 else ":auth_key"
    q               = sys.argv[2] if len(sys.argv) > 2 else "CRG-32"
    
    # Cookies from your provided JSON
    ddg8            = sys.argv[3] if len(sys.argv) > 3 else "5a0zPwNpy82t7lhT"
    ddg9            = sys.argv[4] if len(sys.argv) > 4 else "123.138.107.3"
    ddg10           = sys.argv[5] if len(sys.argv) > 5 else "1763585193"
    ddg1            = sys.argv[6] if len(sys.argv) > 6 else "xu64035pkFmwT3b7zaAh"
    lang            = sys.argv[7] if len(sys.argv) > 7 else "ru"
    sessid          = sys.argv[8] if len(sys.argv) > 8 else "nph224ghe9e76pbvnklaa49p07"
    series          = sys.argv[9] if len(sys.argv) > 9 else "" 
    logindt         = sys.argv[10] if len(sys.argv) > 10 else "2025-11-19"
    referer         = sys.argv[11] if len(sys.argv) > 11 else ""

    # Mute Scrapy logging to ensure clear JSON output
    logging.getLogger("scrapy").propagate = False
    logging.getLogger("scrapy").disabled = True
    logging.getLogger().setLevel(logging.CRITICAL)

    process = CrawlerProcess({'TELNETCONSOLE_ENABLED': False})
    process.crawl(
        AutotradeSearchSpider,
        auth_key=auth_key,
        q=q,
        ddg8=ddg8,
        ddg9=ddg9,
        ddg10=ddg10,
        ddg1=ddg1,
        lang=lang,
        sessid=sessid,
        series=series,
        logindt=logindt,
        referer=referer,
    )
    process.start()