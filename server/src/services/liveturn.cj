package carmax_server.services

import std.collection.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*

const LIVE_TURN_TTL_MILLIS = 300_000
const MAX_TRACKED_TURNS = 256

public let PROGRESS_STAGES = ["understanding_request", "checking_vehicle", "catalog_search", "compatibility_check",
    "vendor_lookup", "analog_check", "offers_assembly", "image_processing", "order_processing", "reservation_processing",
    "preparing_response"]

func epochMillis(): Int64 {
    DateTime.now().toUnixTimeStamp().toMilliseconds()
}

class LiveTurn {
    LiveTurn(let stage: String, let startedAt: Int64, let updatedAt: Int64) {}
}

public class LiveTurns {
    let lock = Mutex()
    let turns = HashMap<String, LiveTurn>()

    public func begin(key: String): Unit {
        let now = epochMillis()
        synchronized(lock) {
            turns[key] = LiveTurn("", now, now)
            prune(now)
        }
    }

    public func record(key: String, stage: String): Bool {
        if (!PROGRESS_STAGES.contains(stage)) {
            return false
        }
        let now = epochMillis()
        synchronized(lock) {
            turns[key] = LiveTurn(stage, turns.get(key).map { turn: LiveTurn => turn.startedAt } ?? now, now)
            prune(now)
        }
        true
    }

    public func end(key: String): Unit {
        synchronized(lock) { turns.remove(key) }
    }

    public func read(key: String): ?JsonObject {
        let now = epochMillis()
        synchronized(lock) {
            let turn = turns.get(key) ?? return None
            if (now - turn.updatedAt >= LIVE_TURN_TTL_MILLIS) {
                turns.remove(key)
                return None
            }
            jsonObjectOf([("stage", JsonString(turn.stage)), ("startedAt", JsonInt(turn.startedAt)),
                ("updatedAt", JsonInt(turn.updatedAt))])
        }
    }

    func prune(now: Int64): Unit {
        turns.removeIf { _: String, turn: LiveTurn => now - turn.updatedAt >= LIVE_TURN_TTL_MILLIS }
        while (turns.size > MAX_TRACKED_TURNS) {
            let oldest = turns |> fold(("", Int64.Max)) { found: (String, Int64), entry: (String, LiveTurn) =>
                if (entry[1].updatedAt < found[1]) { (entry[0], entry[1].updatedAt) } else { found }
            }
            turns.remove(oldest[0])
        }
    }
}

public let liveTurns = LiveTurns()
