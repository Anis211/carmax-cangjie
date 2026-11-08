package carmax_server.parts

import std.collection.*
import std.random.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.vendors.*

public const SHATEM_AGREEMENT = "KSAGR00684"
let VENDOR_TIMEOUT = Duration.minute
const RETRY_ATTEMPTS = 3
const RETRY_BACKOFF = 1.7
const RETRY_JITTER_MILLIS = 200
let RETRY_FIRST_DELAY = Duration.millisecond * 700
let RETRY_MAX_DELAY = Duration.second * 10
let CLIENT_ERROR_CODES = ["invalid_part_number", "selection_failed", "no_suitable_part", "missing_query"]
let AUTH_REJECTED_CODES = ["auth_expired"]
let jitter = Random()

public func isRetryableVendorError(error: VendorError): Bool {
    if (isCircuitOpenError(error) || isPermanentVendorError(error)) {
        return false
    }
    if (AUTH_REJECTED_CODES.contains(error.code)) {
        return true
    }
    !CLIENT_ERROR_CODES.contains(error.code) && error.retryable
}

public func runWithRetry<T>(name: String, attempts: Int64, body: (Int64) -> T): T {
    var delay = RETRY_FIRST_DELAY
    var failure = VendorError("vendor_failed", true)
    for (attempt in 1..=attempts) {
        try {
            return body(attempt)
        } catch (e: VendorError) {
            failure = e
            let retryable = isRetryableVendorError(e)
            println("[SessionAnalogs] vendor \"${name}\" attempt ${attempt}/${attempts} failed (${e.code}, retryable=${retryable})")
            if (!retryable || attempt == attempts) {
                break
            }
            let next = min(Duration.millisecond * Int64(Float64(delay.toMilliseconds()) * RETRY_BACKOFF + 0.999) +
                Duration.millisecond * jitter.nextInt64(RETRY_JITTER_MILLIS), RETRY_MAX_DELAY)
            sleep(next)
            delay = next
        }
    }
    throw failure
}

public func fetchVendorWithRetry<A, T>(name: String, fetchAuth: (Bool) -> A, fetchAnalog: (A) -> T): T {
    let breaker = vendorBreaker(name)
    let forceRefresh = AtomicBool(false)
    runWithRetry(name, RETRY_ATTEMPTS) { _: Int64 =>
        breaker.exec { =>
            let auth = try {
                fetchAuth(forceRefresh.load())
            } catch (e: VendorError) {
                throw VendorError(e.code, false, payload: e.payload, diagnostic: e.diagnostic)
            }
            try {
                let result = fetchAnalog(auth)
                forceRefresh.store(false)
                result
            } catch (e: VendorError) {
                if (AUTH_REJECTED_CODES.contains(e.code)) {
                    forceRefresh.store(true)
                }
                throw e
            }
        }
    }
}

public func fetchVendorOffers(db: Db, vendorQuery: String, query: String): MergedOffers {
    println("[SessionAnalogs] querying 4 vendor bridges in parallel: rossko, alatrade, shatem, autotrade...")
    let searches = [
        settleVendor("rossko") { =>
            fetchVendorWithRetry("rossko", { refresh: Bool => rosskoAuth(db, forceRefresh: refresh) }) { session: String =>
                withinVendorTimeout { => mapRosskoOffers(rosskoLink(db, vendorQuery, partName: query, session: session), vendorQuery) }
            }
        },
        settleVendor("alatrade") { =>
            fetchVendorWithRetry("alatrade", { refresh: Bool => alatradeAuth(db, forceRefresh: refresh) }) { auth: AlatradeAuth =>
                withinVendorTimeout { => mapAlatradeOffers(alatradeSearch(auth, vendorQuery, partName: query), vendorQuery) }
            }
        },
        settleVendor("shatem") { =>
            fetchVendorWithRetry("shatem", { refresh: Bool => shatemAuth(db, forceRefresh: refresh) }) { auth: ShatemAuth =>
                withinVendorTimeout { => mapShatemOffers(shatemSearch(auth, vendorQuery, agreement: SHATEM_AGREEMENT), vendorQuery) }
            }
        },
        settleVendor("autotrade") { =>
            fetchVendorWithRetry("autotrade", { refresh: Bool => autotradeAuth(db, forceRefresh: refresh) }) { jar: JsonObject =>
                withinVendorTimeout { => mapAutotradeOffers(autotradeSearch(jar, vendorQuery), vendorQuery) }
            }
        }
    ]
    mergeOfferResults(searches |> map { search: Future<VendorResult> => search.get() } |> collectArray)
}

func settleVendor(name: String, search: () -> VendorResult): Future<VendorResult> {
    spawn {
        let started = MonoTime.now()
        try {
            let result = search()
            println("[SessionAnalogs] <- vendor \"${name}\": ${result.analogs.size} offer(s) in ${(MonoTime.now() - started).toMilliseconds()}ms")
            result
        } catch (e: Exception) {
            println("[SessionAnalogs] <- vendor \"${name}\" FAILED after ${(MonoTime.now() - started).toMilliseconds()}ms: ${e.message}")
            VendorResult(None, ArrayList<VendorOffer>(), failed: true)
        }
    }
}

func withinVendorTimeout<T>(call: () -> T): T {
    let running = spawn { call() }
    try {
        running.get(VENDOR_TIMEOUT)
    } catch (_: TimeoutException) {
        throw VendorError("vendor_timeout", false)
    }
}
