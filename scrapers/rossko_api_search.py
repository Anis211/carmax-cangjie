import json
import logging
import os
import sys
from datetime import date, datetime


_EMITTED = False


def emit(payload: dict) -> None:
    global _EMITTED
    if _EMITTED:
        return
    _EMITTED = True
    sys.stdout.buffer.write(json.dumps(payload, ensure_ascii=False, default=str).encode("utf-8"))
    sys.stdout.buffer.write(b"\n")
    sys.stdout.flush()


def error_payload(error: str, retryable: bool, detail: str | None = None) -> dict:
    result = {"ok": False, "error": error, "retryable": retryable}
    if detail:
        result["detail"] = detail[:500]
    return result


def _value(obj, name, default=None):
    if isinstance(obj, dict):
        return obj.get(name, default)
    return getattr(obj, name, default)


def _items(value):
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        return list(value)
    nested = _value(value, "Part", None) or _value(value, "stock", None)
    if nested is not None:
        return _items(nested)
    return [value]


def _date_text(value):
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    return str(value or "")


def _price_number(value):
    if isinstance(value, bool):
        raise ValueError("Rossko stock price must be numeric")
    if isinstance(value, (int, float)):
        return value
    return float(str(value))


def _stocks(part):
    result = []
    for stock in _items(_value(part, "stocks", None)):
        delivery = _value(stock, "delivery", "")
        try:
            price = _price_number(_value(stock, "price", ""))
        except (TypeError, ValueError):
            logging.getLogger(__name__).warning(
                "Skipping Rossko stock with a non-numeric price"
            )
            continue
        result.append({
            "basePrice": price,
            "name": _value(stock, "description", "") or _value(stock, "id", ""),
            "tariffDeliveryTimingWithTimezone": {
                "start": _date_text(_value(stock, "deliveryStart", delivery)),
                "end": _date_text(_value(stock, "deliveryEnd", delivery)) or _date_text(delivery),
            },
        })
    return result


def _part_product(part):
    return {
        "name": str(_value(part, "name", "") or "").strip(),
        "brand": str(_value(part, "brand", "") or "").strip(),
        "id": str(_value(part, "guid", "") or "").strip(),
        "article": str(_value(part, "partnumber", "") or "").strip(),
        "stocks": _stocks(part),
    }


def _part_analog(part, original_id):
    return {
        "original_id": original_id,
        "article": _value(part, "partnumber", ""),
        "brand": _value(part, "brand", ""),
        "name": _value(part, "name", ""),
        "cross_type": None,
        "guid": _value(part, "guid", ""),
        "source": "official_api",
        "stocks": _stocks(part),
    }


def _classify(exc):
    detail = str(exc)
    lowered = detail.lower()
    if any(word in lowered for word in ("key", "access", "auth", "credential")):
        return error_payload("invalid_keys", False, detail)
    if any(word in lowered for word in ("limit", "quota", "rate")):
        return error_payload("rate_limited", True, detail)
    if any(word in lowered for word in ("timeout", "timed out", "connection", "dns", "transport")):
        return error_payload("network", True, detail)
    return error_payload("unexpected", False, detail)


def emit_contract_case(article: str) -> None:
    analog = {
        "original_id": "contract-product-guid",
        "article": f"{article}-ANALOG",
        "brand": "ROSSKO",
        "name": "Offline API contract analog",
        "cross_type": None,
        "guid": "contract-api-analog-guid",
        "source": "official_api",
        "stocks": [
            {
                "basePrice": 1000,
                "name": "Offline API warehouse",
                "tariffDeliveryTimingWithTimezone": {
                    "start": "2026-07-18T09:00:00+05:00",
                    "end": "2026-07-18T18:00:00+05:00",
                },
            }
        ],
    }
    payloads = {
        "success": {
            "ok": True,
            "products": [
                {
                    "name": "Offline API contract part",
                    "brand": "ROSSKO",
                    "id": "contract-product-guid",
                    "article": article,
                }
            ],
            "analogs": [analog],
        },
        "empty": {"ok": True, "products": [], "analogs": []},
        "retryable_network": error_payload("network", True),
        "nonretryable_http": error_payload("unexpected", False),
        "mixed_stock_prices": {
            "ok": True,
            "stocks": _stocks({
                "stocks": [
                    {"price": "not-a-number", "description": "invalid"},
                    {"price": "1250.50", "description": "valid"},
                ]
            }),
        },
    }
    emit(
        payloads.get(
            os.getenv("ROSSKO_CONTRACT_CASE", ""),
            error_payload("invalid_contract_case", False),
        )
    )


def main():
    raw = sys.argv[1] if len(sys.argv) > 1 else ""
    candidates = [part.strip() for part in raw.split("|") if part.strip()]
    if not candidates:
        emit(error_payload("missing_args", False))
        return
    if os.getenv("ROSSKO_CONTRACT_TEST") == "1":
        emit_contract_case(candidates[0])
        return
    key1 = os.getenv("ROSSKO_KEY1", "")
    key2 = os.getenv("ROSSKO_KEY2", "")
    if not key1 or not key2:
        emit(error_payload("missing_keys", False))
        return

    try:
        from requests import Session
        from zeep import Client
        from zeep.transports import Transport

        wsdl = os.getenv("ROSSKO_WSDL", "https://api.rossko.ru/service/v2.1/GetSearch?wsdl")
        session = Session()
        transport = Transport(session=session, timeout=15, operation_timeout=15)
        client = Client(wsdl=wsdl, transport=transport)
        delivery_id = os.getenv("ROSSKO_DELIVERY_ID", "000000002")
        address_id = int(os.getenv("ROSSKO_ADDRESS_ID", "0"))
        for candidate in candidates:
            if os.getenv("ROSSKO_DEBUG") == "1":
                logging.getLogger(__name__).error("GetSearch candidate=%s key1_present=%s key2_present=%s", candidate, bool(key1), bool(key2))
            response = client.service.GetSearch(key1, key2, candidate, delivery_id, address_id)
            result = _value(response, "SearchResult", response)
            parts = _items(_value(result, "PartsList", None))
            if not _value(result, "success", True):
                raise RuntimeError(_value(result, "message", "Rossko GetSearch failed"))
            if parts:
                original = parts[0]
                original_id = _value(original, "guid", "")
                analogs = []
                for part in _items(_value(original, "crosses", None)):
                    analogs.append(_part_analog(part, original_id))
                emit({"ok": True, "products": [_part_product(part) for part in parts], "analogs": analogs})
                return
        emit({"ok": True, "products": [], "analogs": []})
    except Exception as exc:
        emit(_classify(exc))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"rossko_api_search failed: {exc}", file=sys.stderr)
        emit(error_payload("unexpected", False, str(exc)))
