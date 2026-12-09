package carmax_server.parts

import std.collection.*
import std.sync.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.util.*

let PROFILE_VIN = "JTNBE40K003123456"

class SlowDecoder <: GenAI {
    let calls = AtomicInt64(0)

    SlowDecoder(let reply: String) {}

    public func generate(request: GenRequest): GenResponse {
        calls.fetchAdd(1)
        sleep(Duration.millisecond * 200)
        let response = GenResponse()
        response.text = reply
        response.searchQueries.add("vin")
        response
    }
}

func factsOf(pairs: Array<(String, String)>): CarFacts {
    CarFacts(pairs)
}

@Test
class VinProfileTest {
    @TestCase
    func asksTheOemQuestionInTheShopsWords(): Unit {
        @Expect(buildOemQuery("Toyota Camry 2012, двигатель: бензиновый, 2.5 л", PROFILE_VIN, "Колодки тормозные передние"),
            "Найди мне OEM номер Колодки тормозные передние на машину Toyota Camry 2012, двигатель: бензиновый, 2.5 л VIN номер " +
            PROFILE_VIN)
    }

    @TestCase
    func letsTheFirstSourceKeepAField(): Unit {
        let (facts, origin) = mergeCarFacts([("garage", factsOf([("make", "Toyota"), ("model", "Camry"), ("year", "2012")])),
            ("web", factsOf([("make", "TOYOTA"), ("model", "Camry XV50"), ("year", "2013"), ("engineVolume", "2.5"), ("valves", "16")]))])
        @Expect("${facts["make"]}|${facts["model"]}|${facts["year"]}|${facts["engineVolume"]}|${facts["valves"]}",
            "Toyota|Camry|2012|2.5|16")
        @Expect("${origin["make"]}|${origin["engineVolume"]}", "garage|web")
        @Expect(describeCarFacts(factsOf([("make", "Toyota"), ("model", "Camry"), ("generation", "XV50"), ("year", "2012"),
            ("engineType", "бензиновый"), ("engineVolume", "2.5"), ("engineCode", "2AR-FE"), ("valves", "16"), ("transmission", "АКПП"),
            ("drive", "передний"), ("trim", "Prestige")])),
            "Toyota Camry XV50 2012, двигатель: бензиновый, 2.5 л, код 2AR-FE, 16 клапанов, КПП: АКПП, привод: передний, " +
            "комплектация: Prestige")
        @Expect(carContextFromFacts(factsOf([("year", "2012"), ("engineVolume", "2.5")])).isNone(), true)
    }

    @TestCase
    func decodesTheVinOnceWithGoogleSearch(): Unit {
        let prompt = buildVinDecodePrompt(PROFILE_VIN, factsOf([("make", "Toyota"), ("year", "2012")]))
        @Expect(prompt.contains("VIN: ${PROFILE_VIN}"), true)
        @Expect(prompt.contains("- make: Toyota"), true)
        for (word in ["тип двигателя", "объём двигателя", "код двигателя", "количество клапанов", "комплектация"]) {
            @Expect(prompt.contains(word), true)
        }
        let client = SlowDecoder("{\"make\":\"Kia\",\"model\":\"Rio\",\"year\":\"2012\",\"trim\":\"\",\"confidence\":\"high\"}")
        let runs = (0..3) |> map { _: Int64 => spawn { decodeVinWithSearch(PROFILE_VIN, CarFacts(), client) } } |> collectArray
        let results = runs |> map { run: Future<?CarFacts> => run.get() } |> collectArray
        @Expect(client.calls.load(), 1)
        @Expect(results |> all { facts: ?CarFacts => facts.flatMap { f: CarFacts => f.get("make") } == Some("Kia") }, true)
        @Expect(results[0].getOrThrow().contains("trim"), false)
        @Expect(decodeVinWithSearch("123", CarFacts(), client).isNone(), true)
        @Expect(decodeVinWithSearch(PROFILE_VIN, CarFacts(), SlowDecoder("нет данных")).isNone(), true)
    }

    @TestCase
    func buildsTheProfileFromWhatWasSaidFirst(): Unit {
        let known = ArrayList<CarFacts>()
        let saved = jsonObjectOf([("vin", JsonString(PROFILE_VIN)), ("make", JsonString("Toyota")), ("model", JsonString("Camry")),
            ("year", JsonInt(2012)), ("engine", JsonString("2.5"))])
        let reference = jsonObjectOf([("make", JsonString("Toyota")), ("model", JsonString("Camry")), ("engine", JsonString("2,5")),
            ("transmission", JsonString("АКПП")), ("drive", JsonString("передний"))])
        let context = buildVinCarProfile(PROFILE_VIN, [saved], reference, { => None<CarContext> }, { _: String, stated: CarFacts =>
            known.add(stated)
            factsOf([("make", "TOYOTA"), ("model", "Camry"), ("year", "2013"), ("engineType", "бензиновый"), ("engineCode", "2AR-FE"),
                ("valves", "16"), ("trim", "Prestige")])
        }).getOrThrow()
        @Expect("${known[0]["make"]}|${known[0]["year"]}|${known[0]["engineVolume"]}", "Toyota|2012|2.5")
        @Expect("${context.source}|${context.make}|${context.year}", "vin_profile|Toyota|Some(2012)")
        @Expect(context.descriptor, "Toyota Camry 2012, двигатель: бензиновый, 2.5 л, код 2AR-FE, 16 клапанов, КПП: АКПП, " +
            "привод: передний, комплектация: Prestige")
        @Expect(buildVinCarProfile(PROFILE_VIN, [], None, { => None<CarContext> }, { _: String, _: CarFacts => None<CarFacts> }).isNone(),
            true)
    }
}
