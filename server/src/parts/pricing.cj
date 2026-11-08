package carmax_server.parts

import std.collection.*
import std.math.*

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
