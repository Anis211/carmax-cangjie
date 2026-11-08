import os
import sys
import json
import scrapy
from scrapy.crawler import CrawlerProcess
from urllib.parse import urlencode

# Disable all logging noise
import logging
logging.getLogger("scrapy").setLevel(logging.CRITICAL)
logging.getLogger("twisted").setLevel(logging.CRITICAL)
logging.getLogger("asyncio").setLevel(logging.CRITICAL)
logging.getLogger().setLevel(logging.CRITICAL)


class RosskoCatalogDetailSpider(scrapy.Spider):
    name = "rossko_catalog_detail"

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
        vehicle_id: str = "",
        catalog_id: str = "",
        group_id: str = "",
        currency_code: str = "398",
        delivery_type: str = "000000002",
        address_guid: str = "432e97fb-61a7-2fb8-4cf8-167af30cc583",
        catalog_type: str = "LightWeight",
        catalog_aggregator: str = "Laximo",
        parent_group_id: str = "",
        auth_session: str = "",
        *args,
        **kwargs
    ):
        super().__init__(*args, **kwargs)
        self.ssd = ssd
        self.vehicle_id = vehicle_id
        self.catalog_id = catalog_id
        self.group_id = group_id
        self.currency_code = currency_code
        self.delivery_type = delivery_type
        self.address_guid = address_guid
        self.catalog_type = catalog_type
        self.catalog_aggregator = catalog_aggregator
        self.parent_group_id = parent_group_id
        self.auth_session = auth_session

    def _output_json_and_exit(self, payload):
        """EXACT MATCH: Print single JSON line and hard-exit process like Autotrade spider"""
        try:
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        finally:
            os._exit(0)  # HARD EXIT like original code

    def start_requests(self):
        params = {
            "ssd": self.ssd,
            "vehicleId": self.vehicle_id,
            "catalogId": self.catalog_id,
            "groupId": self.group_id,
            "currencyCode": self.currency_code,
            "deliveryType": self.delivery_type,
            "addressGuid": self.address_guid,
            "catalogType": self.catalog_type,
            "catalogAggregator": self.catalog_aggregator,
            "acatTypeId": "",
            "parentGroupId": self.parent_group_id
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

        url = f"https://oem-catalog.rossko.ru/api/catalog/quick/detail?{urlencode(params)}"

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
        """EXACT MATCH: Success payload structure + hard exit"""
        # Build payload IDENTICAL to Autotrade spider structure
        payload = {
            "ok": response.status == 200,
            "url": response.url,
            "status_code": response.status,
            "response_text": response.text,
            "cookies": [],  # Rossko API doesn't require cookie tracking
            "cookie_jar": {}  # Empty like Autotrade when no cookies needed
        }

        # HARD EXIT with payload - NO additional processing
        self._output_json_and_exit(payload)


# --- Entry Point ---
# W1.1: ssd/auth_session are secrets and never travel through argv (process
# listings and crash telemetry can read a command line). They arrive on stdin
# as one bounded JSON document; a legacy positional call is rejected outright
# rather than silently running with empty credentials.
if __name__ == "__main__":
    from bridge_input import BridgeInputError, emit_error, read_stdin_payload, reject_legacy_argv

    try:
        reject_legacy_argv(sys.argv)
        payload = read_stdin_payload(
            required=("ssd", "vehicle_id", "catalog_id", "group_id", "auth_session"),
            optional=("parent_group_id",),
        )
    except BridgeInputError as exc:
        emit_error(exc.error)
        sys.exit(0)

    ssd = payload["ssd"]
    vehicle_id = payload["vehicle_id"]
    catalog_id = payload["catalog_id"]
    group_id = payload["group_id"]
    auth_session = payload["auth_session"]
    parent_group_id = payload["parent_group_id"]

    process = CrawlerProcess({
        "LOG_ENABLED": False,
        "ROBOTSTXT_OBEY": False,
        "TELNETCONSOLE_ENABLED": False,
        "HTTPERROR_ALLOW_ALL": True
    })

    process.crawl(
        RosskoCatalogDetailSpider,
        ssd=ssd,
        vehicle_id=vehicle_id,
        catalog_id=catalog_id,
        group_id=group_id,
        parent_group_id=parent_group_id,
        auth_session=auth_session
    )
    process.start()
