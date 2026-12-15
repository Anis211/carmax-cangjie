package carmax_server.parts

import std.collection.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public let SCAN_VENDORS = ["rossko", "alatrade", "shatem", "autotrade"]
let SCAN_VENDOR_TIMEOUT = Duration.second * 55
let PREFERRED_LOCATIONS = ["astana", "астана"]
const BUSINESS_TIME_ZONE = "Asia/Almaty"
const DAYS_IN_WEEK = 7
const LAST_DAY_OF_THIS_WEEK = 6
const LAST_DAY_OF_NEXT_WEEK = 13

public enum AvailabilityStatus {
    | InStock | KnownNoStock | NotCarried | Unreachable | NotQueried

    public func code(): String {
        match (this) {
            case InStock => "in_stock"
            case KnownNoStock => "known_no_stock"
            case NotCarried => "not_carried"
            case Unreachable => "unreachable"
            case NotQueried => "not_queried"
        }
    }

    public func isConclusive(): Bool {
        match (this) {
            case InStock | KnownNoStock | NotCarried => true
            case _ => false
        }
    }
}

public class VendorScan {
    VendorScan(public let vendor: String, public let result: VendorResult, public let reason!: ?String = None) {}
}

public class VendorAvailability {
    VendorAvailability(public let vendor: String, public let status: AvailabilityStatus,
        public let rows: ArrayList<JsonObject>, public let offerCount: Int64, public let reason: ?String) {}
}

public class AvailabilityReport {
    AvailabilityReport(public let article: String, public let vendors: ArrayList<VendorAvailability>,
        public let here: ArrayList<JsonObject>, public let elsewhere: ArrayList<JsonObject>) {}

    public prop found: Bool {
        get() { !here.isEmpty() || !elsewhere.isEmpty() }
    }

    public prop foundHere: Bool {
        get() { !here.isEmpty() }
    }

    public func toJson(): JsonObject {
        var cheapest: ?Float64 = None
        for (row in here.toArray().concat(elsewhere.toArray())) {
            if (let Some(price: JsonFloat) <- row.get("price")) {
                cheapest = min(cheapest ?? price.getValue(), price.getValue())
            }
        }
        let count = { wanted: (AvailabilityStatus) -> Bool =>
            JsonInt(vendors.toArray() |> filter { entry: VendorAvailability => wanted(entry.status) } |> count)
        }
        let coverage = JsonObject()
        coverage.put("queried", count { status: AvailabilityStatus => status.code() != NotQueried.code() })
        coverage.put("answered", count { status: AvailabilityStatus => status.isConclusive() })
        coverage.put("unreachable", count { status: AvailabilityStatus => status.code() == Unreachable.code() })
        coverage.put("withStock", count { status: AvailabilityStatus => status.code() == InStock.code() })
        let report = JsonObject()
        report.put("article", JsonString(article))
        report.put("vendors", JsonArray(vendors |> map { entry: VendorAvailability =>
            let vendor = JsonObject()
            vendor.put("vendor", JsonString(entry.vendor))
            vendor.put("status", JsonString(entry.status.code()))
            vendor.put("rows", JsonArray(entry.rows |> map { row: JsonObject => (row as JsonValue).getOrThrow() } |> collectArrayList))
            vendor.put("offerCount", JsonInt(entry.offerCount))
            vendor.put("reason", entry.reason.map { reason: String => (JsonString(reason) as JsonValue).getOrThrow() } ?? JsonNull())
            (vendor as JsonValue).getOrThrow()
        } |> collectArrayList))
        report.put("here", JsonArray(here |> map { row: JsonObject => (row as JsonValue).getOrThrow() } |> collectArrayList))
        report.put("elsewhere", JsonArray(elsewhere |> map { row: JsonObject => (row as JsonValue).getOrThrow() } |> collectArrayList))
        report.put("found", JsonBool(found))
        report.put("foundHere", JsonBool(foundHere))
        report.put("cheapest", cheapest.map { price: Float64 => (JsonFloat(price) as JsonValue).getOrThrow() } ?? JsonNull())
        report.put("coverage", coverage)
        report
    }
}

public func scanArticle(db: Db, article: String, partName!: String = "", vendors!: Array<String> = SCAN_VENDORS,
    timeout!: Duration = SCAN_VENDOR_TIMEOUT): ArrayList<VendorScan> {
    let running = vendors |> map { vendor: String =>
        (vendor, spawn { scanVendor(db, vendor, article, partName, timeout) })
    } |> collectArray
    let scans = ArrayList<VendorScan>(running |> map { pair: (String, Future<VendorScan>) => pair[1].get() } |> collectArray)
    for (vendor in SCAN_VENDORS where !vendors.contains(vendor)) {
        scans.add(VendorScan(vendor, VendorResult(None, ArrayList<VendorOffer>()), reason: "not_queried"))
    }
    scans
}

func scanVendor(db: Db, vendor: String, article: String, partName: String, timeout: Duration): VendorScan {
    let search = { =>
        match (vendor) {
            case "rossko" =>
                let session = try { rosskoAuth(db) } catch (_: VendorError) { "" }
                mapRosskoOffers(rosskoLink(db, article, partName: partName, session: session), article)
            case "alatrade" => mapAlatradeOffers(alatradeSearch(alatradeAuth(db), article, partName: partName), article)
            case "shatem" =>
                mapShatemOffers(shatemSearch(shatemAuth(db), article, agreement: shatemAgreement()), article)
            case "autotrade" => mapAutotradeOffers(autotradeSearch(autotradeAuth(db), article), article)
            case _ => throw VendorError("unknown_vendor", false)
        }
    }
    try {
        VendorScan(vendor, spawn { search() }.get(timeout))
    } catch (_: TimeoutException) {
        VendorScan(vendor, VendorResult(None, ArrayList<VendorOffer>(), failed: true), reason: "timeout")
    } catch (e: VendorError) {
        VendorScan(vendor, VendorResult(None, ArrayList<VendorOffer>(), failed: true), reason: e.code)
    } catch (e: Exception) {
        VendorScan(vendor, VendorResult(None, ArrayList<VendorOffer>(), failed: true), reason: "vendor_failed")
    }
}

public func classifyVendorResult(scan: VendorScan): VendorAvailability {
    if (scan.reason == Some("not_queried")) {
        return VendorAvailability(scan.vendor, NotQueried, ArrayList<JsonObject>(), 0, None)
    }
    if (scan.result.failed) {
        return VendorAvailability(scan.vendor, Unreachable, ArrayList<JsonObject>(), 0, scan.reason)
    }
    let offerCount = scan.result.analogs.size
    let rows = warehouseRows(scan.result, scan.vendor)
    let status = if (!rows.isEmpty()) { InStock } else if (offerCount > 0) { KnownNoStock } else { NotCarried }
    VendorAvailability(scan.vendor, status, rows, offerCount, None)
}

public func buildAvailabilityReport(article: String, scans: ArrayList<VendorScan>): AvailabilityReport {
    let vendors = ArrayList<VendorAvailability>(scans |> map { scan: VendorScan => classifyVendorResult(scan) } |> collectArray)
    let here = ArrayList<JsonObject>()
    let elsewhere = ArrayList<JsonObject>()
    for (entry in vendors) {
        for (row in entry.rows) {
            let place = "${jsonText(row, "warehouse")} ${jsonText(row, "city")}".trimAscii().toLower()
            if (PREFERRED_LOCATIONS |> any { location: String => place.contains(location) }) {
                here.add(row)
            } else {
                elsewhere.add(row)
            }
        }
    }
    AvailabilityReport(article, vendors, here, elsewhere)
}

public func summarizeScan(reports: Array<AvailabilityReport>): JsonObject {
    let confirmed = ArrayList<JsonValue>()
    let unknown = ArrayList<JsonValue>()
    let inconclusive = ArrayList<JsonValue>()
    for (report in reports where report.article != "") {
        if (report.found) {
            confirmed.add(JsonString(report.article))
        } else if (report.vendors.toArray() |> all { entry: VendorAvailability => entry.status.isConclusive() }) {
            unknown.add(JsonString(report.article))
        } else {
            inconclusive.add(JsonString(report.article))
        }
    }
    var best: ?AvailabilityReport = None
    for (report in reports where report.foundHere) {
        best = report
        break
    }
    if (best.isNone()) {
        for (report in reports where report.found) {
            best = report
            break
        }
    }
    let summary = JsonObject()
    summary.put("confirmedArticles", JsonArray(confirmed))
    summary.put("unknownArticles", JsonArray(unknown))
    summary.put("inconclusiveArticles", JsonArray(inconclusive))
    summary.put("bestArticle", best.map { report: AvailabilityReport => (JsonString(report.article) as JsonValue).getOrThrow() } ?? JsonNull())
    summary.put("anyFound", JsonBool(!confirmed.isEmpty()))
    summary
}

public func describeAvailability(value: String, now!: DateTime = DateTime.now()): ?String {
    let raw = value.trimAscii()
    if (raw == "") {
        return None
    }
    let zone = TimeZone.load(BUSINESS_TIME_ZONE)
    let delivery = calendarDay(raw, zone) ?? return None
    let today = now.inTimeZone(zone)
    let todayStart = DateTime.of(year: today.year, month: today.month, dayOfMonth: today.dayOfMonth, timeZone: TimeZone.UTC)
    let days = (delivery - todayStart).toDays()
    if (days <= 0) {
        return "сегодня"
    }
    match (days) {
        case 1 => "завтра"
        case 2 => "послезавтра"
        case _ where days <= LAST_DAY_OF_THIS_WEEK => "через ${days} ${ruPlural(days, "день", "дня", "дней")}"
        case _ where days <= LAST_DAY_OF_NEXT_WEEK => "через неделю"
        case _ =>
            let weeks = days / DAYS_IN_WEEK
            "через ${weeks} ${ruPlural(weeks, "неделю", "недели", "недель")}"
    }
}

func calendarDay(raw: String, zone: TimeZone): ?DateTime {
    let local = try {
        DateTime.parse(raw, "yyyy-MM-dd")
    } catch (_: Exception) {
        let millis = timestamp(raw)
        if (millis == Int64.Max) {
            return None
        }
        DateTime.ofEpoch(second: millis / 1000, nanosecond: 0).inTimeZone(zone)
    }
    DateTime.of(year: local.year, month: local.month, dayOfMonth: local.dayOfMonth, timeZone: TimeZone.UTC)
}

func warehouseRows(result: VendorResult, vendor: String): ArrayList<JsonObject> {
    let rows = ArrayList<JsonObject>()
    for (offer in result.analogs) {
        for (stock in offer.stocks) {
            let quotable = !(stock.partPrice is JsonNull) || !(stock.availability is JsonNull) ||
                !(stock.inventory is JsonNull) || stock.place != "" || stock.deliveryStart != ""
            if (!quotable) {
                continue
            }
            let price = numeric(stock.partPrice)
            let quantity = numeric(if (stock.availability is JsonNull) { stock.inventory } else { stock.availability })
            let row = JsonObject()
            row.put("vendor", JsonString(vendor))
            row.put("article", JsonString(offer.article))
            row.put("brand", JsonString(offer.brand))
            row.put("name", JsonString(offer.name))
            row.put("isOriginal", JsonBool(offer.isOriginal))
            row.put("warehouse", JsonString(if (stock.place != "") { stock.place } else if (stock.city != "") { stock.city } else { stock.location }))
            row.put("city", if (stock.city == "") { JsonNull() } else { JsonString(stock.city) })
            row.put("price", if (price.isNaN()) { JsonNull() } else { JsonFloat(price) })
            row.put("currency", JsonString(stock.currency))
            row.put("quantity", if (quantity.isNaN()) { JsonNull() } else { JsonFloat(quantity) })
            row.put("deliveryStart", if (stock.deliveryStart == "") { JsonNull() } else { JsonString(stock.deliveryStart) })
            row.put("deliveryEnd", if (stock.deliveryEnd == "") { JsonNull() } else { JsonString(stock.deliveryEnd) })
            row.put("fromCache", JsonBool(false))
            rows.add(row)
        }
    }
    rows
}
