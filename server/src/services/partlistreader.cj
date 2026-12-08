package carmax_server.services

import std.collection.*
import std.convert.*
import std.unicode.*
import std.env.*
import std.sort.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.util.*

const DEFAULT_READER_BUDGET_MILLIS = 15000
const MAX_CATALOG_NAME_CHARS = 120
const MAX_READER_MESSAGE_CHARS = 2000
const MIN_FRAGMENT_LETTERS = 4
let LIST_FILLER_WORDS = HashSet<String>(["и", "а", "да", "или", "еще", "тоже", "также", "сам", "сама", "само", "сами", "самые", "самый",
    "надо", "есть", "у", "вас", "мне", "на", "для", "в", "с", "со", "по", "от", "под", "до", "шт", "пар", "пара", "пару", "пары",
    "пожалуйста", "подскажите", "сколько", "стоит", "цена"])
let LIST_FILLER_PREFIXES = ["нужн", "штук", "комплект"]
let FRAGMENT_JOINERS = HashSet<String>(["и", "или"])

public func partListReaderEnabled(): Bool {
    lower(getVariable("GEMINI_PART_LIST_READER") ?? "on") != "off"
}

func partListReaderBudget(): Duration {
    match (Int64.tryParse(getVariable("GEMINI_PART_LIST_READER_BUDGET_MS") ?? "")) {
        case Some(millis) where millis > 0 => Duration.millisecond * millis
        case _ => Duration.millisecond * DEFAULT_READER_BUDGET_MILLIS
    }
}

public func buildPartListReaderPrompt(text: String, carDescriptor!: String = ""): String {
    let car = if (carDescriptor == "") { "" } else { "\nАВТОМОБИЛЬ КЛИЕНТА: ${carDescriptor}\n" }
    """
Ты — опытный приёмщик магазина автозапчастей в Казахстане. Клиент написал сообщение: часто без запятых, с ошибками, сокращениями, сленгом и в разговорной форме. Твоя задача — достать из него ПОЛНЫЙ список деталей, которые клиент хочет купить, и назвать каждую так, как она называется в каталоге запчастей для легкового автомобиля.
${car}
СООБЩЕНИЕ КЛИЕНТА:
\"\"\"
${text}
\"\"\"

КАК РАБОТАТЬ:

1. РАЗБЕЙ НА ДЕТАЛИ. Каждая деталь — отдельный элемент, даже если клиент не поставил ни запятой, ни «и». Новая деталь начинается там, где начинается новое существительное-деталь.
   «колодки передние диски масляный фильтр» → 3 детали.
   «передний правый сальник и задние колодки» → 2 детали.
   Две разные детали НИКОГДА не объединяй в одну. Одну деталь НИКОГДА не дроби на две.

2. НИЧЕГО НЕ ТЕРЯЙ. Каждая деталь, которую клиент назвал, должна попасть в список. Если ты не понял, что это за деталь, всё равно включи её: "partName" — твоё лучшее прочтение, "confidence": "low" и вопрос клиенту.

3. СЛЕНГ И РАЗГОВОРНЫЕ НАЗВАНИЯ. Если название разговорное, жаргонное, сокращённое, с ошибкой или ты не уверен, как оно называется в каталоге, — ОБЯЗАТЕЛЬНО найди его через Google («что такое <слово> в автомобиле», «<слово> запчасть»). Учитывай автомобиль клиента. Примеры: «граната» → «ШРУС наружный», «косточка» → «стойка стабилизатора», «шаровая» → «шаровая опора», «подушка двигателя» → «опора двигателя», «коренной сальник» → «сальник коленвала». Для такого элемента поставь "colloquial": true.

4. УТОЧНЕНИЯ ПОЛОЖЕНИЯ сохраняй: передний/задний, левый/правый, внутренний/наружный, верхний/нижний. Если клиент назвал положение один раз для перечисления однородных деталей, оно относится ко всем деталям этого перечисления: «передние колодки и диски» → «колодки тормозные передние», «диски тормозные передние». Не переноси положение на деталь из другого узла.

5. Убирай из названия: приветствия, «нужно», «есть?», «подскажите», частицы («сама», «тоже», «ещё»), марку, модель, год, VIN машины, бренд, количество («2 шт», «пара», «комплект»).

6. "confidence":
   - "high" — ясно, какая деталь нужна, и её можно искать в каталоге.
   - "low" — деталь неоднозначна (например, не ясно, какой именно из нескольких сальников или какая сторона), или ты не уверен в прочтении.
   При "low": "question" — один короткий вопрос по-русски, "options" — 2-4 полных каталожных названия на выбор.
   При "high": "question" пустая, "options" пустой массив.

7. "raw" — ДОСЛОВНЫЙ фрагмент сообщения клиента, из которого получен элемент.

8. Не придумывай деталей, которых клиент не называл. Услуги («замена масла», «диагностика») — не детали. Если деталей нет вообще (приветствие, вопрос про адрес) — "items": [].

9. Максимум ${MAX_QUEUED_PARTS} элементов, в том порядке, в котором клиент их назвал.

Верни СТРОГО один JSON-объект, без markdown и без ```:
{"items":[{"raw":"","partName":"","colloquial":false,"confidence":"high","question":"","options":[]}],"carMentions":[]}
"""
}

func matchKey(value: String): String {
    String.join(letterRuns(lower(value).replace("ё", "е"), digits: true), delimiter: " ")
}

func isFillerWord(word: String): Bool {
    LIST_FILLER_WORDS.contains(word) || (LIST_FILLER_PREFIXES |> any { prefix: String => word.startsWith(prefix) }) ||
        (word.toRuneArray() |> all { rune: Rune => rune.isNumber() })
}

public func uncoveredFragments(text: String, items: Array<ExtractedPart>): Array<String> {
    var rest = " ${matchKey(text)} "
    let raws = items |> map { item: ExtractedPart => matchKey(item.raw) } |> filter { raw: String => raw != "" } |> collectArray
    sort(raws, by: { a: String, b: String => runeCount(b).compare(runeCount(a)) }, stable: true)
    for (raw in raws) {
        rest = rest.replace(" ${raw} ", " | ")
    }
    let chunks = ArrayList<ArrayList<String>>([ArrayList<String>()])
    let words = rest.split(" ", removeEmpty: true)
    var index = 0
    while (index < words.size) {
        let word = words[index]
        if (word == "|" || FRAGMENT_JOINERS.contains(word)) {
            chunks.add(ArrayList<String>())
        } else if (word == "а" && index + 1 < words.size && words[index + 1] == "также") {
            chunks.add(ArrayList<String>())
            index++
        } else if (!isFillerWord(word)) {
            chunks[chunks.size - 1].add(word)
        }
        index++
    }
    chunks |> map { chunk: ArrayList<String> => String.join(chunk.toArray(), delimiter: " ") } |>
        filter { chunk: String => letterRuns(chunk) |> any { run: String => runeCount(run) >= MIN_FRAGMENT_LETTERS } } |> collectArray
}

public func restoreDroppedParts(text: String, items: Array<ExtractedPart>, named!: (String) -> Bool = namesKnownPart):
    Array<ExtractedPart> {
    let out = ArrayList<ExtractedPart>(items)
    let haystack = " ${matchKey(text)} "
    if (!(items |> all { item: ExtractedPart => haystack.contains(" ${matchKey(item.raw)} ") })) {
        return out.toArray()
    }
    for (fragment in uncoveredFragments(text, items)) {
        if (out.size >= MAX_QUEUED_PARTS) {
            break
        }
        let known = try { named(fragment) } catch (_: Exception) { false }
        if (!known || (out |> any { item: ExtractedPart => matchKey(item.partName) == matchKey(fragment) })) {
            continue
        }
        let restored = ExtractedPart(fragment, fragment, "low", "Уточните, пожалуйста: «${fragment}» тоже нужно подобрать?", [])
        restored.restored = true
        out.add(restored)
    }
    out.toArray()
}

public func keepCatalogHeads(items: Array<ExtractedPart>, named!: (String) -> Bool = namesKnownPart): Array<ExtractedPart> {
    let known = { name: String => try { named(name) } catch (_: Exception) { false } }
    items |> map { item: ExtractedPart =>
        if (item.raw == "" || item.raw == item.partName || !known(item.raw) || known(item.partName)) {
            item
        } else {
            ExtractedPart(item.raw, item.raw, item.confidence, item.question, item.options)
        }
    } |> collectArray
}

public func readPartListWithSearch(text: String, carDescriptor!: String = "", client!: ?GenAI = None,
    budget!: Duration = partListReaderBudget(), named!: (String) -> Bool = namesKnownPart): ?PartExtraction {
    let message = clipRunes(text.trimAscii(), MAX_READER_MESSAGE_CHARS)
    if (message == "" || !partListReaderEnabled()) {
        return None
    }
    let gemini = match (client) {
        case Some(given) => given
        case None where geminiConfigured() => genaiClient()
        case None => return None
    }
    let request = GenRequest(buildPartListReaderPrompt(message, carDescriptor: carDescriptor))
    request.model = getVariable("GEMINI_PART_LIST_READER_MODEL") ?? ""
    request.temperature = 0.0
    request.googleSearch = true
    request.deadline = MonoTime.now() + budget
    request.meta.put("stage", JsonString("part_list_reader"))
    let started = MonoTime.now()
    let response = try { gemini.generate(request) } catch (e: Exception) {
        println("[PartListReader] call failed (${e.message})")
        return None
    }
    let parsed = try { extractJson(response.text) } catch (_: AiError) {
        println("[PartListReader] reply was not usable JSON")
        return None
    }
    let (read, mentions) = normalizeExtractionResult(parsed, maxNameChars: MAX_CATALOG_NAME_CHARS) ?? return None
    let items = if (read.isEmpty()) { read } else { restoreDroppedParts(message, keepCatalogHeads(read, named: named), named: named) }
    println("[PartListReader] read items=${items.size} restored=${(items |> filter { i: ExtractedPart => i.restored } |> collectArray).size} " +
        "colloquial=${(items |> filter { i: ExtractedPart => i.colloquial } |> collectArray).size} searches=${response.searchQueries.size} " +
        "ms=${(MonoTime.now() - started).toMilliseconds()}")
    PartExtraction(items, mentions, "gemini_search", if (items.isEmpty()) { "no_parts" } else { "ok" })
}
