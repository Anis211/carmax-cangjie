package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const TEST_PHOTO = "data:image/jpeg;base64,/9j/AAAA"

class ScriptedVision <: GenAI {
    let replies: ArrayList<GenResponse>
    let requests = ArrayList<GenRequest>()

    ScriptedVision(texts: Array<String>) {
        replies = ArrayList<GenResponse>(texts |> map { text: String =>
            let reply = GenResponse()
            reply.text = text
            reply
        } |> collectArray)
    }

    public func generate(request: GenRequest): GenResponse {
        requests.add(request)
        if (replies.isEmpty()) { GenResponse() } else { replies.remove(at: 0) }
    }
}

func storedMessage(role: String, text: String, createdAt: String): JsonObject {
    jsonObjectOf([("role", JsonString(role)), ("text", JsonString(text)), ("created_at", JsonString(createdAt))])
}

func chatReply(content: String): WebReply {
    WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": ${content}}, \"finish_reason\": \"stop\"}]}")
}

@Test
class PhotoPartTest {
    @TestCase
    func keepsOneNamePerPartAndTheMoreSpecificOne(): Unit {
        let kept = dropContainedParts([("Опора двигателя правая", "high"), ("Опора двигателя", "medium"),
            ("Свеча зажигания", "high"), ("Свеча накаливания", "high")])
        @Expect(kept.toArray() |> map { part: (String, String) => part[0] } |> collectArray,
            ["Опора двигателя правая", "Свеча зажигания", "Свеча накаливания"])
        let sides = dropContainedParts([("Стойка стабилизатора передняя левая", ""), ("Стойка стабилизатора передняя правая", "")])
        @Expect(sides.size, 2)
    }

    @TestCase
    func readsAPhotographedListAndDescribesEachPhoto(): Unit {
        let vision = ScriptedVision(["{\"partName\": \"Фильтр масляный\", \"confidence\": \"high\", \"parts\": [" +
            "{\"partName\": \"«Фильтр масляный»\", \"confidence\": \"high\"}, {\"partName\": \"Опора двигателя\", \"confidence\": \"low\"}, " +
            "{\"partName\": \"Опора двигателя правая\", \"confidence\": \"medium\"}, {\"partName\": \"Unknown\", \"confidence\": \"low\"}], " +
            "\"photos\": [{\"photo\": 1, \"kind\": \"part_list\", \"listLine\": 0, \"description\": \"Записка [от руки] \\\"список\\\"\"}, " +
            "{\"photo\": 2, \"kind\": \"part\", \"listLine\": 2, \"description\": \"Опора на верстаке\"}]}"])
        let found = identifyPartFromImages([TEST_PHOTO, "https://example.com/a.jpg", TEST_PHOTO], vision, None,
            customerHint: "вот   список")
        @Expect(found.source, "gemini")
        @Expect(found.partName, "Фильтр масляный")
        @Expect(found.confidence, "high")
        @Expect(found.parts.toArray() |> map { part: (String, String) => part[0] } |> collectArray,
            ["Фильтр масляный", "Опора двигателя правая"])
        @Expect(describePhotos(found.photos.toArray()), "Фото 1: Записка от руки список; Фото 2: Опора на верстаке (строка 2 списка)")
        let request = vision.requests[0]
        @Expect(request.parts.size, 5)
        @Expect(match (request.parts[0]) { case Text(text) => text.contains("«вот список»"); case _ => false }, true)
        @Expect(request.responseSchema.isSome(), true)
    }

    @TestCase
    func fallsBackToTheChatProviderWhenGeminiCannotName(): Unit {
        let vision = ScriptedVision(["{\"partName\": \"Unknown\", \"confidence\": \"low\", \"photos\": [{\"photo\": 1, " +
            "\"kind\": \"other\", \"listLine\": 0, \"description\": \"Приборная панель\"}]}"])
        let sent = ArrayList<String>()
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            sent.add(body)
            chatReply("\"Датчик кислородный\"")
        }
        let chat = ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test"), None, transport)
        let found = identifyPartFromImages([TEST_PHOTO], vision, chat)
        @Expect(found.source, "chat_provider")
        @Expect(found.partName, "Датчик кислородный")
        @Expect(describePhotos(found.photos.toArray()), "Фото 1: Приборная панель")
        @Expect(sent[0].contains("image_url"), true)
        let refusing = ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test"), None,
            { _: String, _: String, _: Array<(String, String)>, _: Duration => chatReply("\"Укажите исходное название детали.\"") })
        @Expect(identifyPartFromImages([TEST_PHOTO], None, refusing).identified, false)
    }

    @TestCase
    func remembersThePhotoForSixHours(): Unit {
        let now = DateTime.parse("2026-12-05T12:00:00Z")
        let memory = buildPhotoMemoryTag([PhotoNote(1, "part", "Опора двигателя")])
        @Expect(withPhotoMemory("[Фото]", memory), "[Фото]\n[SYSTEM_META: photo_desc=\"Фото 1: Опора двигателя\"]")
        @Expect(withPhotoMemory("абвгд", "[тег]", maxChars: 8), "аб\n[тег]")
        let tag = buildPhotoPartTag("Опора двигателя", "low")
        @Expect(buildPhotoPartTag("привет", "high"), "")
        let stored = ArrayList<JsonObject>([storedMessage("user", "[Фото]\n${memory}", "2026-12-05T10:00:00Z"),
            storedMessage("assistant", "Это опора?\n${tag}", "2026-12-05T10:00:01Z"),
            storedMessage("user", "[SYSTEM_META: photo_part=\"Фильтр масляный\"]", "2026-12-05T10:01:00Z")])
        @Expect(readPhotoPart(stored, now: now).map { part: (String, String) => "${part[0]}|${part[1]}" }, Some("Опора двигателя|low"))
        @Expect(readPhotoMemory(stored, now: now), Some("Фото 1: Опора двигателя"))
        @Expect(readPhotoPart(stored, now: DateTime.parse("2026-12-05T17:00:00Z")).isNone(), true)
        stored.add(storedMessage("user", "[Фото]\n${memory}", "2026-12-05T11:00:00Z"))
        @Expect(readPhotoPart(stored, now: now).isNone(), true)
        @Expect(referencesPhoto("А та, что на фото, подойдёт?"), true)
        @Expect(referencesPhoto("Фото которое я скинул"), true)
        @Expect(referencesPhoto("фильтр масляный"), false)
    }

    @TestCase
    func searchesThePartAPhotoShowsAndRecallsItLater(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let routed = ArrayList<String>()
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            if (body.contains("\"tools\"")) {
                routed.add(body)
                chatReply("\"\", \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", \"function\": {\"name\": " +
                    "\"scrape_website\", \"arguments\": \"{\\\"partName1\\\": \\\"nothing\\\", \\\"vin\\\": \\\"nothing\\\"}\"}}]")
            } else {
                chatReply("\"Фильтр масляный\"")
            }
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let jobs = ArrayList<PartSearchJob>()
        let photoJson = "{\"partName\": \"Фильтр масляный\", \"confidence\": \"high\", \"photos\": [{\"photo\": 1, " +
            "\"kind\": \"part\", \"listLine\": 0, \"description\": \"Масляный фильтр в коробке\"}]}"
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) },
            vision: { => ScriptedVision([photoJson]) },
            partOffers: { job: PartSearchJob =>
                jobs.add(job)
                let result = OfferCheckResult()
                result.compatibility.status = "verified"
                result.original = OriginalPart(job.partName, "TOYOTA", "", "OEM1")
                result.offers.add(pricedOffer("Фильтр TRW", "TRW", "T1", 3000))
                result
            })
        let chat = "1000000001"
        maxibot.answer(MaxibotTurn(chat, [], [TEST_PHOTO], userId: 1))
        @Expect(routed[0].contains("[PHOTO] The customer just uploaded a photo of this part: \\\"Фильтр масляный\\\""), true)
        @Expect(routed[0].contains("[PHOTO_MEMORY] What the photos the customer just sent show: Фото 1: Масляный фильтр в коробке"),
            true)
        let rows = db.query("select m.text from chat_messages m join chats c on c.id = m.chat_id where c.external_id = $1 " +
            "order by m.id", [chat])
        @Expect((rows[0] ?? "").contains("[SYSTEM_META: photo_desc=\"Фото 1: Масляный фильтр в коробке\"]"), true)
        @Expect((rows[1] ?? "").contains("[SYSTEM_META: photo_part=\"Фильтр масляный\" photo_confidence=\"high\"]"), true)
        maxibot.answer(MaxibotTurn(chat, ["нет"], [], userId: 1))
        @Expect(jobs.size, 1)
        @Expect(jobs[0].partName, "Фильтр масляный")
        maxibot.answer(MaxibotTurn(chat, ["что было на фото?"], [], userId: 1))
        let recalled = routed[routed.size - 1]
        @Expect(recalled.contains("sent earlier in this chat show: Фото 1: Масляный фильтр в коробке"), true)
        @Expect(recalled.contains("[PHOTO] The customer sent earlier in this chat a photo of this part"), true)
        db.close()
    }

    @TestCase
    func transcribesARecordingAndReportsWhyItCouldNot(): Unit {
        let ogg = "OggS".toArray().concat(Array<Byte>(60, repeat: 1))
        @Expect(detectAudioFormat(ogg), Some("ogg"))
        @Expect(detectAudioFormat([0x1Au8, 0x45, 0xDF, 0xA3, 0]), Some("webm"))
        @Expect(audioFormatOf(Array<Byte>(40, repeat: 7), "audio/mp4; codecs=mp4a"), Some("mp4"))
        let vision = ScriptedVision(["  Нужен фильтр на 123ABC01  "])
        let heard = transcribeUpload(ogg, "", "10.0.0.1", genai: { => vision })
        @Expect(heard.status, 200)
        @Expect(jsonText(JsonValue.fromStr(heard.body).asObject(), "transcription"), "Нужен фильтр на 123ABC01")
        @Expect(match (vision.requests[0].parts[1]) { case Inline(mime, _) => mime; case _ => "" }, "audio/ogg")
        @Expect(transcribeUpload(ogg, "", "10.0.0.1", genai: { => ScriptedVision([" "]) }).status, 422)
        @Expect(transcribeUpload("OggS".toArray(), "", "10.0.0.1", genai: { => vision }).status, 400)
        @Expect(transcribeUpload(Array<Byte>(40, repeat: 7), "text/plain", "10.0.0.1", genai: { => vision }).status, 400)
        @Expect(transcribeUpload(ogg, "", "10.0.0.1", genai: { => None }).status, 503)
        let blocked = GenResponse()
        blocked.blockReason = "SAFETY"
        let refusing = ScriptedVision([])
        refusing.replies.add(blocked)
        @Expect(transcribeUpload(ogg, "", "10.0.0.1", genai: { => refusing }).status, 500)
    }
}
