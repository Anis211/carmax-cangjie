package carmax_server.services

import std.collection.*
import std.math.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.util.*

public struct LoyaltyTier {
    public LoyaltyTier(public let level: Int64, public let key: String, public let name: String,
        public let percent: Int64, public let purchases: Int64, public let spend: ?Float64) {}

    func toJson(): JsonValue {
        jsonOf([("level", JsonInt(level)), ("key", JsonString(key)), ("name", JsonString(name)),
            ("percent", JsonInt(percent)), ("purchases", JsonInt(purchases)),
            ("spend", spend.map { s => JsonFloat(s) } ?? JsonNull())])
    }
}

public let LOYALTY_TIERS: Array<LoyaltyTier> = [
    LoyaltyTier(1, "start", "Старт", 2, 1, None),
    LoyaltyTier(2, "silver", "Серебро", 5, 3, 150000.0),
    LoyaltyTier(3, "gold", "Золото", 8, 6, 400000.0),
    LoyaltyTier(4, "platinum", "Платина", 11, 10, 800000.0),
    LoyaltyTier(5, "max", "Максимум", 15, 16, 1500000.0)
]

let NO_CARD = LoyaltyTier(0, "none", "Без карты", 0, 0, None)

public struct LoyaltyCard {
    public LoyaltyCard(public let tier: LoyaltyTier, public let next: ?LoyaltyTier,
        public let purchasesRemaining: Int64, public let spendRemaining: ?Float64, public let progress: Float64) {}

    public prop hasCard: Bool {
        get() { tier.level > 0 }
    }
}

public func resolveLoyaltyCard(purchases: Int64, spend: Float64): LoyaltyCard {
    let counted = max(0, purchases)
    let spent = max(0.0, spend)
    var level = 0
    for (tier in LOYALTY_TIERS) {
        let bySpend = match (tier.spend) {
            case Some(threshold) => spent >= threshold
            case None => false
        }
        if (counted >= tier.purchases || bySpend) {
            level = tier.level
        }
    }
    let tier = if (level == 0) { NO_CARD } else { LOYALTY_TIERS[level - 1] }
    if (level == LOYALTY_TIERS.size) {
        return LoyaltyCard(tier, None, 0, None, 1.0)
    }
    let next = LOYALTY_TIERS[level]
    let fromPurchases = Float64(counted - tier.purchases) / Float64(max(1, next.purchases - tier.purchases))
    let spendFloor = tier.spend ?? 0.0
    let fromSpend = match (next.spend) {
        case Some(threshold) => (spent - spendFloor) / max(1.0, threshold - spendFloor)
        case None => 0.0
    }
    LoyaltyCard(tier, next, max(0, next.purchases - counted), next.spend.map { s => max(0.0, s - spent) },
        min(1.0, max(0.0, max(fromPurchases, fromSpend))))
}

public func describeNextLevel(card: LoyaltyCard): String {
    let next = card.next ?? return "Максимальный уровень: ${card.tier.percent}% на запчасти и работы."
    let routes = ArrayList<String>()
    if (card.purchasesRemaining > 0) {
        routes.add("${card.purchasesRemaining} ${ruPlural(card.purchasesRemaining, "покупка", "покупки", "покупок")}")
    }
    if (let Some(spend) <- card.spendRemaining) {
        if (spend > 0.0) {
            routes.add(wholeTenge(spend))
        }
    }
    if (routes.isEmpty()) {
        return "Уровень «${next.name}» уже доступен"
    }
    "До уровня «${next.name}» — ещё ${String.join(routes.toArray(), delimiter: " или ")}"
}

const WHOLE_PERCENT = 100.0
const PERCENT_HUNDREDTHS = 100.0
let MAX_LOYALTY_PERCENT = Float64(LOYALTY_TIERS[LOYALTY_TIERS.size - 1].percent)

public struct VisitDiscount {
    VisitDiscount(public let listTotal: Float64, public let total: Float64, public let percent: Float64) {}

    public prop saved: Float64 {
        get() { listTotal - total }
    }
}

public func normalizeLoyaltyPercent(value: Float64): Float64 {
    if (value.isNaN() || value <= 0.0 || value > MAX_LOYALTY_PERCENT) { 0.0 } else { value }
}

public func discountedPrice(price: Float64, percent: Float64): Float64 {
    let rate = normalizeLoyaltyPercent(percent)
    if (!isPriceable(price) || rate == 0.0) {
        return price
    }
    let reduced = floor(price * (WHOLE_PERCENT - rate) / WHOLE_PERCENT / PRICE_ROUNDING) * PRICE_ROUNDING
    if (reduced >= PRICE_ROUNDING) { reduced } else { price }
}

public func clientDiscountFromItems(items: Array<(Float64, ?Float64)>): Float64 {
    var highest = 0.0
    for ((price, listPrice) in items) {
        if (let Some(list) <- listPrice) {
            if (list > 0.0 && list > price) {
                highest = max(highest, floor((list - price) / list * WHOLE_PERCENT * PERCENT_HUNDREDTHS + 0.5) / PERCENT_HUNDREDTHS)
            }
        }
    }
    highest
}

public func discountVisitTotal(total: Float64, percent: Float64): VisitDiscount {
    let base = if (total.isNaN()) { 0.0 } else { total }
    let rate = normalizeLoyaltyPercent(percent)
    if (base <= 0.0 || rate == 0.0) {
        return VisitDiscount(base, base, 0.0)
    }
    VisitDiscount(base, discountedPrice(base, rate), rate)
}
