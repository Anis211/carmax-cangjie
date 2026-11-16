package carmax_server.parts

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

func row(id: String, number: String, name: String): JsonObject {
    jsonObjectOf([("id", JsonString(id)), ("partNumber", JsonString(number)), ("goodsName", JsonString(name))])
}

func numbers(parts: Array<JsonObject>): Array<String> {
    parts |> map { p: JsonObject => jsonText(p, "partNumber") } |> collectArray
}

func callout(oem: String, nsi: String, code: String, x: Int64): JsonObject {
    JsonValue.fromStr("{\"oemCode\": \"${oem}\", \"nsiPartId\": \"${nsi}\", \"codeOnImage\": \"${code}\", \"unitId\": \"u1\", " +
        "\"imagePositions\": [{\"x1\": ${x}, \"x2\": ${x + 50}, \"y1\": 10, \"y2\": 25, \"code\": \"${code}\"}]}").asObject()
}

@Test
class UnitPartsTest {
    let rows = [row("NSIN1", "A-1", "Втулка стабилизатора | перед |"), row("NSIN2", "A-2", "Втулка рычага | перед |"),
        row("NSIN3", "A-3", "Втулка стабилизатора | зад |"), row("NSIN4", "A-4", "Стойка стабилизатора | перед |"),
        row("NSIN5", "A-5", "Втулка стабилизатора | перед прав |")]

    @TestCase
    func gatesUnitRowsByTheSearchIntent(): Unit {
        let query = PartQuery.fromIntent(buildSearchIntent("втулка стабилизатора передняя левая"))
        @Expect(numbers(filterPartsForQuery(query, rows)), ["A-1"])
        @Expect(numbers(rankPartsForQuery(query, rows)), ["A-1"])
        let both = PartQuery.fromIntent(buildSearchIntent("втулки стабилизатора передние правая и левая"))
        @Expect(numbers(filterPartsForQuery(both, rows)), ["A-1", "A-5"])
        @Expect(rankPartsForQuery(PartQuery.fromIntent(buildSearchIntent("фильтр масляный")), rows).size, 0)
    }

    @TestCase
    func keepsOnlyPicksThatAreRealRowsOfTheUnit(): Unit {
        let originals = rows.concat([row("NSIN6", "A-1", "Втулка стабилизатора дубль")])
        let picks = [row("NSIN2", "A-2", "x"), jsonObjectOf([("partNumber", JsonString("A-3"))]), jsonObjectOf([("partNumber", JsonString("A-1"))]),
            row("FAKE", "A-4", "x"), row("NSIN2", "A-2", "again")]
        @Expect(numbers(normalizePartCandidates(picks, originals)), ["A-2", "A-3"])
        let query = PartQuery.fromIntent(buildSearchIntent("втулка стабилизатора передняя"))
        @Expect(numbers(selectValidatedPartCandidates(query, [row("NSIN2", "A-2", "x")], rows)), ["A-1", "A-5"])
    }

    @TestCase
    func ordersNestedPositionsByWhereTheDiagramDrawsThem(): Unit {
        let candidates = [row("NSIN1", "A-1", "Втулка рычага"), row("NSIN2", "A-2", "Втулка рычага"), row("X", "A-9", "Нет на схеме")]
        let diagram = [callout("A1", "NSIN1", "11", 40), callout("A-2", "NSIN2", "12", 300)]
        let rear = orderCandidatesByDiagramPosition(candidates, diagram, "u1", "rear")
        @Expect(numbers(rear.ordered), ["A-2", "A-1", "A-9"])
        @Expect((rear.applied, rear.changed, rear.reason) == (true, true, "rightmost_callout_is_rear"), true)
        @Expect(orderCandidatesByDiagramPosition(candidates, diagram, "u1", "front").changed, false)
        @Expect(orderCandidatesByDiagramPosition(candidates, diagram, "u1", "").reason, "no_component_position")
        let close = [callout("A1", "NSIN1", "11", 40), callout("A-2", "NSIN2", "12", 45)]
        @Expect(orderCandidatesByDiagramPosition(candidates, close, "u1", "rear").reason, "diagram_positions_indistinct")
        @Expect(candidateMatchesDiagramPart(row("NSIN1", "a 1", "x"), "A1", "NSIN9"), false)
        @Expect(candidateMatchesDiagramPart(row("12345", "a 1", "x"), "A1", "NSIN9"), true)
    }

    @TestCase
    func checksThatPicksAreTheSameKindOfPart(): Unit {
        let names = [IdentityCandidate("", "Рычаг подвески"), IdentityCandidate("", "Сайлентблок рычага")]
        let noJev: IdentityJev = { _: String, _: Array<String> => None }
        let prompts = ArrayList<String>()
        let verdict = verifyPartIdentity("рычаг передний", names, { prompt: String =>
            prompts.add(prompt)
            "```json\n{\"keepIndexes\": [0, 0, 7]}\n```"
        }, jev: noJev)
        @Expect((verdict.kept, verdict.applied) == ([0], true), true)
        @Expect(prompts[0].contains("REQUESTED PART: \"рычаг передний\"\nCANDIDATES:\n0) Рычаг подвески\n1) Сайлентблок рычага"), true)
        let fromJev = verifyPartIdentity("рычаг", names, { _: String => throw Exception("unused") }, jev: { _: String, _: Array<String> => Some([1]) })
        @Expect((fromJev.kept, fromJev.applied) == ([1], true), true)
        let jevEmpty = verifyPartIdentity("рычаг", names, { _: String => "{\"keepIndexes\": [1]}" }, jev: { _: String, _: Array<String> => Some(Array<Int64>()) })
        @Expect(jevEmpty.kept, [1])
        let failing = verifyPartIdentity("рычаг", names, { _: String => throw Exception("down") }, jev: noJev)
        @Expect((failing.kept, failing.applied) == ([0, 1], false), true)
        @Expect(verifyPartIdentity("54551-1E000", names, { _: String => "{\"keepIndexes\": []}" }, jev: noJev).applied, false)
        let many = (0..25) |> map { i: Int64 => IdentityCandidate("", "Рычаг ${i}") } |> collectArray
        let batched = verifyPartIdentity("рычаг", many, { _: String => "{\"keepIndexes\": [0]}" }, jev: noJev)
        @Expect(batched.kept, [0, 20])
    }
}
