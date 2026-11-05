package carmax_server.services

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
