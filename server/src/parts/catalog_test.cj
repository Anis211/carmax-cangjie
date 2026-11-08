package carmax_server.parts

import std.collection.*
import std.env.*
import std.fs.*
import std.process.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*
import carmax_server.vendors.*

func unitFixture(): JsonObject {
    JsonValue.fromStr(String.fromUtf8(File.readFrom("testdata/rossko-unit-info.sample.json"))).asObject()
}

func fixtureParts(): ArrayList<JsonObject> {
    jsonObjects(unitFixture().get("parts"))
}

func fixtureUnitId(): String {
    jsonScalar(unitFixture().get("unit").getOrThrow().asObject().get("id"))
}

func fixturePart(oemCode: String): JsonObject {
    (fixtureParts() |> filter { part: JsonObject => jsonText(part, "oemCode") == oemCode } |> first).getOrThrow()
}

func firstRectangle(part: JsonObject): JsonObject {
    jsonObjects(part.get("imagePositions"))[0]
}

func middle(rectangle: JsonObject, low: String, high: String): Float64 {
    (numeric(rectangle.get(low).getOrThrow()) + numeric(rectangle.get(high).getOrThrow())) / 2.0
}

func selectionError(body: () -> Unit): String {
    try {
        body()
        "none"
    } catch (e: SelectionError) {
        e.code
    }
}

func withCode(part: JsonObject, code: String, rectangle!: ?JsonObject = None): JsonObject {
    let copy = jsonCopy(part)
    copy.put("codeOnImage", JsonString(code))
    let position = jsonCopy(rectangle ?? firstRectangle(part))
    position.put("code", JsonString(code))
    copy.put("imagePositions", JsonArray([position]))
    copy
}

@Test
class CatalogSelectionTest {
    @TestCase
    func keepsOnlyHttpsAllowlistedImagesAtSourceSize(): Unit {
        @Expect(toSourceResolution("https://img.laximo.ru/KIA202404/%size%/cat/1/K/KEURPTC05/5454511.gif?s=7227&k=3efbb0587f23a24ad2837213730b7ea1"),
            "https://img.laximo.ru/KIA202404/source/cat/1/K/KEURPTC05/5454511.gif?s=7227&k=3efbb0587f23a24ad2837213730b7ea1")
        let already = "https://img.laximo.ru/KIA202404/source/cat/1/K/x.gif?s=7227&k=abc"
        @Expect(toSourceResolution(toSourceResolution(already)), already)
        @Expect(toSourceResolution("https://oem-carbrandlogo.rossko.ru/184.png"), "https://oem-carbrandlogo.rossko.ru/184.png")
        @Expect(toSourceResolution("https://img.laximo.ru/a/%size%/b.gif?q=/%size%/"), "https://img.laximo.ru/a/source/b.gif?q=/%size%/")
        let fixtureUrl = toSourceResolution(jsonText(unitFixture().get("unit").getOrThrow().asObject(), "imageUrl"))
        @Expect(fixtureUrl.contains("/source/cat/"), true)
        for (rejected in ["javascript:alert(1)", "data:image/gif;base64,R0lGOD", "http://img.laximo.ru/a/%size%/b.gif",
            "file:///etc/passwd", "https://evil.test/a/%size%/b.gif", "https://img.laximo.ru.evil.test/a.gif",
            "https://evil-laximo.ru/a.gif", "https://notrossko.ru/a.gif", "https://laximo.ru.attacker.example/a.gif",
            "https://user:pass@img.laximo.ru/a.gif", "https://img.laximo.ru:8443/a.gif", "https://127.0.0.1/a.gif",
            "https://169.254.169.254/latest/meta-data", "https://[::1]/a.gif", "https://localhost/a.gif",
            "https://metadata.internal/a.gif", "not a url", "https://", ""]) {
            @Expect(toSourceResolution(rejected), "")
        }
    }

    @TestCase
    func resolvesACalloutCodeOrAPointToOneTarget(): Unit {
        let parts = fixtureParts()
        let unitId = fixtureUnitId()
        let byCode = fixturePart("1140308256K")
        @Expect(resolvePartSelector(parts, unitId, CodeOnImage(jsonText(byCode, "codeOnImage"))).nsiPartId,
            jsonText(byCode, "nsiPartId"))
        let viaPosition = fixturePart("9475037000")
        @Expect(resolvePartSelector(parts, unitId, CodeOnImage(jsonText(firstRectangle(viaPosition), "code"))).oemCode, "9475037000")
        let rectangle = firstRectangle(fixturePart("1140308186K"))
        @Expect(resolvePartSelector(parts, unitId, Position(middle(rectangle, "x1", "x2"), middle(rectangle, "y1", "y2"))).oemCode,
            "1140308186K")
        let edges = firstRectangle(fixturePart("213152A001"))
        for ((x, y) in [("x1", "y1"), ("x2", "y2")]) {
            @Expect(resolvePartSelector(parts, unitId, Position(numeric(edges.get(x).getOrThrow()), numeric(edges.get(y).getOrThrow()))).oemCode,
                "213152A001")
        }
        let twice = fixturePart("263202A001")
        for (box in jsonObjects(twice.get("imagePositions"))) {
            @Expect(resolvePartSelector(parts, unitId, Position(middle(box, "x1", "x2"), middle(box, "y1", "y2"))).oemCode, "263202A001")
        }
        @Expect(resolvePartSelector(parts, unitId, CodeOnImage(jsonText(fixturePart("1433108090"), "codeOnImage"))).oemCode, "1433108090")
        let renamed = jsonCopy(byCode)
        renamed.put("name", JsonString("COMPLETELY DIFFERENT NAME"))
        let withRenamed = ArrayList<JsonObject>([renamed])
        withRenamed.add(all: parts |> filter { part: JsonObject => jsonText(part, "oemCode") != "1140308256K" } |> collectArray)
        @Expect(resolvePartSelector(withRenamed, unitId, CodeOnImage(jsonText(byCode, "codeOnImage"))).oemCode, "1140308256K")
    }

    @TestCase
    func failsClosedOnAmbiguousMissingOrMalformedSelections(): Unit {
        let parts = fixtureParts()
        let unitId = fixtureUnitId()
        let shared = ArrayList<JsonObject>([withCode(fixturePart("1140308256K"), "SHARED"), withCode(fixturePart("1140308186K"), "SHARED")])
        @Expect(selectionError({ => resolvePartSelector(shared, unitId, CodeOnImage("SHARED")) }), "selector_ambiguous")
        let overlap = JsonValue.fromStr("{\"x1\": 10, \"x2\": 20, \"y1\": 10, \"y2\": 20}").asObject()
        let overlapping = ArrayList<JsonObject>([withCode(fixturePart("263102A002"), "A", rectangle: overlap),
            withCode(fixturePart("263122A000"), "B", rectangle: overlap)])
        @Expect(selectionError({ => resolvePartSelector(overlapping, unitId, Position(15.0, 15.0)) }), "selector_ambiguous")
        let code = jsonText(fixturePart("1140308256K"), "codeOnImage")
        @Expect(selectionError({ => resolvePartSelector(parts, "0000000000-no-such-unit", CodeOnImage(code)) }), "selector_not_found")
        @Expect(selectionError({ => resolvePartSelector(parts, unitId, CodeOnImage("NO-SUCH-CALLOUT-CODE")) }), "selector_not_found")
        let bare = jsonCopy(fixturePart("1140308256K"))
        bare.put("imagePositions", JsonArray())
        @Expect(selectionError({ => resolvePartSelector(ArrayList<JsonObject>([bare]), unitId, Position(40.0, 490.0)) }), "selector_not_found")
        let noOem = jsonCopy(fixturePart("1140308256K"))
        noOem.put("oemCode", JsonNull())
        @Expect(selectionError({ => resolvePartSelector(ArrayList<JsonObject>([noOem]), unitId, CodeOnImage(code)) }), "selector_not_found")
        @Expect(selectionError({ => resolvePartSelector(parts, "", CodeOnImage(code)) }), "invalid_selector")
    }

    @TestCase
    func fetchesDetailsAndUnitThenReturnsTheSourceImageAndTarget(): Unit {
        let dir = "${getTempDirectory()}/carmax-catalog-python"
        if (exists(dir)) {
            remove(dir, recursive: true)
        }
        Directory.create(dir)
        File.writeTo("${dir}/python", FANOUT_FAKE_PYTHON.toArray())
        execute("chmod", ["755", "${dir}/python"])
        let unitId = fixtureUnitId()
        let imageUrl = jsonText(unitFixture().get("unit").getOrThrow().asObject(), "imageUrl")
        let details = JsonObject()
        details.put("units", JsonValue.fromStr("[{\"id\": ${unitId}, \"name\": \"Unit\", \"imageUrl\": \"${imageUrl}\"}]"))
        let envelope = { inner: String =>
            let wrapped = JsonObject()
            wrapped.put("ok", JsonBool(true))
            wrapped.put("response_text", JsonString(inner))
            wrapped.toString()
        }
        File.writeTo("${dir}/rossko_details.stdout", envelope(details.toString()).toArray())
        File.writeTo("${dir}/rossko_unit.stdout", envelope(String.fromUtf8(File.readFrom("testdata/rossko-unit-info.sample.json"))).toArray())
        setVariable("PYTHON_EXE", "${dir}/python")
        setVariable("FAKE_PYTHON_DIR", dir)
        let context = CatalogContext("$*ssd-token$", "", "1", "KIA202404", "g1", "", unitId)
        let byCode = fixturePart("1140308256K")
        try {
            let (source, target) = fetchRosskoCatalogSelection(context, CodeOnImage(jsonText(byCode, "codeOnImage")), "K-session")
            @Expect(source.contains("/source/"), true)
            @Expect(target.nsiPartId, jsonText(byCode, "nsiPartId"))
            let missing = CatalogContext("$*ssd-token$", "", "1", "KIA202404", "g1", "", "999")
            @Expect(selectionError({ => fetchRosskoCatalogSelection(missing, CodeOnImage("1"), "K-session") }), "unit_not_found")
            File.writeTo("${dir}/rossko_unit.stdout", envelope("{\"parts\": [{\"oemCode\": 7}]}").toArray())
            let invalid = try {
                fetchRosskoCatalogSelection(context, CodeOnImage("1"), "K-session")
                ""
            } catch (e: VendorError) {
                e.code
            }
            @Expect(invalid, "contract_violation")
        } finally {
            removeVariable("PYTHON_EXE")
        }
    }
}
