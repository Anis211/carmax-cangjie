package carmax_server.parts

import std.collection.*
import std.math.*
import carmax_server.util.*

public const MARGIN_RATE = 0.05
public const PRICE_ROUNDING = 100.0
const CENTS = 100.0
const SMALL_COST_LIMIT = 1000.0
const MIDDLE_COST_LIMIT = 3000.0
const WIDE_BAND_FLOOR = 5000.0
const WIDE_BAND_WIDTH = 5000.0
const SMALL_COST_MULTIPLIER = 2.0
const MIDDLE_ADDEND = 1000.0
const UPPER_MIDDLE_ADDEND = 2000.0
const WIDE_BAND_BASE_STEP = 3000.0
const WIDE_BAND_STEP_INCREMENT = 1000.0
const ONE_CENT = 0.01

public struct MarginBand {
    MarginBand(public let multiplier: Float64, public let addend: Float64) {}
}

const AUTOTRADE_SOURCE = "autotrade"
const AUTOTRADE_PRICE_FACTOR = 0.93

func roundCents(value: Float64): Float64 {
    floor(value * CENTS + 0.5) / CENTS
}

func floorCents(value: Float64): Float64 {
    floor(value * CENTS) / CENTS
}

public func isPriceable(cost: Float64): Bool {
    !cost.isNaN() && !cost.isInf() && cost > 0.0
}

public func marginBandFor(cost: Float64): MarginBand {
    if (!isPriceable(cost)) {
        return MarginBand(1.0, 0.0)
    }
    if (cost < SMALL_COST_LIMIT) {
        return MarginBand(SMALL_COST_MULTIPLIER, 0.0)
    }
    if (cost < MIDDLE_COST_LIMIT) {
        return MarginBand(1.0, MIDDLE_ADDEND)
    }
    if (cost < WIDE_BAND_FLOOR) {
        return MarginBand(1.0, UPPER_MIDDLE_ADDEND)
    }
    let bandsAbove = floor((cost - WIDE_BAND_FLOOR) / WIDE_BAND_WIDTH)
    MarginBand(1.0, WIDE_BAND_BASE_STEP + bandsAbove * WIDE_BAND_STEP_INCREMENT)
}

public func applyRetailMargin(cost: Float64): Float64 {
    if (!isPriceable(cost)) {
        return cost
    }
    let band = marginBandFor(cost)
    ceil(roundCents((cost * band.multiplier + band.addend) * (1.0 + MARGIN_RATE)) / PRICE_ROUNDING) * PRICE_ROUNDING
}

public func sourcePriceFactor(source: String): Float64 {
    if (source.trimAscii().toAsciiLower() == AUTOTRADE_SOURCE) { AUTOTRADE_PRICE_FACTOR } else { 1.0 }
}

public func factoredRetail(cost: Float64, factor: Float64): (Float64, Float64) {
    let retail = applyRetailMargin(cost)
    if (!isPriceable(cost) || factor == 1.0) {
        return (retail, cost)
    }
    (ceil(roundCents(retail * factor) / PRICE_ROUNDING) * PRICE_ROUNDING, roundCents(cost * factor))
}

public func reverseRetailMargin(retail: Float64): ?Float64 {
    if (!isPriceable(retail)) {
        return None
    }
    let upper = retail / (1.0 + MARGIN_RATE)
    let lower = (retail - PRICE_ROUNDING) / (1.0 + MARGIN_RATE)
    let bands = costBands(upper)
    for (i in bands.size - 1..=0 : -1) {
        let (low, high, band) = bands[i]
        let highest = min(floorCents((upper - band.addend) / band.multiplier), floorCents(high - ONE_CENT))
        let lowest = max((lower - band.addend) / band.multiplier, low)
        if (highest >= lowest && applyRetailMargin(highest) == retail) {
            return highest
        }
    }
    None
}

func costBands(maxCost: Float64): ArrayList<(Float64, Float64, MarginBand)> {
    let bands = ArrayList<(Float64, Float64, MarginBand)>([
        (0.0, SMALL_COST_LIMIT, MarginBand(SMALL_COST_MULTIPLIER, 0.0)),
        (SMALL_COST_LIMIT, MIDDLE_COST_LIMIT, MarginBand(1.0, MIDDLE_ADDEND)),
        (MIDDLE_COST_LIMIT, WIDE_BAND_FLOOR, MarginBand(1.0, UPPER_MIDDLE_ADDEND))])
    var low = WIDE_BAND_FLOOR
    while (low <= maxCost) {
        bands.add((low, low + WIDE_BAND_WIDTH, marginBandFor(low)))
        low += WIDE_BAND_WIDTH
    }
    bands
}

public const REPAIR_DISCOUNT_PERCENT = 5.0
const WHOLE_PERCENT = 100.0
const STRIKE = "\u{336}"
const TENGE_SIGN = "₸"
const HUNDREDTHS = 100
const TENTHS = 10

public struct PriceLine {
    public PriceLine(public let price: Float64, public let quantity: Int64) {}
}

public struct RepairDiscountSummary {
    RepairDiscountSummary(public let percent: Float64, public let referenceTotal: Float64, public let total: Float64) {}

    public prop saved: Float64 {
        get() { referenceTotal - total }
    }

    public prop applied: Bool {
        get() { percent > 0.0 && referenceTotal > total }
    }
}

func roundWhole(value: Float64): Float64 {
    floor(value + 0.5)
}

public func normalizeDiscountPercent(value: Float64): Float64 {
    if (value.isNaN() || value.isInf() || value <= 0.0 || value >= WHOLE_PERCENT) { 0.0 } else { value }
}

public func referencePriceFor(price: Float64, percent!: Float64 = REPAIR_DISCOUNT_PERCENT): ?Float64 {
    let rate = normalizeDiscountPercent(percent)
    if (!isPriceable(price) || rate == 0.0) {
        return None
    }
    let marked = roundWhole(price * (WHOLE_PERCENT + rate) / WHOLE_PERCENT)
    if (marked > price) { marked } else { None }
}

public func summarizeRepairDiscount(lines: Array<PriceLine>, percent!: Float64 = REPAIR_DISCOUNT_PERCENT): RepairDiscountSummary {
    let rate = normalizeDiscountPercent(percent)
    var total = 0.0
    var referenceTotal = 0.0
    for (line in lines) {
        let unit = if (line.price.isNaN()) { 0.0 } else { line.price }
        let count = Float64(if (line.quantity == 0) { 1 } else { line.quantity })
        total += unit * count
        referenceTotal += (referencePriceFor(unit, percent: rate) ?? unit) * count
    }
    RepairDiscountSummary(rate, referenceTotal, total)
}

public func formatDiscountMoney(value: Float64): String {
    let whole = Int64(roundWhole(if (value.isNaN()) { 0.0 } else { value }))
    if (whole < 0) { "-${groupThousands(-whole)}" } else { groupThousands(whole) }
}

public func strikeThrough(text: String): String {
    let struck = StringBuilder()
    for (r in text.toRuneArray()) {
        struck.append(r)
        struck.append(STRIKE)
    }
    struck.toString()
}

public func formatReferencePricePair(price: Float64, percent!: Float64 = REPAIR_DISCOUNT_PERCENT): String {
    let now = "${formatDiscountMoney(price)} ${TENGE_SIGN}"
    match (referencePriceFor(price, percent: percent)) {
        case Some(reference) => "${strikeThrough("${formatDiscountMoney(reference)} ${TENGE_SIGN}")} ${now}"
        case None => now
    }
}

public func formatRepairDiscountBlock(summary: RepairDiscountSummary): String {
    if (!summary.applied) {
        return ""
    }
    "Обычная цена: ${strikeThrough("${formatDiscountMoney(summary.referenceTotal)} ${TENGE_SIGN}")}\n" +
        "Скидка за ремонт в нашем сервисе (${formatPercent(summary.percent)}%): −${formatDiscountMoney(summary.saved)} ${TENGE_SIGN}\n" +
        "Ваша цена: ${formatDiscountMoney(summary.total)} ${TENGE_SIGN}"
}

public func formatPercent(value: Float64): String {
    let hundredths = Int64(roundWhole(value * WHOLE_PERCENT))
    let whole = hundredths / HUNDREDTHS
    let rest = hundredths % HUNDREDTHS
    if (rest == 0) {
        whole.toString()
    } else if (rest % TENTHS == 0) {
        "${whole}.${rest / TENTHS}"
    } else {
        "${whole}.${rest.toString().padStart(2, padding: "0")}"
    }
}
