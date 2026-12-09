package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func referenceRequest(query: String): Request {
    Request("GET", "/api/admin/workspace/reference-vehicles", "", HashMap<String, String>(), query, "", "")
}

func referenceInput(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

func yearText(text: String): String {
    match (parseYearText(text)) {
        case Some((from, to)) => "${from}..${to.map { t: Int64 => t.toString() } ?? ""}"
        case None => "none"
    }
}

@Test
class AdminReferenceTest {
    @TestCase
    func classifiesVinsFrameNumbersAndOddIdentifiers(): Unit {
        let vin = classifyIdentifier("1m8gdm9axkp042788")
        @Expect(vin.kind, "vin")
        @Expect(vin.vinCheck, Some("valid"))
        @Expect(classifyIdentifier("1M8GDM9AYKP042788").vinCheck, Some("invalid"))
        @Expect(classifyIdentifier("WBA8E1C55JA765432").vinCheck, Some("not_applicable"))
        @Expect(classifyIdentifier("JZX90-6568454").kind, "frame")
        let cyrillic = classifyIdentifier("JТDBR32E720123456")
        @Expect(cyrillic.kind, "other")
        @Expect(jsonText(cyrillic.reasons[0].asObject(), "code"), "cyrillic")
        @Expect(jsonText(classifyIdentifier("ABC123").reasons[0].asObject(), "code"), "nonstandard")
        @Expect(yearText("2010-2015"), "2010..2015")
        @Expect(yearText("с 2012 г."), "2012..2012")
        @Expect(yearText("2018–"), "2018..")
        @Expect(parseYearText("недавно").isNone(), true)
    }

    @TestCase
    func addsEditsFindsAndArchivesReferenceVehicles(): Unit {
        let db = freshOrderDb()
        let created = db.transaction<JsonObject> { createReferenceVehicle(db, referenceInput("{\"identifier\": \"JZX90-6568454\", " +
            "\"name\": \"Toyota Mark II\", \"make\": \"Toyota\", \"model\": \"Mark II\", \"yearText\": \"1993-1996\"}"), "x") }
        let id = integer(created, "id").getOrThrow()
        @Expect(workspaceCode { db.transaction<JsonObject> { createReferenceVehicle(db, referenceInput(
            "{\"identifier\": \"JZX90 6568454\", \"name\": \"toyota mark ii\"}"), "x") } }, "duplicate")
        @Expect(workspaceCode { referenceColumns(referenceInput("{\"identifier\": \"AB1\"}")) }, "invalid_input")
        let found = listReferenceVehicles(db, referenceRequest("q=jzx90&year=1995"), 0, REFERENCE_PAGE_SIZE)
        @Expect(jsonObjects(found.get("records")) |> any { r: JsonObject => integer(r, "id") == Some(id) }, true)
        let edited = db.transaction<JsonObject> { updateReferenceVehicle(db, id, referenceInput("{\"engine\": \"2.5 бензин\"}"), "x") }
        @Expect(objectAt(edited.get("changes")).get("engine").isSome(), true)
        let record = referenceVehicle(db, id).getOrThrow()
        @Expect(jsonStrings(record.get("manualFields") ?? JsonArray()).contains("engine"), true)
        db.transaction<JsonObject> { setReferenceArchived(db, id, true, Some("дубль"), "x") }
        @Expect(workspaceCode { db.transaction<JsonObject> { updateReferenceVehicle(db, id, referenceInput("{\"notes\": \"x\"}"), "x") } },
            "archived")
        let archived = listReferenceVehicles(db, referenceRequest("status=archived"), 0, REFERENCE_PAGE_SIZE)
        @Expect(jsonObjects(archived.get("records")).size, 1)
    }
}
