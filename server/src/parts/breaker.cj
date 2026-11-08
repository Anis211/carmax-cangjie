package carmax_server.parts

import std.collection.*
import std.sync.*
import std.time.*
import carmax_server.vendors.*

public const VENDOR_DEADLINE_CODE = "vendor_deadline_exceeded"
const BUCKET_MILLIS = 5000
const VENDOR_FAILURE_RATE = 0.5
const VENDOR_MIN_SAMPLES = 10
const VENDOR_CONSECUTIVE_FAILURES = 3
let STATS_WINDOW = Duration.minute
let VENDOR_COOLDOWN = Duration.second * 30
let SHATEM_COOLDOWN = Duration.minute

public enum CircuitState {
    | Closed | Open | HalfOpen
}

public class CircuitBreaker {
    let lock = Mutex()
    var state = Closed
    var openedAt = MonoTime.now()
    let buckets = ArrayList<(Int64, Int64, Int64)>()
    var halfOpenProbes = 0
    var halfOpenSuccesses = 0
    var consecutiveFailures = 0

    public CircuitBreaker(let name: String, let cooldown!: Duration = Duration.second * 30,
        let failureThreshold!: Float64 = 0.5, let minSamples!: Int64 = 20, let halfOpenMaxProbes!: Int64 = 2,
        let halfOpenSuccessesToClose!: Int64 = 2, let consecutiveFailureThreshold!: Int64 = Int64.Max) {}

    public prop currentState: CircuitState {
        get() { synchronized(lock) { state } }
    }

    public prop failureRun: Int64 {
        get() { synchronized(lock) { consecutiveFailures } }
    }

    public func exec<T>(body: () -> T): T {
        synchronized(lock) {
            if (isOpen() && MonoTime.now() - openedAt < cooldown) {
                throw VendorError("circuit_open", false)
            }
            if (isOpen()) {
                moveTo(HalfOpen, "cooldown_elapsed")
                halfOpenProbes = 0
                halfOpenSuccesses = 0
                consecutiveFailures = 0
            }
            if (isHalfOpen()) {
                if (halfOpenProbes >= halfOpenMaxProbes) {
                    throw VendorError("circuit_half_open_busy", false)
                }
                halfOpenProbes++
            }
        }
        let result = try {
            body()
        } catch (e: Exception) {
            if ((e as VendorError)?.code != VENDOR_DEADLINE_CODE) {
                recordFailure()
            }
            throw e
        }
        recordSuccess()
        result
    }

    func recordSuccess(): Unit {
        synchronized(lock) {
            record(true)
            consecutiveFailures = 0
            if (isHalfOpen()) {
                halfOpenSuccesses++
                if (halfOpenSuccesses >= halfOpenSuccessesToClose) {
                    moveTo(Closed, "half_open_recovered")
                    buckets.clear()
                }
            } else if (shouldOpen()) {
                moveTo(Open, "failure_rate")
            }
        }
    }

    func recordFailure(): Unit {
        synchronized(lock) {
            record(false)
            consecutiveFailures++
            if (isHalfOpen()) {
                moveTo(Open, "half_open_probe_failed")
            } else if (!isOpen() && shouldOpen()) {
                moveTo(Open, "failure_rate")
            } else if (!isOpen() && consecutiveFailures >= consecutiveFailureThreshold) {
                moveTo(Open, "consecutive_failures")
            }
        }
    }

    func isOpen(): Bool {
        match (state) {
            case Open => true
            case _ => false
        }
    }

    func isHalfOpen(): Bool {
        match (state) {
            case HalfOpen => true
            case _ => false
        }
    }

    func moveTo(next: CircuitState, reason: String): Unit {
        if (stateName(next) == stateName(state)) {
            return
        }
        println("[VendorBreaker] ${name}: ${stateName(state)} -> ${stateName(next)} (${reason})")
        state = next
        if (isOpen()) {
            openedAt = MonoTime.now()
        }
    }

    func record(success: Bool): Unit {
        let now = DateTime.now().toUnixTimeStamp().toMilliseconds()
        buckets.removeIf { bucket: (Int64, Int64, Int64) => bucket[0] < now - STATS_WINDOW.toMilliseconds() }
        let start = now / BUCKET_MILLIS * BUCKET_MILLIS
        var successes = 0
        var failures = 0
        for (i in 0..buckets.size where buckets[i][0] == start) {
            successes = buckets[i][1]
            failures = buckets[i][2]
            buckets.remove(at: i)
            break
        }
        buckets.add(if (success) { (start, successes + 1, failures) } else { (start, successes, failures + 1) })
    }

    func shouldOpen(): Bool {
        var successes = 0
        var failures = 0
        for ((_, s, f) in buckets) {
            successes += s
            failures += f
        }
        let total = successes + failures
        total >= minSamples && total > 0 && Float64(failures) / Float64(total) >= failureThreshold
    }
}

public func stateName(state: CircuitState): String {
    match (state) {
        case Closed => "CLOSED"
        case Open => "OPEN"
        case HalfOpen => "HALF_OPEN"
    }
}

let vendorBreakers = HashMap<String, CircuitBreaker>()
let vendorBreakersLock = Mutex()

public func vendorBreaker(name: String): CircuitBreaker {
    synchronized(vendorBreakersLock) {
        if (let Some(existing) <- vendorBreakers.get(name)) {
            return existing
        }
        let created = CircuitBreaker(name, cooldown: if (name == "shatem") { SHATEM_COOLDOWN } else { VENDOR_COOLDOWN },
            failureThreshold: VENDOR_FAILURE_RATE, minSamples: VENDOR_MIN_SAMPLES,
            consecutiveFailureThreshold: VENDOR_CONSECUTIVE_FAILURES)
        vendorBreakers[name] = created
        created
    }
}

public func isCircuitOpenError(error: VendorError): Bool {
    error.code == "circuit_open" || error.code == "circuit_half_open_busy"
}
