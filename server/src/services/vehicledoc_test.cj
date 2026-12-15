package carmax_server.services

import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*

func documentOf(json: String): DocumentReading {
    readDocumentAnswer(JsonValue.fromStr(json))
}

func readingText(reading: DocumentReading): String {
    "${reading.readable}|${reading.vinCertain}|${reading.vin}|${reading.make}|${reading.model}|${reading.year ?? 0}|${reading.engine}"
}

@Test
class VehicleDocumentTest {
    @TestCase
    func readsTheKazakhRegistrationFields(): Unit {
        @Expect(readingText(documentOf("{\"readable\": true, \"vin\": \"JHMCL96800C000017\", \"vinCertain\": true, " +
            "\"make\": \"HONDA ACCORD\", \"model\": \"\", \"year\": 2004, \"engineCc\": 2354}")),
            "true|true|JHMCL96800C000017|HONDA|ACCORD|2004|2.4")
        @Expect(readingText(documentOf("{\"readable\": true, \"vin\": \"4MBSRDM199E000064\", \"vinCertain\": true, " +
            "\"make\": \"MITSUBISHI\", \"model\": \"GALANT\"}")), "true|true|4MBSRDM199E000064|MITSUBISHI|GALANT|0|")
        let engine = { field: String => documentOf("{\"readable\": true, \"vinCertain\": false, ${field}}").engine }
        @Expect(engine("\"engineCc\": 2354"), "2.4")
        @Expect(engine("\"engineCc\": 1998"), "2.0")
        @Expect(engine("\"engine\": \"2354\""), "2.4")
        @Expect(engine("\"engine\": \"1,6\""), "1.6")
        @Expect(engine("\"engine\": \"2.0\""), "2.0")
        @Expect(engine("\"engineCc\": 110"), "")
        @Expect(engine("\"engineCc\": 1450"), "1.5")
        let rover = documentOf("{\"readable\": true, \"vinCertain\": false, \"make\": \"LAND ROVER DISCOVERY\"}")
        @Expect("${rover.make}|${rover.model}", "LAND ROVER|DISCOVERY")
        let ford = documentOf("{\"readable\": true, \"vinCertain\": false, \"make\": \"Ford\", \"model\": \"Focus\"}")
        @Expect("${ford.make}|${ford.model}", "Ford|Focus")
        @Expect(documentOf("{\"readable\": true, \"vinCertain\": true, \"vin\": \"1HGCM82633A00435X\"}").vinCertain, false)
    }

    @TestCase
    func answersADocumentPhotoWithWhatItRead(): Unit {
        let full = documentOf("{\"readable\": true, \"vin\": \"JHMCL96800C000017\", \"vinCertain\": true, " +
            "\"make\": \"HONDA ACCORD\", \"year\": 2004, \"engineCc\": 2354}")
        @Expect(photoDocumentReply(full), "По фото документа: HONDA ACCORD 2004, двигатель 2.4, VIN JHMCL96800C000017.\nКакая запчасть нужна?")
        let blurred = documentOf("{\"readable\": true, \"vin\": \"JHMCL968?0C000017\", \"vinCertain\": false, \"make\": \"HONDA\"}")
        @Expect(photoDocumentReply(blurred), "По фото документа: HONDA. VIN на фото прочитан не полностью — пришлите его текстом и " +
            "напишите, какая запчасть нужна.")
        @Expect(readPrintedArticle("P576918"), "P576918")
        @Expect(readPrintedArticle("04465-33450"), "04465-33450")
        @Expect(readPrintedArticle("ABC"), "")
        @Expect(readPrintedArticle("P57 6918"), "")
    }

    @TestCase
    func cautionsOnlyTheOrderReadBackOfAReferenceSearch(): Unit {
        let readBack = "🧾 Ваш заказ:\n\n1) Колодки — 12 000 ₸\n\nОформить заказ?"
        @Expect(applyReferenceVinCaution("Нашёл варианты", true), "Нашёл варианты")
        @Expect(applyReferenceVinCaution(readBack, true), "${REFERENCE_VIN_READBACK_REMINDER}\n\n${readBack}")
        @Expect(applyReferenceVinCaution(readBack, false), readBack)
    }

    @TestCase
    func readsEveryNoVinPhrasing(): Unit {
        for (text in ["нету вина", "нету вин", "вина нету", "нет винкода", "винкода нет", "не имею vin", "у меня нет вина",
            "нет вин-кода"]) {
            @Expect(readReplyIntent(text), "no_vin")
        }
        @Expect(readReplyIntent("введу VIN"), "enter_vin")
        @Expect(readReplyIntent("скину фото"), "send_photo")
        @Expect(readReplyIntent("отмена"), "cancel")
        @Expect(readReplyIntent("монетка"), "")
    }
}
