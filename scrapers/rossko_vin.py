import os
import sys
import json
import scrapy
from scrapy.crawler import CrawlerProcess
from urllib.parse import urlencode

# Disable all logging noise (EXACT MATCH)
import logging
logging.getLogger("scrapy").setLevel(logging.CRITICAL)
logging.getLogger("twisted").setLevel(logging.CRITICAL)
logging.getLogger("asyncio").setLevel(logging.CRITICAL)
logging.getLogger().setLevel(logging.CRITICAL)

class RosskoVINSearchSpider(scrapy.Spider):
    name = "rossko_vin_search"
    
    custom_settings = {
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "USER_AGENT": "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Mobile Safari/537.36",
        "HTTPERROR_ALLOW_ALL": True,
        "COOKIES_ENABLED": True,
        "TELNETCONSOLE_ENABLED": False,
    }

    def __init__(self, vin, auth_session, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.vin = vin
        self.auth_session = auth_session

    def _output_json_and_exit(self, payload):
        """EXACT MATCH: Single JSON line + hard process exit"""
        try:
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        finally:
            os._exit(0)  # HARD EXIT like Autotrade spider

    def start_requests(self):
        # Percent-encoded: the VIN is caller-supplied, so it is never
        # interpolated raw into a query string.
        url = f"https://oem-catalog.rossko.ru/api/Search?{urlencode({'query': self.vin})}"
        
        headers = {
            "Accept": "application/json, text/plain, */*",
            "Referer": "https://ns.rossko.ru/",
            "Origin": "https://ns.rossko.ru",
            "Authorization-Domain": "https://ns.rossko.ru",
            "Authorization-Session": self.auth_session,
            "Source": "frontend",
        }
        
        yield scrapy.Request(
            url=url,
            headers=headers,
            callback=self.parse_response,
            errback=self.handle_error,
            dont_filter=True
        )

    def handle_error(self, failure):
        """EXACT MATCH: Error payload structure + hard exit"""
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
        """EXACT MATCH: Success/error payload structure + hard exit"""
        if response.status == 200:
            payload = {
                "ok": True,
                "url": response.url,
                "status_code": response.status,
                "response_text": response.text,
                "cookies": [],
                "cookie_jar": {}
            }
        else:
            # 204/404 are Rossko's deterministic "no vehicle matches this
            # query" response -- retrying the same VIN against the same
            # endpoint always reproduces it, so mark it non-retryable and
            # tag the reason instead of burning the caller's retry budget.
            not_found = response.status in (204, 404)
            payload = {
                "ok": False,
                "url": response.url,
                "status_code": response.status,
                "response_text": response.text,
                "cookies": [],
                "cookie_jar": {},
                "error": f"HTTP {response.status}",
                "retryable": not not_found,
            }
            if not_found:
                payload["reason"] = "vin_not_found"
        
        self._output_json_and_exit(payload)


# --- Entry Point ---
# W1.1: the VIN is customer-linked data and auth_session is a vendor secret --
# neither may appear in argv. Both arrive on stdin as one bounded JSON
# document; legacy positional calls are rejected.
if __name__ == "__main__":
    from bridge_input import BridgeInputError, emit_error, read_stdin_payload, reject_legacy_argv

    try:
        reject_legacy_argv(sys.argv)
        payload = read_stdin_payload(required=("vin", "auth_session"))
    except BridgeInputError as exc:
        emit_error(exc.error)
        sys.exit(0)

    vin = payload["vin"]
    auth_session = payload["auth_session"]

    process = CrawlerProcess({
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "TELNETCONSOLE_ENABLED": False,
        "HTTPERROR_ALLOW_ALL": True
    })
    
    process.crawl(RosskoVINSearchSpider, vin=vin, auth_session=auth_session)
    process.start()