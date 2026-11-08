import os
os.environ['TELNETCONSOLE_ENABLED'] = 'False'

import sys
import json
import time
import scrapy
from scrapy.crawler import CrawlerProcess
from urllib.parse import urlencode

# Disable ALL logging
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
        
        # Increase console buffer to maximum (9999 lines)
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
            csbi.dwSize.Y = 9999  # Max buffer size
            kernel32.SetConsoleScreenBufferSize(hOut, csbi.dwSize)
    except:
        pass  # Ignore errors - non-critical


class RosskoCatalogGroupsSpider(scrapy.Spider):
    name = "rossko_catalog_groups"
    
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
        vehicle_id: str = "",
        catalog_type: str = "LightWeight",
        catalog_aggregator: str = "Laximo",
        auth_session: str = "",
        *args,
        **kwargs
    ):
        super().__init__(*args, **kwargs)
        self.ssd = ssd
        self.catalog_id = catalog_id
        self.vehicle_id = vehicle_id
        self.catalog_type = catalog_type
        self.catalog_aggregator = catalog_aggregator
        self.auth_session = auth_session

    def _output_json_and_exit(self, payload):
        """WINDOWS-SAFE: Chunked binary output with buffer management"""
        try:
            # Convert to UTF-8 bytes ONCE
            output_bytes = json.dumps(payload, ensure_ascii=False).encode('utf-8')
            chunk_size = 4096  # 4KB chunks
            
            # Stream in chunks with micro-delays to prevent Windows buffer overflow
            for i in range(0, len(output_bytes), chunk_size):
                chunk = output_bytes[i:i + chunk_size]
                sys.stdout.buffer.write(chunk)
                sys.stdout.buffer.flush()
                
                # Critical: Tiny delay lets Windows console buffer catch up
                if i > 0 and i % (chunk_size * 10) == 0:  # Every 40KB
                    time.sleep(0.001)  # 1ms delay
            
            # Final newline and aggressive flush
            sys.stdout.buffer.write(b'\n')
            sys.stdout.buffer.flush()
            sys.stdout.flush()
            
        finally:
            os._exit(0)  # Hard exit AFTER full output

    def start_requests(self):
        params = {
            "ssd": self.ssd,
            "catalogId": self.catalog_id,
            "vehicleId": self.vehicle_id,
            "catalogType": self.catalog_type,
            "catalogAggregator": self.catalog_aggregator
        }

        headers = {
            "Accept": "application/json, text/plain, */*",
            "Referer": "https://ns.rossko.ru/",
            "Origin": "https://ns.rossko.ru",
            "Authorization-Domain": "https://ns.rossko.ru",
            "Authorization-Session": self.auth_session,
            "Source": "frontend",
            "Accept-Language": "zh-CN,zh-TW;q=0.9,zh;q=0.8,en-US;q=0.7,en;q=0.6,ru;q=0.5,kk;q=0.4",
        }
        
        url = f"https://oem-catalog.rossko.ru/api/catalog/quick/groups?{urlencode(params)}"
        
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


if __name__ == "__main__":
    from bridge_input import BridgeInputError, emit_error, read_stdin_payload, reject_legacy_argv

    try:
        reject_legacy_argv(sys.argv)
        payload = read_stdin_payload(
            required=(
                "ssd",
                "catalog_id",
                "vehicle_id",
                "catalog_aggregator",
                "auth_session",
            )
        )
    except BridgeInputError as exc:
        emit_error(exc.error)
        sys.exit(0)

    ssd = payload["ssd"]
    catalog_id = payload["catalog_id"]
    vehicle_id = payload["vehicle_id"]
    catalog_aggregator = payload["catalog_aggregator"]
    auth_session = payload["auth_session"]

    process = CrawlerProcess({
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "TELNETCONSOLE_ENABLED": False,
        "HTTPERROR_ALLOW_ALL": True
    })

    process.crawl(
        RosskoCatalogGroupsSpider,
        ssd=ssd,
        catalog_id=catalog_id,
        vehicle_id=vehicle_id,
        catalog_aggregator=catalog_aggregator,
        auth_session=auth_session
    )
    process.start()
