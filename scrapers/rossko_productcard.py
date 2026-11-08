import json
import logging
import os
import sys
from urllib.parse import urlencode

import scrapy
from scrapy import signals


_EMITTED = False

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(SCRIPT_DIR)
FIXTURES_DIR = os.path.join(REPO_ROOT, "tests", "fixtures")

CARD_FIXTURE = os.path.join(FIXTURES_DIR, "rossko-product-card.sample.json")
CROSSES_FIXTURE = os.path.join(FIXTURES_DIR, "rossko-product-crosses.sample.json")
CARTYPES_FIXTURE = os.path.join(FIXTURES_DIR, "rossko-product-cartypes.sample.json")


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


def mask_headers(headers: dict) -> dict:
    """Return a copy of headers with sensitive values masked. Never surfaces
    Authorization-Session (or any auth/token/cookie/session header) unmasked,
    including in debug logs."""
    if not headers:
        return {}
    masked = dict(headers)
    for key in list(masked.keys()):
        if any(part in str(key).lower() for part in ("auth", "token", "cookie", "session")):
            value = str(masked[key])
            masked[key] = value[:6] + "..." + value[-4:] if len(value) > 10 else "********"
    return masked


# ---------------------------------------------------------------------------
# Pure production parsers. Both the live spider callbacks and
# ROSSKO_CONTRACT_CASE=fixture_files call these exact functions -- fixture
# mode must not bypass production parsing (D-03/D-04).
# ---------------------------------------------------------------------------


# ---------------------------------------------------------------------------
# Bounded fail-closed helpers (W3.1 / WR-01).
#
# The distinction these enforce: a MISSING optional bucket is legitimate (a
# genuine Rossko response omits buckets for some parts), but a bucket that is
# PRESENT with the wrong type is vendor contract drift. Coercing the latter to
# `[]` disguises drift as "no analogs found", which is exactly the evidence a
# conservative compatibility decision must never fabricate.
# ---------------------------------------------------------------------------

MAX_LIST_ITEMS = 10_000
MAX_STRING_CHARS = 8192


def _optional_list(container, key, max_items=MAX_LIST_ITEMS):
    """Absent -> []. Present-and-a-list -> the list (bounded). Present with any
    other type -> ValueError."""
    if key not in container or container[key] is None:
        return []
    value = container[key]
    if not isinstance(value, list):
        raise ValueError(f"{key} must be a list when present")
    if len(value) > max_items:
        raise ValueError(f"{key} exceeds the maximum of {max_items} entries")
    return value


def _optional_str(container, key):
    """Absent/None -> None. Present-and-a-str -> the value (bounded). Present
    with any other type -> ValueError."""
    if key not in container or container[key] is None:
        return None
    value = container[key]
    if not isinstance(value, str):
        raise ValueError(f"{key} must be a string when present")
    if len(value) > MAX_STRING_CHARS:
        raise ValueError(f"{key} exceeds the maximum of {MAX_STRING_CHARS} characters")
    return value


def parse_card_payload(raw):
    """Normalize a Product/Card response into the retained mainPart shape.

    Retains mainPart.crossType/brandName/partNumber/guid/marketGroupName/
    images/characteristics, including the full OEM characteristic value.
    Raises ValueError on a structurally invalid payload OR on a present-but-
    wrong-typed nested bucket (fail-closed, W3.1).
    """
    if not isinstance(raw, dict):
        raise ValueError("card payload must be an object")
    main_part = raw.get("mainPart")
    if not isinstance(main_part, dict):
        raise ValueError("card payload missing mainPart")

    characteristics = _optional_list(main_part, "characteristics")
    for entry in characteristics:
        if not isinstance(entry, dict):
            raise ValueError("characteristics entries must be objects")
        _optional_str(entry, "name")
        _optional_str(entry, "value")

    return {
        "mainPart": {
            "crossType": main_part.get("crossType"),
            "brandName": _optional_str(main_part, "brandName"),
            "partNumber": _optional_str(main_part, "partNumber"),
            "guid": _optional_str(main_part, "guid"),
            "marketGroupName": _optional_str(main_part, "marketGroupName"),
            "images": _optional_list(main_part, "images"),
            "characteristics": characteristics,
        }
    }


def parse_crosses_payload(raw):
    """Normalize a Product/Crosses response, preserving crosses,
    includedInAggregates, aggregates, pair, kits, allCrosses,
    availableOnRossko, and brandList without flattening away metadata.

    A missing bucket defaults to an empty list (a genuine Rossko response may
    omit any of them). A bucket that is present with a non-list type, or that
    exceeds the item bound, raises -- that is drift, not an empty result.
    """
    if not isinstance(raw, dict):
        raise ValueError("crosses payload must be an object")

    # Candidate buckets hold cross entry objects.
    object_buckets = (
        "crosses",
        "includedInAggregates",
        "aggregates",
        "pair",
        "kits",
        "allCrosses",
    )
    # `availableOnRossko` and `brandList` are string lists in the live shape:
    # the former names which buckets have Rossko stock, the latter lists brand
    # names. Live-verified against tests/fixtures/rossko-product-crosses.sample.json.
    string_buckets = ("availableOnRossko", "brandList")

    result = {}
    for key in object_buckets:
        entries = _optional_list(raw, key)
        for entry in entries:
            if not isinstance(entry, dict):
                raise ValueError(f"{key} entries must be objects")
        result[key] = entries

    for key in string_buckets:
        entries = _optional_list(raw, key)
        for entry in entries:
            if not isinstance(entry, str):
                raise ValueError(f"{key} entries must be strings")
        result[key] = entries

    return result


def parse_car_types_payload(raw):
    """Normalize a Product/CarTypes response into
    [{name, carModels:[{name, beginDate, endDate?, engines[]}]}].

    Raises ValueError on a structurally invalid (non-array) payload, on a
    malformed make/model record, and on a present-but-wrong-typed nested
    bucket. Malformed applicability records used to be skipped, which silently
    shrank the evidence a keep/drop decision was made from.
    """
    if not isinstance(raw, list):
        raise ValueError("carTypes payload must be an array")
    if len(raw) > MAX_LIST_ITEMS:
        raise ValueError("carTypes exceeds the maximum number of makes")

    result = []
    for make in raw:
        if not isinstance(make, dict):
            raise ValueError("carTypes entries must be objects")
        car_models = []
        for model in _optional_list(make, "carModels"):
            if not isinstance(model, dict):
                raise ValueError("carModels entries must be objects")
            entry = {
                "name": _optional_str(model, "name"),
                "beginDate": _optional_str(model, "beginDate"),
            }
            if "endDate" in model:
                entry["endDate"] = _optional_str(model, "endDate")
            entry["engines"] = _optional_list(model, "engines")
            car_models.append(entry)
        result.append({"name": _optional_str(make, "name"), "carModels": car_models})
    return result


def emit_fixture_files_case() -> None:
    """ROSSKO_CONTRACT_CASE=fixture_files: read the three captured production
    fixtures and run them through the exact same parse_* functions the live
    spider uses, then emit the combined document. Never touches the network.
    """
    try:
        with open(CARD_FIXTURE, "r", encoding="utf-8") as fh:
            card_fixture = json.load(fh)
        with open(CROSSES_FIXTURE, "r", encoding="utf-8") as fh:
            crosses_fixture = json.load(fh)
        with open(CARTYPES_FIXTURE, "r", encoding="utf-8") as fh:
            cartypes_fixture = json.load(fh)

        card = parse_card_payload(card_fixture.get("data"))
        crosses = parse_crosses_payload(crosses_fixture.get("data"))
        car_types = parse_car_types_payload(cartypes_fixture.get("data"))
    except Exception:
        emit(error_payload("unexpected", False))
        return

    emit({"ok": True, "card": card, "crosses": crosses, "carTypes": car_types})


def emit_malformed_shapes_case() -> None:
    """Proves the production parsers fail closed (T-10-07): missing/malformed
    Card/Crosses/CarTypes buckets must raise, never silently become a
    validated document. Exercises all three parsers directly against
    structurally invalid input. Emits {"ok": True, "rejectedCount": N} only
    if every malformed input was rejected; emits a distinct, unambiguous
    failure document the moment any malformed input is NOT rejected, so a
    test can assert the fail-closed guarantee itself (not just re-observe
    the same generic error payload either way).
    """
    malformed_cases = (
        # Top-level shapes.
        (parse_card_payload, {"priceCalculated": True}),  # missing mainPart
        (parse_card_payload, "not-an-object"),
        (parse_crosses_payload, ["not", "an", "object"]),
        (parse_car_types_payload, {"not": "a-list"}),
        # Nested drift (W3.2): a bucket that is PRESENT with the wrong type
        # must fail closed rather than normalize to an empty list.
        (parse_card_payload, {"mainPart": {"characteristics": "OEM 123"}}),
        (parse_card_payload, {"mainPart": {"images": {"url": "x"}}}),
        (parse_card_payload, {"mainPart": {"characteristics": [["not", "a", "dict"]]}}),
        (parse_card_payload, {"mainPart": {"brandName": 1234}}),
        (parse_crosses_payload, {"crosses": "not-a-list"}),
        (parse_crosses_payload, {"allCrosses": {"guid": "x"}}),
        (parse_crosses_payload, {"crosses": ["not-an-object"]}),
        (parse_crosses_payload, {"brandList": [123]}),
        (parse_crosses_payload, {"availableOnRossko": [{"not": "a-string"}]}),
        (parse_car_types_payload, [{"name": "KIA", "carModels": "not-a-list"}]),
        (parse_car_types_payload, [{"name": "KIA", "carModels": ["not-an-object"]}]),
        (parse_car_types_payload, [{"name": "KIA", "carModels": [{"beginDate": 2005}]}]),
        (parse_car_types_payload, [{"name": "KIA", "carModels": [{"engines": "1.6"}]}]),
        (parse_car_types_payload, ["not-an-object"]),
    )
    rejected = 0
    for parser, bad_input in malformed_cases:
        try:
            parser(bad_input)
        except ValueError:
            rejected += 1
            continue
        # A malformed input that did NOT raise is the exact failure this
        # case guards against: surface it distinctly rather than folding it
        # into the same payload a correct rejection would produce.
        emit({"ok": False, "error": "fail_closed_violation", "retryable": False})
        return
    emit({"ok": True, "rejectedCount": rejected})


def emit_contract_case(guid: str) -> None:
    contract_case = os.getenv("ROSSKO_CONTRACT_CASE", "")
    if contract_case == "fixture_files":
        emit_fixture_files_case()
        return
    if contract_case == "malformed_shapes":
        emit_malformed_shapes_case()
        return

    payloads = {
        "auth_expired": error_payload("auth_expired", False),
        "rate_limited": error_payload("rate_limited", True),
        "retryable_network": error_payload("network", True),
        "nonretryable_http": error_payload("unexpected", False),
    }
    emit(
        payloads.get(
            contract_case,
            error_payload("invalid_contract_case", False),
        )
    )


class RosskoProductCardSpider(scrapy.Spider):
    name = "rossko_productcard_spider"
    custom_settings = {
        "LOG_LEVEL": "DEBUG",
        "LOG_STDOUT": False,
        "ROBOTSTXT_OBEY": False,
        "DOWNLOAD_DELAY": 0,
        "DOWNLOAD_TIMEOUT": 30,
        "RETRY_ENABLED": True,
        "RETRY_TIMES": 2,
        "HTTPERROR_ALLOW_ALL": True,
        "CONCURRENT_REQUESTS": 3,
        "USER_AGENT": (
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
            "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
        ),
    }

    def __init__(self, guid="", auth_session="", *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.guid = guid or ""
        self.auth_session = auth_session or ""
        self.pending = {"card": None, "crosses": None, "carTypes": None}
        self.failed = False

    @classmethod
    def from_crawler(cls, crawler, *args, **kwargs):
        spider = super().from_crawler(crawler, *args, **kwargs)
        crawler.signals.connect(spider.spider_closed, signal=signals.spider_closed)
        return spider

    def spider_closed(self, spider):
        self.logger.debug("Spider closed: %s", spider.name)

    def _headers(self):
        return {
            "User-Agent": self.custom_settings["USER_AGENT"],
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": "https://ns.rossko.ru/",
            "Origin": "https://ns.rossko.ru",
            "Authorization-Domain": "https://ns.rossko.ru",
            "Authorization-Session": self.auth_session,
            "Source": "frontend",
            "Sec-Fetch-Site": "same-site",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Dest": "empty",
        }

    def start_requests(self):
        address_guid = os.getenv(
            "ROSSKO_ADDRESS_GUID", "432e97fb-61a7-2fb8-4cf8-167af30cc583"
        )
        headers = self._headers()

        card_params = {
            "CurrencyCode": "398",
            "uin": "",
            "tariffTimings": "true",
            "newCart": "true",
            "addressGuid": address_guid,
            "deliveryType": "000000002",
        }
        crosses_params = {
            "CurrencyCode": "398",
            "uin": "",
            "extendedCrosses": "false",
            "includeRepairKits": "false",
            "tariffTimings": "true",
            "filterBySelectedStock": "",
            "newCart": "true",
            "addressGuid": address_guid,
            "deliveryType": "000000002",
            "searchByCategory": "true",
        }
        cartypes_params = {
            "CurrencyCode": "398",
            "addressGuid": address_guid,
            "deliveryType": "000000002",
        }

        card_url = f"https://productcard.rossko.ru/api/Product/Card/{self.guid}?{urlencode(card_params)}"
        crosses_url = f"https://productcard.rossko.ru/api/Product/Crosses/{self.guid}?{urlencode(crosses_params)}"
        cartypes_url = f"https://productcard.rossko.ru/api/Product/CarTypes/{self.guid}?{urlencode(cartypes_params)}"

        self.logger.debug(
            "Prepared productcard requests card_url=%s crosses_url=%s cartypes_url=%s headers=%s",
            card_url,
            crosses_url,
            cartypes_url,
            mask_headers(headers),
        )

        for kind, url in (
            ("card", card_url),
            ("crosses", crosses_url),
            ("carTypes", cartypes_url),
        ):
            yield scrapy.Request(
                url=url,
                headers=headers,
                callback=self.parse_endpoint,
                errback=self.on_request_error,
                dont_filter=True,
                meta={"kind": kind},
            )

    def _fail(self, payload):
        if self.failed:
            return
        self.failed = True
        emit(payload)

    def on_request_error(self, failure):
        self.logger.error(
            "Productcard request failed (%s): %s",
            failure.request.meta.get("kind", "unknown"),
            failure.getErrorMessage(),
        )
        self._fail(error_payload("network", True))

    def parse_endpoint(self, response):
        kind = response.meta.get("kind")
        if self.failed or _EMITTED:
            return

        self.logger.debug(
            "Productcard %s status=%s headers=%s",
            kind,
            response.status,
            mask_headers(dict(response.headers)),
        )

        if not 200 <= response.status < 300:
            self._fail(classify_http_status(response.status))
            return

        try:
            data = json.loads(response.text)
            if kind == "card":
                parsed = parse_card_payload(data)
            elif kind == "crosses":
                parsed = parse_crosses_payload(data)
            else:
                parsed = parse_car_types_payload(data)
        except json.JSONDecodeError as exc:
            self.logger.error("JSON decode error (%s): %s", kind, exc)
            self._fail(error_payload("unexpected", False))
            return
        except Exception as exc:
            self.logger.exception("Unexpected parsing error (%s): %s", kind, exc)
            self._fail(error_payload("unexpected", False))
            return

        self.pending[kind] = parsed
        if self.failed:
            return
        if all(value is not None for value in self.pending.values()):
            emit(
                {
                    "ok": True,
                    "card": self.pending["card"],
                    "crosses": self.pending["crosses"],
                    "carTypes": self.pending["carTypes"],
                }
            )


settings = {
    "USER_AGENT": RosskoProductCardSpider.custom_settings["USER_AGENT"],
    "LOG_LEVEL": "ERROR",
    "ROBOTSTXT_OBEY": False,
    "TELNETCONSOLE_ENABLED": False,
    "DOWNLOAD_DELAY": 0,
    "DOWNLOAD_TIMEOUT": 30,
    "CONCURRENT_REQUESTS": 3,
}


def main() -> None:
    if len(sys.argv) < 2 or not sys.argv[1].strip():
        emit(error_payload("missing_args", False))
        return
    guid = sys.argv[1].strip()

    if os.getenv("ROSSKO_CONTRACT_TEST") == "1":
        emit_contract_case(guid)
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
    process.crawl(RosskoProductCardSpider, guid=guid, auth_session=auth_session)
    process.start()
    if not _EMITTED:
        emit(error_payload("network", True))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"rossko_productcard failed: {exc}", file=sys.stderr)
        emit(error_payload("unexpected", False))
