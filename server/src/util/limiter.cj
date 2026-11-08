package carmax_server.util

import std.collection.*
import std.sync.*
import std.time.*

const MILLIS_PER_SECOND = 1000

public class FixedWindowLimiter {
    let lock = Mutex()
    let windows = HashMap<String, (MonoTime, Int64)>()

    public FixedWindowLimiter(let limit: Int64, let window: Duration) {}

    public func check(key: String): ?Int64 {
        synchronized(lock) {
            let now = MonoTime.now()
            windows.removeIf { _: String, entry: (MonoTime, Int64) => now - entry[0] >= window }
            let (started, count) = windows.get(key) ?? (now, 0)
            if (count >= limit) {
                return max(1, ((window - (now - started)).toMilliseconds() + MILLIS_PER_SECOND - 1) / MILLIS_PER_SECOND)
            }
            windows[key] = (started, count + 1)
            None
        }
    }
}
