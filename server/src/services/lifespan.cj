package carmax_server.services

import std.math.*
import std.unicode.*

public struct LifespanKm {
    public LifespanKm(public let minKm: Int64, public let maxKm: Int64) {}
}

let PART_LIFESPANS: Array<(String, LifespanKm)> = [
    ("колодк", LifespanKm(30000, 50000)),
    ("диск тормоз", LifespanKm(60000, 90000)),
    ("масл", LifespanKm(8000, 10000)),
    ("фильтр", LifespanKm(15000, 30000)),
    ("свеч", LifespanKm(30000, 60000)),
    ("грм", LifespanKm(60000, 90000)),
    ("амортизатор", LifespanKm(60000, 100000)),
    ("стойк", LifespanKm(60000, 100000)),
    ("подшипник", LifespanKm(80000, 120000)),
    ("комплект то", LifespanKm(10000, 15000))
]

public func typicalLifespan(partName: String): ?LifespanKm {
    let name = partName.toLower()
    for ((keyword, lifespan) in PART_LIFESPANS) {
        if (name.contains(keyword)) {
            return lifespan
        }
    }
    None
}

const ASSUMED_KM_PER_YEAR = 15000.0
const MONTHS_PER_YEAR = 12.0
const APPROACHING_URGENCY = 0.8
const STEADY_URGENCY = 0.4

public struct LifespanProgress {
    public LifespanProgress(public let state: String, public let label: String, public let position: Float64,
        public let windowStart: Float64, public let monthsMin: Float64, public let monthsMax: Float64) {}
}

func kmToMonths(km: Int64): Float64 {
    Float64(km) / ASSUMED_KM_PER_YEAR * MONTHS_PER_YEAR
}

public func lifespanProgress(km: LifespanKm, elapsedMonths: Float64): LifespanProgress {
    let monthsMin = kmToMonths(km.minKm)
    let monthsMax = kmToMonths(km.maxKm)
    let urgency = elapsedMonths / monthsMin
    let (state, label) = if (elapsedMonths > monthsMax) {
        ("overdue", "Расчётный срок вышел")
    } else if (urgency >= 1.0) {
        ("due", "Пора показать мастеру")
    } else if (urgency >= APPROACHING_URGENCY) {
        ("approaching", "Скоро стоит проверить")
    } else if (urgency >= STEADY_URGENCY) {
        ("steady", "По сроку замена не требуется")
    } else {
        ("fresh", "По сроку замена не требуется")
    }
    LifespanProgress(state, label, min(1.0, max(0.0, elapsedMonths / monthsMax)), monthsMin / monthsMax, monthsMin,
        monthsMax)
}
