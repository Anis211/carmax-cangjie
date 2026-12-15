import os
import sys
import json
import time as _time
import scrapy
from scrapy.crawler import CrawlerProcess

from http.cookies import SimpleCookie
from urllib.parse import urlparse, urlencode
from email.utils import parsedate_to_datetime
from dotenv import load_dotenv

# --- Config ---
BASE = "https://sklad.autotrade.kz"
LOGIN_PAGE_URL = f"{BASE}/"
LOGIN_ENDPOINT = f"{BASE}/login/"

# Загрузка .env.local (как в вашем коде)
load_dotenv(dotenv_path=".env.local")
AUTOTRADE_LOGIN = os.getenv("AUTOTRADE_LOGIN", "")
AUTOTRADE_PASSWORD = os.getenv("AUTOTRADE_PASSWORD", "")

def _now_time_param():
    # Формируем float-подобный time, похожий на ваш пример: 26783.199999809265
    return f"{(int(_time.time()) % 30000) + 0.2:.15f}"


class AutotradeLoginSpider(scrapy.Spider):
    name = "autotrade_login_spider"

    custom_settings = {
        # Без этого Scrapy's HttpErrorMiddleware молча выбрасывает любой не-2xx
        # ответ: parse_warmup не вызывается, _output_json_and_exit не
        # выполняется, процесс завершается с кодом 0 и пустым stdout. Node
        # видит "empty output", считает это временным сбоем и повторяет запрос
        # девять раз. Именно так DDoS-Guard 403 стоил 1m48s в трассе 7c8bf52f.
        # Скрипты rossko_*.py и alatrade_*.py уже используют этот флаг.
        "HTTPERROR_ALLOW_ALL": True,
        "LOG_ENABLED": False,  # чистый stdout
        "USER_AGENT": ("Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) "
                       "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36"),
        "ROBOTSTXT_OBEY": False,
        "DOWNLOAD_DELAY": 0.5,
        "COOKIES_ENABLED": True,
        "TELNETCONSOLE_ENABLED": False,
    }

    # ------------ Cookie helpers (тот же стиль) ------------
    def _init_cookie_store(self):
        if not hasattr(self, "_cookie_index"):
            self._cookie_index = {}  # key: (name, domain, path) -> cookie dict

    def _collect_cookies_from_response(self, response):
        """Парсит Set-Cookie и сохраняет с полными атрибутами."""
        self._init_cookie_store()
        set_cookie_headers = response.headers.getlist("Set-Cookie") or []
        for raw_header in set_cookie_headers:
            raw = raw_header.decode("utf-8") if isinstance(raw_header, (bytes, bytearray)) else str(raw_header)
            sc = SimpleCookie()
            try:
                sc.load(raw)
            except Exception:
                continue
            for name, morsel in sc.items():
                domain = morsel["domain"] or urlparse(response.url).hostname
                path = morsel["path"] or "/"

                expires_str = morsel["expires"] or None
                expires_epoch = None
                if expires_str:
                    try:
                        expires_epoch = int(parsedate_to_datetime(expires_str).timestamp())
                    except Exception:
                        expires_epoch = None

                max_age = None
                if morsel["max-age"]:
                    try:
                        max_age = int(morsel["max-age"])
                    except Exception:
                        max_age = None

                self._cookie_index[(name, domain, path)] = {
                    "name": name,
                    "value": morsel.value,
                    "domain": domain,
                    "path": path,
                    "expires": expires_str,
                    "expires_epoch": expires_epoch,
                    "max_age": max_age,
                    "secure": bool(morsel["secure"]),
                    "http_only": bool(morsel["httponly"]),
                    "same_site": morsel["samesite"] or None,
                    "raw": raw,
                }

    def _cookiejar_simple(self, response):
        """Текущая {name: value} из CookieJar Scrapy."""
        jar = {}
        # Scrapy не отдаёт полностью jar напрямую, поэтому читаем Set-Cookie как минимум
        # и сливаем с тем, что уже есть в request.headers Cookie (если есть)
        # 1) Из Set-Cookie (то, что только что пришло)
        for (_n, _d, _p), c in getattr(self, "_cookie_index", {}).items():
            jar[c["name"]] = c["value"]
        # 2) Из Cookie, который ушёл в запросе (если был)
        cookie_hdr = response.request.headers.get("Cookie")
        if cookie_hdr:
            s = cookie_hdr.decode("utf-8") if isinstance(cookie_hdr, (bytes, bytearray)) else str(cookie_hdr)
            sc = SimpleCookie()
            try:
                sc.load(s)
                for n, m in sc.items():
                    jar.setdefault(n, m.value)
            except Exception:
                pass
        return jar

    def _output_json_and_exit(self, payload):
        """Печатает одну строку JSON и завершает процесс сразу (как у вас)."""
        try:
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        finally:
            os._exit(0)

    def _fail_and_exit(self, stage, response=None, failure=None):
        """Всегда печатает одну строку JSON — даже когда запрос провалился.

        Молчание — худший из возможных ответов: Node не может отличить
        блокировку по IP от падения скрипта от таймаута, все три выглядят
        одинаково ("empty output") и все три считаются повторяемыми.
        Здесь же наружу отдаётся status и заголовок Server, по которым
        isPermanentVendorError() опознаёт DDoS-Guard и прекращает повторы.
        """
        # 5xx is the server having a bad minute and IS worth another attempt;
        # only a 4xx block is a verdict. Before HTTPERROR_ALLOW_ALL every
        # non-2xx produced empty stdout and got retried by accident, so this
        # distinction now has to be made on purpose.
        retryable = False
        if response is not None and response.status >= 500:
            retryable = True
        payload = {
            "ok": False,
            "stage": stage,
            "error": "http_error" if response is not None else "request_failed",
            "retryable": retryable,
        }
        if response is not None:
            server = response.headers.get("Server", b"")
            payload.update({
                "status": response.status,
                "url": response.url,
                "server": server.decode("utf-8", "replace") if isinstance(server, (bytes, bytearray)) else str(server),
                # Достаточно, чтобы увидеть маркеры WAF, но не столько, чтобы
                # завалить лог целой HTML-страницей ошибки.
                "body_snippet": response.text[:500],
            })
        if failure is not None:
            payload["detail"] = str(failure)[:500]
        self._output_json_and_exit(payload)

    def _errback(self, failure):
        # Сюда приходят DNS, TLS и оборванные соединения — то, что вообще не
        # доходит до ответа. Раньше они тоже давали пустой stdout.
        self._fail_and_exit("transport", failure=failure)

    # ------------ Flow ------------
    def start_requests(self):
        # Разрешаем CLI-переопределение логина/пароля/time
        self.login = (sys.argv[1] if len(sys.argv) > 1 else AUTOTRADE_LOGIN) or ""
        self.password = (sys.argv[2] if len(sys.argv) > 2 else AUTOTRADE_PASSWORD) or ""
        self.time_param = sys.argv[3] if len(sys.argv) > 3 else _now_time_param()

        # 1) Тёплый GET
        yield scrapy.Request(
            url=LOGIN_PAGE_URL,
            headers=self._get_headers_for_get(),
            callback=self.parse_warmup,
            errback=self._errback,
            dont_filter=True,
        )

    def _get_headers_for_get(self):
        return {
            "Accept": "*/*",
            "Referer": LOGIN_PAGE_URL,
            "Sec-Ch-Ua": '"Not)A;Brand";v="8", "Chromium";v="138", "YaBrowser";v="25.8", "Yowser";v="2.5"',
            "Sec-Ch-Ua-Mobile": "?1",
            "Sec-Ch-Ua-Platform": '"Android"',
            "User-Agent": self.custom_settings["USER_AGENT"],
        }

    def _get_headers_for_post(self):
        return {
            "Accept": "*/*",
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "Referer": LOGIN_PAGE_URL,
            "Sec-Ch-Ua": '"Not)A;Brand";v="8", "Chromium";v="138", "YaBrowser";v="25.8", "Yowser";v="2.5"',
            "Sec-Ch-Ua-Mobile": "?1",
            "Sec-Ch-Ua-Platform": '"Android"',
            "User-Agent": self.custom_settings["USER_AGENT"],
            "X-Requested-With": "XMLHttpRequest",
        }

    def parse_warmup(self, response):
        # С HTTPERROR_ALLOW_ALL сюда теперь доходит и 403 — раньше он просто
        # исчезал, и этот метод не вызывался вовсе.
        if not (200 <= response.status < 300):
            self._fail_and_exit("warmup", response=response)
        # собрать Set-Cookie
        self._collect_cookies_from_response(response)
        # 2) POST /login/?time=...&m=entrance
        params = {"time": self.time_param, "m": "entrance"}
        form_data = {
            "time": self.time_param,    # как в вашем снимке
            "login": self.login,
            "pass": self.password,
            "remember": "checked",
            "m": "entrance",
        }
        yield scrapy.FormRequest(
            url=LOGIN_ENDPOINT + "?" + urlencode(params),
            formdata=form_data,
            headers=self._get_headers_for_post(),
            callback=self.parse_login_response,
            errback=self._errback,
            dont_filter=True,
        )

    def parse_login_response(self, response):
        if not (200 <= response.status < 300):
            self._fail_and_exit("login", response=response)
        # Autotrade answers HTTP 200 either way; the BODY is the verdict:
        # "1" accepted, anything else ("3" for a wrong login or password)
        # rejected. Treating every 200 as success let a rejected login cache a
        # cookie jar for 24h and run a day of unauthenticated searches with no
        # error anywhere (measured 2026-11-28).
        verdict = (response.text or "").strip()
        if verdict != "1":
            self._output_json_and_exit({
                "ok": False,
                "stage": "login",
                "error": "login_rejected",
                # A wrong password does not get better on the next attempt.
                "retryable": False,
                "status": response.status,
                # The site's own code ("3"), never more than a few characters.
                "login_code": verdict[:8],
            })
            return
        self._collect_cookies_from_response(response)
        payload = {
            "ok": True,
            "login_confirmed": True,
            "url": response.url,
            "status_code": response.status,
            "response_text": response.text,
            "cookies": list(getattr(self, "_cookie_index", {}).values()),
            "cookie_jar": self._cookiejar_simple(response),
        }
        self._output_json_and_exit(payload)


# --- Entry Point ---
if __name__ == "__main__":
    import logging
    logging.getLogger("scrapy").setLevel(logging.CRITICAL)
    logging.getLogger("twisted").setLevel(logging.CRITICAL)
    logging.getLogger("asyncio").setLevel(logging.CRITICAL)
    logging.getLogger().setLevel(logging.CRITICAL)

    process = CrawlerProcess({"LOG_ENABLED": False, "TELNETCONSOLE_ENABLED": False})
    process.crawl(AutotradeLoginSpider)
    process.start()
