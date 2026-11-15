package carmax_server.util

import std.env.*
import std.time.*

public const OPEN_HOUR = 9
public const CLOSE_HOUR = 20
const DEFAULT_BUSINESS_TIMEZONE = "Asia/Almaty"
const MINUTES_PER_HOUR = 60
let WEEKDAY_NAMES = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

public struct BusinessClock {
    public BusinessClock(public let timeZone: String, public let offset: String, public let date: String,
        public let time: String, public let minutes: Int64, public let weekday: String, public let yesterday: String,
        public let tomorrow: String, public let earliestToday: ?String) {}

    public prop openTime: String {
        get() { hourLabel(OPEN_HOUR) }
    }

    public prop closeTime: String {
        get() { hourLabel(CLOSE_HOUR) }
    }

    public prop line: String {
        get() { "${weekday}, ${date}, ${time} (${timeZone}, ${offset})" }
    }
}

func pad2(value: Int64): String {
    if (value < 10) { "0${value}" } else { "${value}" }
}

func hourLabel(hour: Int64): String {
    "${pad2(hour)}:00"
}

func calendarDate(moment: DateTime): String {
    "${moment.year}-${pad2(Int64(moment.month.toInteger()))}-${pad2(Int64(moment.dayOfMonth))}"
}

public func businessTimeZone(): String {
    match (getVariable("BUSINESS_TIMEZONE")) {
        case Some(zone) where zone.trimAscii() != "" => zone.trimAscii()
        case _ => DEFAULT_BUSINESS_TIMEZONE
    }
}

func earliestStartToday(minutesNow: Int64): ?String {
    if (minutesNow <= OPEN_HOUR * MINUTES_PER_HOUR) {
        return hourLabel(OPEN_HOUR)
    }
    let nextWholeHour = (minutesNow + MINUTES_PER_HOUR - 1) / MINUTES_PER_HOUR
    if (nextWholeHour > CLOSE_HOUR - 1) { None } else { hourLabel(nextWholeHour) }
}

public func describeBusinessNow(now!: DateTime = DateTime.now()): BusinessClock {
    let name = businessTimeZone()
    let local = now.inTimeZone(TimeZone.load(name))
    let offsetMinutes = local.zoneOffset.toMinutes()
    let absolute = abs(offsetMinutes)
    let offset = "UTC${if (offsetMinutes < 0) { "-" } else { "+" }}${pad2(absolute / MINUTES_PER_HOUR)}:" +
        "${pad2(absolute % MINUTES_PER_HOUR)}"
    let minutes = Int64(local.hour) * MINUTES_PER_HOUR + Int64(local.minute)
    BusinessClock(name, offset, calendarDate(local), "${pad2(Int64(local.hour))}:${pad2(Int64(local.minute))}", minutes,
        WEEKDAY_NAMES[Int64(local.dayOfWeek.toInteger())], calendarDate(local.addDays(-1)), calendarDate(local.addDays(1)),
        earliestStartToday(minutes))
}

func abs(value: Int64): Int64 {
    if (value < 0) { -value } else { value }
}
