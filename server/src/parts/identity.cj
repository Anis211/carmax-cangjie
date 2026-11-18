package carmax_server.parts

import std.collection.*
import stdx.encoding.json.*
import carmax_server.util.*

const MAX_IDENTITY_CHECK_CANDIDATES = 20

let IDENTITY_PROMPT_HEAD = #"""
You verify that a candidate part is genuinely the SAME kind of part as the one requested -- not merely lexically related, sharing a word, or cross-referenced by a supplier's catalog under the same OEM number. A supplier's own cross-reference tagging is not reliable evidence of this: a component that mounts inside the requested assembly is often cross-referenced to its OEM number even though it is a different physical part solving a different repair.

Compare the CORE PRODUCT NOUN of the requested part against each candidate's, in Russian if the text is Russian:
- REJECT a sub-component, bushing, silent block ("втулка", "сайлентблок"), repair kit, or accessory of the requested part. Example: requested "рычаг подвески" (control arm) -> REJECT "втулка нижнего рычага" / "сайлентблок рычага" (the arm's bushing is not the arm).
- ACCEPT genuine equivalents of the requested part itself, including opposite-side/mirror variants, different brands, and different phrasing of the same product.
- The customer describes parts loosely; a catalog lists them tersely. Judge the PHYSICAL PART, not the wording. A catalog's short formal name for an assembly IS the customer's descriptive name for that same assembly. In particular, on strut suspensions "стойка амортизатора" / "амортизаторная стойка" / "стойка подвески" name the very part a catalog lists as plain "Амортизатор" -- ACCEPT those. This does not license accepting a part that MOUNTS ON the assembly (опора, пыльник, отбойник, пружина, втулка): those remain sub-components and stay REJECTED.

Return ONLY valid JSON: {"keepIndexes": [0, 2]} -- the 0-based indexes of candidates that are truly the same kind of part as the request. An empty array is a valid answer.

"""#

public struct IdentityCandidate {
    public IdentityCandidate(public let brand: String, public let name: String) {}

    func label(): String {
        let parts = [brand.trimAscii(), name.trimAscii()] |> filter { p: String => p != "" } |> collectArray
        if (parts.isEmpty()) { "(unnamed)" } else { String.join(parts, delimiter: " — ") }
    }
}

public class IdentityVerdict {
    public IdentityVerdict(public let kept: Array<Int64>, public let applied: Bool) {}
}

public type IdentityJev = (String, Array<String>) -> ?Array<Int64>

public func identityCheckPrompt(requestedPartName: String, candidates: Array<IdentityCandidate>): String {
    let lines = String.join((0..candidates.size) |> map { i: Int64 => "${i}) ${candidates[i].label()}" } |> collectArray, delimiter: "\n")
    "${IDENTITY_PROMPT_HEAD}REQUESTED PART: \"${requestedPartName}\"\nCANDIDATES:\n${lines}"
}

public func parseIdentityCheckResponse(raw: String, candidateCount: Int64): ?Array<Int64> {
    let parsed = try { extractJson(raw) } catch (_: Exception) { return None }
    let indexes = match (parsed.get("keepIndexes")) {
        case Some(list: JsonArray) => list
        case _ => return None
    }
    let kept = ArrayList<Int64>()
    for (i in 0..indexes.size()) {
        match (indexes[i]) {
            case n: JsonInt where n.getValue() >= 0 && n.getValue() < candidateCount && !kept.contains(n.getValue()) => kept.add(n.getValue())
            case _ => ()
        }
    }
    kept.toArray()
}

func identityBatch(name: String, candidates: Array<IdentityCandidate>, checkIdentity: (String) -> String, jev: IdentityJev,
    failOpenOnAllRejected: Bool): IdentityVerdict {
    let everyone = (0..candidates.size) |> collectArray
    try {
        match (jev(name, candidates |> map { c: IdentityCandidate => c.name } |> collectArray)) {
            case Some(kept) where kept.isEmpty() =>
                println("[AnalogIdentityCheck] jev rejected all ${candidates.size} candidate(s) against \"${name}\" -- asking the model before emptying the set")
            case Some(kept) => return IdentityVerdict(kept, true)
            case None => ()
        }
    } catch (e: Exception) {
        println("[AnalogIdentityCheck] jev call failed (${e.message})")
    }
    let raw = try {
        checkIdentity(identityCheckPrompt(name, candidates))
    } catch (e: Exception) {
        println("[AnalogIdentityCheck] model call failed (${e.message})")
        return IdentityVerdict(everyone, false)
    }
    let kept = match (parseIdentityCheckResponse(raw, candidates.size)) {
        case Some(indexes) => indexes
        case None =>
            println("[AnalogIdentityCheck] unparseable model response")
            return IdentityVerdict(everyone, false)
    }
    if (failOpenOnAllRejected && kept.isEmpty()) {
        println("[AnalogIdentityCheck] all ${candidates.size} candidate(s) rejected against unvalidated request text \"${name}\" -- treating as inconclusive and keeping them")
        return IdentityVerdict(everyone, false)
    }
    IdentityVerdict(kept, true)
}

public func verifyPartIdentity(requestedPartName: String, candidates: Array<IdentityCandidate>, checkIdentity: (String) -> String,
    jev!: IdentityJev = { reference: String, names: Array<String> => jevAnalogIdentity(reference, names) },
    failOpenOnAllRejected!: Bool = false): IdentityVerdict {
    let name = requestedPartName.trimAscii()
    if (name == "" || looksLikeArticle(name) || candidates.isEmpty()) {
        return IdentityVerdict((0..candidates.size) |> collectArray, false)
    }
    let kept = ArrayList<Int64>()
    var applied = false
    var start = 0
    while (start < candidates.size) {
        let end = min(start + MAX_IDENTITY_CHECK_CANDIDATES, candidates.size)
        let verdict = identityBatch(name, candidates[start..end], checkIdentity, jev, failOpenOnAllRejected)
        let offset = start
        kept.add(all: verdict.kept |> map { i: Int64 => i + offset } |> collectArray)
        applied = applied || verdict.applied
        start = end
    }
    IdentityVerdict(kept.toArray(), applied)
}
