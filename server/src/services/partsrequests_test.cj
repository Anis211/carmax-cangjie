package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

func rankedOffer(brand: String, article: String, verdict: String): RankedOffer {
    let offer = RankedOffer()
    offer.brand = brand
    offer.article = article
    offer.name = "Подшипник ступицы"
    offer.source = "rossko"
    offer.vendorPrice = 12000.0
    offer.availability = 4.0
    offer.compatibility = jsonOf([("status", JsonString(verdict))])
    offer
}

func lineIds(detail: JsonObject): Array<Int64> {
    jsonObjects(detail.get("lines")) |> filter { l: JsonObject => !jsonTruthy(l.get("removed")) } |>
        map { l: JsonObject => integer(l, "id").getOrThrow() } |> collectArray
}

@Test
class PartsRequestsTest {
    @TestCase
    func normalizesArticlesAndLineFields(): Unit {
        @Expect(requestArticle("  04465-33471 "), Some("04465-33471"))
        @Expect(requestArticle("df 4381"), Some("DF 4381"))
        @Expect(requestArticle(""), None<String>)
        @Expect(workspaceCode { requestArticle("-ABC") }, "invalid_article")
        let fields = lineFieldsOf(JsonValue.fromStr("{\"name\": \"Колодки\", \"quantity\": 2, \"quantityUnspecified\": true, " +
            "\"position\": \"перед\"}").asObject())
        @Expect(fields.quantity, None<Int64>)
        @Expect(searchQueryFor("Колодки", fields.placement, Some("Brembo")), "Колодки перед Brembo")
    }

    @TestCase
    func publishesSessionDraftsAndRepublishesChanges(): Unit {
        let db = freshOrderDb()
        let created = db.transaction<JsonObject> { publishPartsRequest(db, 2, 2, 2, "admin") }
        @Expect(jsonText(created, "outcome"), "created")
        let requestId = integer(created, "requestId").getOrThrow()
        @Expect(workspaceCode { db.transaction<JsonObject> { publishPartsRequest(db, 2, 2, 1, "admin") } }, "stale_draft")
        @Expect(jsonText(db.transaction<JsonObject> { publishPartsRequest(db, 2, 2, 2, "admin") }, "outcome"), "unchanged")
        let edited = mutatePartDraft(db, 2, 2, 2, "pr-edit-0001",
            JsonValue.fromStr("{\"type\": \"remove\", \"localId\": \"w2\"}").asObject())
        let republished = db.transaction<JsonObject> { publishPartsRequest(db, 2, 2, integer(edited.draft, "version").getOrThrow(),
            "admin") }
        @Expect(jsonText(republished, "outcome"), "updated")
        @Expect(integer(republished, "revision"), Some(2))
        let detail = partsRequestDetail(db, requestId).getOrThrow()
        @Expect(lineIds(detail).size, 1)
        @Expect(jsonText(objectAt(detail.get("request")), "status"), "submitted")
        let status = sessionRequestStatus(db, 2)
        @Expect(jsonTruthy(status.get("unpublishedChanges")), false)
        @Expect(jsonObjects(listPartsRequests(db, None, false)).size, 1)
        @Expect(jsonObjects(listPartsRequests(db, Some(1), true)).size, 0)
    }

    @TestCase
    func searchesBasketLinesAndAppliesCandidates(): Unit {
        let db = freshOrderDb()
        let requestId = integer(db.transaction<JsonObject> { publishPartsRequest(db, 2, 2, 2, "admin") }, "requestId").getOrThrow()
        let lines = lineIds(partsRequestDetail(db, requestId).getOrThrow())
        updateSearchBasket(db, requestId, "add", [lines[0]], "")
        updateSearchBasket(db, requestId, "note", [lines[0]], "  передний   левый ")
        let batch = startSearchBatch(db, requestId, "batch-0001", "admin")
        @Expect(jsonArrayOf(batch.get("jobIds")).size, 1)
        @Expect(jsonTruthy(startSearchBatch(db, requestId, "batch-0001", "admin").get("duplicate")), true)
        @Expect(workspaceCode { startSearchBatch(db, requestId, "batch-0002", "admin") }, "empty_basket")
        let claimed = claimSearchJobs(db, "test-owner", 3)
        @Expect(claimed.size, 1)
        @Expect(jsonText(claimed[0], "query"), "Ступичный подшипник передний передний левый")
        let events = Events()
        runSearchJob(db, events, claimed[0], "test-owner", { _: String, _: String =>
            SearchOutcome([rankedOffer("SKF", "VKBA3525", "verified"), rankedOffer("FAG", "713610", "weird")], JsonObject()) })
        let detail = partsRequestDetail(db, requestId).getOrThrow()
        let line = jsonObjects(detail.get("lines")) |> filter { l: JsonObject => integer(l, "id") == Some(lines[0]) } |>
            first<JsonObject>
        let result = objectAt(line.getOrThrow().get("result"))
        let candidates = jsonObjects(result.get("candidates"))
        @Expect(candidates.size, 2)
        @Expect(jsonText(candidates[1], "verdict"), "unverified")
        @Expect(jsonTruthy(result.get("stale")), false)
        let candidateId = integer(candidates[0], "id").getOrThrow()
        applySearchCandidate(db, requestId, lines[0], candidateId, false, "admin")
        @Expect(workspaceCode { applySearchCandidate(db, requestId, lines[0], candidateId, false, "admin") }, "article_conflict")
        @Expect(workspaceCode { setPartsRequestStatus(db, requestId, "resolved", "admin") }, "lines_without_article")
        let saved = saveLineArticles(db, requestId, [jsonOf([("lineId", JsonInt(lines[1])), ("article", JsonString("hub-12"))])],
            "admin")
        @Expect(jsonArrayOf(saved.get("saved")).size, 1)
        @Expect(jsonText(setPartsRequestStatus(db, requestId, "resolved", "admin"), "status"), "resolved")
        recordArticleResolution(db, requestId, lines[1], "HUB-12", JsonValue.fromStr("[{\"guid\": \"g1\", \"brand\": \"SKF\", " +
            "\"article\": \"HUB-12\", \"name\": \"Ступица\"}, {\"guid\": \"g2\", \"brand\": \"FAG\", \"article\": \"HUB12\", " +
            "\"name\": \"Ступица\"}]").asArray())
        @Expect(jsonText(selectArticleProduct(db, requestId, lines[1], "g2"), "guid"), "g2")
        @Expect(workspaceCode { selectArticleProduct(db, requestId, lines[1], "g9") }, "product_not_found")
        let failed = startSearchFor(db, requestId, lines[1])
        runSearchJob(db, events, failed, "test-owner", { _: String, _: String => throw Exception("boom") })
        @Expect(db.query("select status from parts_search_jobs where id = $1::int", [jsonScalar(failed.get("id"))])[0],
            Some("error"))
        @Expect(jsonText(retrySearchJob(db, requestId, integer(failed, "id").getOrThrow()), "outcome"), "queued")
    }

    func startSearchFor(db: Db, requestId: Int64, lineId: Int64): JsonObject {
        updateSearchBasket(db, requestId, "add", [lineId], "")
        startSearchBatch(db, requestId, "batch-${lineId}-x", "admin")
        claimSearchJobs(db, "test-owner", 1)[0]
    }
}
