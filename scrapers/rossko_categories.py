import os
import sys
import json
from urllib import response
import scrapy
from scrapy.crawler import CrawlerProcess
from urllib.parse import urlencode

# Disable all logging noise (EXACT MATCH)
import logging
logging.getLogger("scrapy").setLevel(logging.CRITICAL)
logging.getLogger("twisted").setLevel(logging.CRITICAL)
logging.getLogger("asyncio").setLevel(logging.CRITICAL)
logging.getLogger().setLevel(logging.CRITICAL)


class RosskoCatalogCategoriesSpider(scrapy.Spider):
    name = "rossko_catalog_categories"
    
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
        auth_session: str = "",
        *args,
        **kwargs
    ):
        super().__init__(*args, **kwargs)
        self.ssd = ssd
        self.catalog_id = catalog_id
        self.vehicle_id = vehicle_id
        self.catalog_type = catalog_type
        self.auth_session = auth_session

    def _output_json_and_exit(self, payload):
        """EXACT MATCH: Single JSON line + hard process exit"""
        try:
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        finally:
            os._exit(0)  # HARD EXIT like Autotrade spider

    def start_requests(self):
        params = {
            "ssd": self.ssd,
            "catalogId": self.catalog_id,
            "vehicleId": self.vehicle_id,
            "catalogType": self.catalog_type
        }
    
        # 🔥 DEBUG: Log exactly what we're sending
        print(f"[DEBUG-CATEGORIES] Request params: {params}", file=sys.stderr)
        print(f"[DEBUG-CATEGORIES] vehicle_id type: {type(self.vehicle_id)}, value: '{self.vehicle_id}'", file=sys.stderr)
    
        headers = {
            "Accept": "application/json, text/plain, */*",
            "Referer": "https://ns.rossko.ru/", 
            "Origin": "https://ns.rossko.ru", 
            "Authorization-Domain": "https://ns.rossko.ru", 
            "Source": "frontend",
            "Accept-Language": "zh-CN,zh-TW;q=0.9,zh;q=0.8,en-US;q=0.7,en;q=0.6,ru;q=0.5,kk;q=0.4",
        }
    
        # Only add Authorization-Session if we have a valid non-empty value
        if self.auth_session and self.auth_session.strip() and self.auth_session != "undefined":
            headers["Authorization-Session"] = self.auth_session.strip()
            print(f"[DEBUG-CATEGORIES] Added auth header", file=sys.stderr)
        else:
            print(f"[DEBUG-CATEGORIES] ⚠️ NO AUTH SESSION - this may cause empty results!", file=sys.stderr)
    
        url = f"https://oem-catalog.rossko.ru/api/catalog/categories?{urlencode(params)}"
        print(f"[DEBUG-CATEGORIES] Full URL: {url}", file=sys.stderr)
    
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
        # 🔥 DEBUG: Log full response details
        print(f"[DEBUG-CATEGORIES] URL: {response.url}", file=sys.stderr)
        print(f"[DEBUG-CATEGORIES] Status: {response.status}", file=sys.stderr)
        print(f"[DEBUG-CATEGORIES] Auth header: {self.auth_session[:20] + '...' if self.auth_session else 'EMPTY'}", file=sys.stderr)
    
        # Log response body (first 1000 chars to avoid spam)
        body_preview = response.text[:1000] if response.text else "(empty)"
        print(f"[DEBUG-CATEGORIES] Response body preview: {body_preview}", file=sys.stderr)
    
        # Try to parse and log structured data
        try:
            data = json.loads(response.text)
            if isinstance(data, dict):
                if "data" in data:
                    print(f"[DEBUG-CATEGORIES] Data array length: {len(data['data'])}", file=sys.stderr)
                    if len(data['data']) > 0:
                        print(f"[DEBUG-CATEGORIES] First item: {json.dumps(data['data'][0], ensure_ascii=False)[:200]}", file=sys.stderr)
                if "error" in data:
                    print(f"[DEBUG-CATEGORIES] API Error: {data['error']}", file=sys.stderr)
        except:
            pass  # Ignore parse errors
    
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
            payload = {
                "ok": False,
                "url": response.url,
                "status_code": response.status,
                "response_text": response.text,
                "cookies": [],
                "cookie_jar": {},
                "error": f"HTTP {response.status}"
            }
    
        self._output_json_and_exit(payload)


# --- Entry Point (EXACT MATCH) ---
if __name__ == "__main__":
    from bridge_input import BridgeInputError, emit_error, read_stdin_payload, reject_legacy_argv

    try:
        reject_legacy_argv(sys.argv)
        payload = read_stdin_payload(
            required=("ssd", "catalog_id", "vehicle_id", "auth_session")
        )
    except BridgeInputError as exc:
        emit_error(exc.error)
        sys.exit(0)

    ssd = payload["ssd"]
    catalog_id = payload["catalog_id"]
    vehicle_id = payload["vehicle_id"]
    auth_session = payload["auth_session"]


    process = CrawlerProcess({
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "TELNETCONSOLE_ENABLED": False,
        "HTTPERROR_ALLOW_ALL": True
    })
    
    process.crawl(
        RosskoCatalogCategoriesSpider,
        ssd=ssd,
        catalog_id=catalog_id,
        vehicle_id=vehicle_id,
        auth_session=auth_session 
    )
    process.start()
