package carmax_server.vendors

import std.collection.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*

let CARRETA_ATTEMPT_TIMEOUT = Duration.second * 20
let CARRETA_TIMEOUT = Duration.second * 45
let EXIST_ATTEMPT_TIMEOUT = Duration.second * 95
let EXIST_TIMEOUT = Duration.second * 100
const OFFER_ATTEMPTS = 2
const OFFERS_LIMIT = 5000

public struct Offer {
    Offer(public let brand: String, public let partNumber: String, public let price: ?Float64, public let name: String) {}
}

public func carretaOffers(oemCode: String, deadline!: MonoTime = deadlineIn(CARRETA_TIMEOUT)): Array<Offer> {
    offersFrom("carreta_search.py", oemCode, deadline, CARRETA_ATTEMPT_TIMEOUT)
}

public func existOffers(oemCode: String, deadline!: MonoTime = deadlineIn(EXIST_TIMEOUT)): Array<Offer> {
    offersFrom("exist_search.py", oemCode, deadline, EXIST_ATTEMPT_TIMEOUT)
}

func offersFrom(script: String, oemCode: String, deadline: MonoTime, attemptTimeout: Duration): Array<Offer> {
    let code = oemCode.trimAscii()
    if (code == "") {
        throw VendorError("invalid_oem_code", false)
    }
    let payload = scraperWithRetries(script, [code], OFFER_ATTEMPTS, deadline, [], attemptTimeout: attemptTimeout)
    let offers = match (payload.get("offers")) {
        case Some(list: JsonArray) => list
        case _ => throw VendorError("contract_violation", false)
    }
    expectContract(offers.size() <= OFFERS_LIMIT)
    let valid = ArrayList<Offer>()
    for (item in offers.getItems()) {
        let offer = (item as JsonObject) ?? throw VendorError("contract_violation", false)
        let brand = boundedText(offer.get("brand"), SHORT_TEXT_LIMIT)
        let partNumber = boundedText(offer.get("partNumber"), IDENTIFIER_LIMIT)
        if (brand.trimAscii() == "" || partNumber.trimAscii() == "") {
            continue
        }
        let price = match (offer.get("price")) {
            case Some(number: JsonInt) => Some(Float64(number.getValue()))
            case Some(number: JsonFloat) => Some(number.getValue())
            case _ => None<Float64>
        }
        let name = match (offer.get("name")) {
            case Some(found: JsonString) =>
                let runes = found.getValue().toRuneArray()
                String(runes[..min(runes.size, SHORT_TEXT_LIMIT)])
            case _ => ""
        }
        valid.add(Offer(brand, partNumber, price, name))
    }
    valid.toArray()
}

func boundedText(value: ?JsonValue, limit: Int64): String {
    match (value) {
        case Some(found: JsonString) where found.getValue().toRuneArray().size <= limit => found.getValue()
        case _ => ""
    }
}
