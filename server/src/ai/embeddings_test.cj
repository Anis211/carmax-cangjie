package carmax_server.ai

import std.collection.*
import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

func vectorsReply(items: Array<String>, tokens: Int64): String {
    "{\"data\": [${String.join(items, delimiter: ", ")}], \"usage\": {\"total_tokens\": ${tokens}}}"
}

func testEmbedder(fake: ScriptedTransport, provider!: String = "openai", dimensions!: ?Int64 = None): Embedder {
    Embedder(provider, "https://emb.example/v1", "text-embedding-3-small", "sk-test", dimensions, fake.send(),
        backoffBase: Duration.millisecond)
}

@Test
class EmbeddingsTest {
    @TestCase
    func embedsInBatchesAndRemembersVectors(): Unit {
        resetEmbeddingQuota()
        setVariable("EMBEDDING_BATCH_LIMIT", "2")
        let fake = ScriptedTransport([(200, vectorsReply(["{\"embedding\": [1.0, 0.0]}", "{\"index\": 1, \"embedding\": [0, 1]}"], 7)),
            (200, vectorsReply(["{\"embedding\": [0.5, 0.5]}"], 3))])
        let embedder = testEmbedder(fake, provider: "gemini", dimensions: Some(1536))
        let (vectors, tokens) = embedder.embed(["свечи", "фильтр", "колодки"])
        removeVariable("EMBEDDING_BATCH_LIMIT")
        @Expect(fake.urls.size, 2)
        @Expect(fake.urls[0], "https://emb.example/v1/embeddings")
        @Expect(jsonText(fake.bodies[0], "encoding_format"), "float")
        @Expect(fake.bodies[0].get("dimensions").isSome(), true)
        @Expect(vectors[1], Some([0.0, 1.0]))
        @Expect(vectors[2], Some([0.5, 0.5]))
        @Expect(tokens, 10)
        let (again, cachedTokens) = embedder.embed(["фильтр"])
        @Expect(again[0], Some([0.0, 1.0]))
        @Expect((fake.urls.size, cachedTokens) == (2, 0), true)
    }

    @TestCase
    func pausesAfterTheCreditRunsOut(): Unit {
        resetEmbeddingQuota()
        let fake = ScriptedTransport([(429, "{\"error\": {\"code\": \"insufficient_quota\", \"message\": \"no credit\"}}")])
        let embedder = testEmbedder(fake)
        let first = try { embedder.embed(["a"]); "" } catch (e: AiError) { e.code }
        @Expect(first, "insufficient_quota")
        let second = try { embedder.embed(["b"]); "" } catch (e: AiError) { e.code }
        @Expect(second, "credit_balance_exhausted")
        @Expect(fake.urls.size, 1)
        resetEmbeddingQuota()
    }

    @TestCase
    func picksTheProviderFromTheEnvironment(): Unit {
        for (name in ["EMBEDDING_PROVIDER", "EMBEDDING_MODEL", "OPENAI_API_KEY", "GEMINI_API_KEY"]) {
            removeVariable(name)
        }
        @Expect(embedder().isNone(), true)
        setVariable("OPENAI_API_KEY", "sk-1")
        @Expect(embedder().map { e: Embedder => "${e.provider}/${e.model}" }, Some("openai/text-embedding-3-small"))
        setVariable("EMBEDDING_PROVIDER", "gemini")
        @Expect(embedder().isNone(), true)
        setVariable("GEMINI_API_KEY", "g-1")
        @Expect(embedder().map { e: Embedder => "${e.provider}/${e.model}" }, Some("gemini/gemini-embedding-001"))
        for (name in ["EMBEDDING_PROVIDER", "OPENAI_API_KEY", "GEMINI_API_KEY"]) {
            removeVariable(name)
        }
    }

    @TestCase
    func comparesVectorsByAngle(): Unit {
        @Expect(cosineSimilarity([1.0, 0.0], [2.0, 0.0]), Some(1.0))
        @Expect(cosineSimilarity([1.0, 0.0], [0.0, 3.0]), Some(0.0))
        @Expect(cosineSimilarity([1.0], [1.0, 0.0]).isNone(), true)
        @Expect(cosineSimilarity([0.0, 0.0], [1.0, 0.0]).isNone(), true)
    }
}
