import sys
import json
import time
import scrapy
from scrapy.crawler import CrawlerProcess
from urllib.parse import urlencode

# Disable ALL logging noise
import logging
logging.getLogger("scrapy").setLevel(logging.CRITICAL)
logging.getLogger("twisted").setLevel(logging.CRITICAL)
logging.getLogger("asyncio").setLevel(logging.CRITICAL)
logging.getLogger().setLevel(logging.CRITICAL)

# Windows console buffer fix
if sys.platform == "win32":
    try:
        import ctypes
        from ctypes import wintypes
        kernel32 = ctypes.windll.kernel32
        STD_OUTPUT_HANDLE = -11

        class COORD(ctypes.Structure):
            _fields_ = [("X", wintypes.SHORT), ("Y", wintypes.SHORT)]

        class CONSOLE_SCREEN_BUFFER_INFO(ctypes.Structure):
            _fields_ = [
                ("dwSize", COORD),
                ("dwCursorPosition", COORD),
                ("wAttributes", wintypes.WORD),
                ("srWindow", wintypes.SMALL_RECT),
                ("dwMaximumWindowSize", COORD),
            ]

        hOut = kernel32.GetStdHandle(STD_OUTPUT_HANDLE)
        csbi = CONSOLE_SCREEN_BUFFER_INFO()
        if kernel32.GetConsoleScreenBufferInfo(hOut, ctypes.byref(csbi)):
            csbi.dwSize.Y = 9999
            kernel32.SetConsoleScreenBufferSize(hOut, csbi.dwSize)
    except:
        pass

class RosskoUnitInfoSpider(scrapy.Spider):
    name = "rossko_unit_info"

    custom_settings = {
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "USER_AGENT": "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Mobile Safari/537.36",
        "HTTPERROR_ALLOW_ALL": True,
        "COOKIES_ENABLED": True,
        "TELNETCONSOLE_ENABLED": False,
    }

    def __init__(
        self,
        ssd: str = "",
        catalog_id: str = "",
        unit_id: str = "",
        delivery_type: str = "000000002",
        currency_code: str = "398",
        address_guid: str = "432e97fb-61a7-2fb8-4cf8-167af30cc583",
        catalog_type: str = "LightWeight",
        catalog_aggregator: str = "Laximo",
        auth_session: str = "",
        *args,
        **kwargs
    ):
        super().__init__(*args, **kwargs)
        self.ssd = ssd
        self.catalog_id = catalog_id
        self.unit_id = unit_id
        self.delivery_type = delivery_type
        self.currency_code = currency_code
        self.address_guid = address_guid
        self.catalog_type = catalog_type
        self.catalog_aggregator = catalog_aggregator
        self.auth_session = auth_session

    def _output_json_and_exit(self, payload):
        """WINDOWS-SAFE: Chunked binary output (IDENTICAL TO WORKING GROUPS SPIDER)"""

        output_bytes = json.dumps(payload, ensure_ascii=False).encode('utf-8')
        chunk_size = 4096

        for i in range(0, len(output_bytes), chunk_size):
            chunk = output_bytes[i:i + chunk_size]
            sys.stdout.buffer.write(chunk)
            sys.stdout.buffer.flush()

            if i > 0 and i % (chunk_size * 10) == 0:
                time.sleep(0.001)

        sys.stdout.buffer.write(b'\n')
        sys.stdout.buffer.flush()
        sys.stdout.flush()

    def start_requests(self):
        params = {
            "catalogId": self.catalog_id,
            "ssd": self.ssd,
            "unitId": self.unit_id,
            "deliveryType": self.delivery_type,
            "currencyCode": self.currency_code,
            "addressGuid": self.address_guid,
            "catalogType": self.catalog_type,
            "catalogAggregator": self.catalog_aggregator
        }

        # FIXED: Removed trailing spaces from headers (critical for auth validation)
        headers = {
            "Accept": "application/json, text/plain, */*",
            "Referer": "https://ns.rossko.ru/",
            "Origin": "https://ns.rossko.ru",
            "Authorization-Domain": "https://ns.rossko.ru",
            "Authorization-Session": self.auth_session,
            "Source": "frontend",
            "Accept-Language": "zh-CN,zh-TW;q=0.9,zh;q=0.8,en-US;q=0.7,en;q=0.6,ru;q=0.5,kk;q=0.4",
        }

        # FIXED: Removed 2 spaces after "?" (was encoding as %20%20 and breaking parameter parsing)
        url = f"https://oem-catalog.rossko.ru/api/unit/info?{urlencode(params)}"

        yield scrapy.Request(
            url=url,
            headers=headers,
            callback=self.parse_response,
            errback=self.handle_error,
            dont_filter=True
        )

    def handle_error(self, failure):
        payload = {
            "ok": False,
            "url": failure.request.url,
            "status_code": None,
            "response_text": None,
            "cookies": [],
            "cookie_jar": {},
            "error": str(failure.value)
        }
        self._output_json_and_exit(payload)

    def parse_response(self, response):
        payload = {
            "ok": response.status == 200,
            "url": response.url,
            "status_code": response.status,
            "response_text": response.text,
            "cookies": [],
            "cookie_jar": {}
        }
        if response.status != 200:
            payload["error"] = f"HTTP {response.status}"

        self._output_json_and_exit(payload)

# --- ENTRY POINT ---
# W1.1: ssd/auth_session are secrets and never travel through argv. They arrive
# on stdin as one bounded JSON document; there is no positional fallback and no
# hardcoded default (a live-looking fallback SSD used to sit here, which is
# exactly the reusable vendor state CR-01 flagged).
if __name__ == "__main__":
    from bridge_input import BridgeInputError, emit_error, read_stdin_payload, reject_legacy_argv

    try:
        reject_legacy_argv(sys.argv)
        payload = read_stdin_payload(
            required=("ssd", "catalog_id", "unit_id", "auth_session"),
        )
    except BridgeInputError as exc:
        emit_error(exc.error)
        sys.exit(0)

    ssd = payload["ssd"]
    catalog_id = payload["catalog_id"]
    unit_id = payload["unit_id"]
    auth_session = payload["auth_session"]

    process = CrawlerProcess({
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "TELNETCONSOLE_ENABLED": False,
        "HTTPERROR_ALLOW_ALL": True
    })

    process.crawl(
        RosskoUnitInfoSpider,
        ssd=ssd,
        catalog_id=catalog_id,
        unit_id=unit_id,
        auth_session=auth_session
    )
    process.start()
