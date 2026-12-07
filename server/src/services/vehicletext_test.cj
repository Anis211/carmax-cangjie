package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

func mentionOf(text: String): String {
    match (parseVehicleMention(text)) {
        case Some(found) => "${found.make}|${found.model}|${found.year ?? 0}|${found.engine}|${found.ambiguous}"
        case None => "none"
    }
}

func partsOf(text: String): String {
    String.join(parsePartRequests(text) |> map { part: VehiclePart =>
        "${part.name}/${part.position}/${part.side}/${part.quantity}"
    } |> collectArray, delimiter: "; ")
}

@Test
class VehicleTextTest {
    @TestCase
    func namesTheVehicleInLatinCyrillicAndByModelAlias(): Unit {
        @Expect(mentionOf("на Ford Focus 2005, 2.0"), "Ford|Focus|2005|2.0|")
        @Expect(mentionOf("колодки на форд фокус"), "Ford|Focus|0||")
        @Expect(mentionOf("на камри 2015 2,5"), "Toyota|Camry|2015|2.5|")
        @Expect(mentionOf("на кия рио"), "Kia|Rio|0||")
        @Expect(mentionOf("нужны колодки"), "none")
    }

    @TestCase
    func reportsABrandAloneAsAmbiguous(): Unit {
        @Expect(mentionOf("колодки на ниссан"), "Nissan||0||make_only")
    }

    @TestCase
    func keepsEachPartsPositionSideAndQuantity(): Unit {
        @Expect(partsOf("передние стойки стабилизатора и задние колодки"),
            "стойки стабилизатора/front//0; колодки/rear//0")
        @Expect(partsOf("левая и правая стойка стабилизатора 2 шт"), "стойка стабилизатора//both/2")
        let modifiers = readModifiers("передние")
        @Expect(modifiers.position, "front")
        @Expect(modifiers.positionWord, "передние")
    }

    @TestCase
    func dropsTheVehicleFromThePartName(): Unit {
        let mention = parseVehicleMention("Найди передние колодки на Ford Focus 2005").getOrThrow()
        @Expect(String.join(parsePartRequests("Найди передние колодки на Ford Focus 2005", vehicleSpan: mention.span) |>
            map { part: VehiclePart => partQueryText(part) } |> collectArray, delimiter: ";"), "колодки передние")
    }

    @TestCase
    func recognisesNoVinAnswersAndNothingElseAsConsent(): Unit {
        for (text in ["нет VIN", "VIN нет", "не знаю", "нет под рукой", "подбери по своей базе"]) {
            @Expect(readReplyIntent(text), "no_vin")
        }
        @Expect(readReplyIntent("ок"), "yes")
        @Expect(readReplyIntent("а сколько стоит доставка?"), "")
        @Expect(readReplyIntent(""), "")
        @Expect(readReplyIntent("отмена"), "cancel")
        @Expect(readReplyIntent("не надо"), "no")
    }

    @TestCase
    func readsVinsAndRefusesMalformedOnes(): Unit {
        @Expect(readVin("мой вин wf0bxxgcdb5000008"), "WF0BXXGCDB5000008")
        @Expect(readVin("WF0BXXGCDB500O008"), None<String>)
        @Expect(readMalformedVin("WF0BXXGCDB500O008"), "WF0BXXGCDB500O008")
        @Expect(readMalformedVin("колодки"), None<String>)
        @Expect(readDisplacement("2 литра"), "2.0")
        @Expect(readYear("2005г.в."), 2005)
    }

    @TestCase
    func comparesMakesAndModelsLoosely(): Unit {
        @Expect(sameVehicleModel("Patrol", "PATROL Y61"), true)
        @Expect(sameVehicleMake("Mercedes-Benz", "mercedes benz"), true)
        @Expect(describeVehicle("Ford", "Focus", 2005, "2,0"), "Ford Focus 2005, 2.0")
        @Expect(describeVehicle("", "", None, ""), "автомобиль")
    }
}
