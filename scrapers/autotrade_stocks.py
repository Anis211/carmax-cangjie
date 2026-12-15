# autotrade_get_stocks.py
from scrapy.utils.reactor import install_reactor
install_reactor("twisted.internet.asyncioreactor.AsyncioSelectorReactor")

import scrapy
import json
import sys
from scrapy.crawler import CrawlerProcess


SLICE = 2000  # safe log slice (not printed)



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

class AutotradeStocksSpider(scrapy.Spider):
    name = "autotrade_stocks_spider"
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
        items_json="",
        strict="1",
        check_transit="1",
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
        self.items_json = items_json
        self.strict = 1 if str(strict) == "1" else 0
        self.check_transit = 1 if str(check_transit) == "1" else 0

        # individual cookies
        self.ddg8 = ddg8
        self.ddg9 = ddg9
        self.ddg10 = ddg10
        self.ddg1 = ddg1
        self.lang = lang
        self.sessid = sessid
        self.series = series
        self.logindt = logindt

        self.referer = (
            referer
            or "https://sklad.autotrade.kz/search/?type=article&q=CRG-32&mode=by_full_article&page=1&limit=20&cross=1&replace=1&bycross=0&related=1"
        )
        self._emitted = False

    # ---------- helpers ----------
    def _emit_once(self, payload):
        if getattr(self, "_emitted", False):
            return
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
            "login": "artyr_kz@mail.ru",
            "logindt": self.logindt,
            "currency_rus": "KZT",
        }
        return {k: v for k, v in cookies.items() if v}


    def _payload(self):
        """Form the 'data' field."""
        try:
            items = json.loads(self.items_json) if self.items_json.strip() else {}
        except Exception:
            items = {}

        body = {
            "auth_key": self.auth_key,
            "method": "getStocksAndPrices",
            "params": {
                "items": items,
                "strict": self.strict,
                "checkTransit": self.check_transit,
            },
        }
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
            self._emit_once({"ok": False, "status": response.status, "raw": text[:SLICE]})
            return
        self._emit_once(data)


# -------- runner --------
if __name__ == "__main__":
    # argv:
    # 1: auth_key
    # 2: items_json
    # 3: strict
    # 4: check_transit
    # 5: __ddg8_
    # 6: __ddg9_
    # 7: __ddg10_
    # 8: __ddg1_
    # 9: lang
    # 10: sessid
    # 11: referer (optional)
    auth_key       = sys.argv[1] if len(sys.argv) > 1 else ":auth_key"
    items_json     = sys.argv[2] if len(sys.argv) > 2 else '{"95218372":{"GENERAL MOTORS":1},"CRG-32":{"CTR":1},"CR0121":{"CTR":1},"BKSR0064":{"BAIKOR":1},"HSSR0018":{"HOSU":1},"DE-AX-13822":{"MOOG":1},"ST-95218372":{"SAT":1},"ST-95218371":{"SAT":1}}'
    strict         = sys.argv[3] if len(sys.argv) > 3 else "1"
    check_transit  = sys.argv[4] if len(sys.argv) > 4 else "1"
    ddg8           = sys.argv[5] if len(sys.argv) > 5 else "tg6XShENDKv3Z761"
    ddg9           = sys.argv[6] if len(sys.argv) > 6 else "103.223.122.211"
    ddg10          = sys.argv[7] if len(sys.argv) > 7 else "1762837557"
    ddg1           = sys.argv[8] if len(sys.argv) > 8 else "cnpyANxATrv1n8OAjTKM"
    lang           = sys.argv[9] if len(sys.argv) > 9 else "ru"
    sessid         = sys.argv[10] if len(sys.argv) > 10 else "deq5ubah4rn0jk97l2qokjmg87"
    series         = sys.argv[11] if len(sys.argv) > 11 else "ff78a1f926e854884394df7f1576e999"
    logindt        = sys.argv[12] if len(sys.argv) > 12 else "2025-11-11"
    referer        = sys.argv[13] if len(sys.argv) > 13 else ""

    import logging
    logging.getLogger("scrapy").propagate = False
    logging.getLogger("scrapy").disabled = True
    logging.getLogger().setLevel(logging.CRITICAL)

    process = CrawlerProcess({'TELNETCONSOLE_ENABLED': False})
    process.crawl(
        AutotradeStocksSpider,
        auth_key=auth_key,
        items_json=items_json,
        strict=strict,
        check_transit=check_transit,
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
