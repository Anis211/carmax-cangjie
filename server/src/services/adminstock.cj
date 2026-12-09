package carmax_server.services

import std.collection.*
import std.convert.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public const STOCK_PAGE_SIZE = 50
const MAX_STOCK_PAGE = 200
const MAX_STOCK_QUERY = 120
const MAX_STOCK_TOKENS = 8
const MIN_COMPACT_ARTICLE = 3
let STOCK_FILTERS = ["all", "in", "out"]
let STOCK_SORTS = HashMap<String, String>([("name", "lower(coalesce(i.name, i.article, ''))"), ("article", "i.article_compact"),
    ("brand", "lower(i.brand)"), ("quantity", "i.quantity")])

let STOCK_ITEM_JSON = "jsonb_build_object('id', i.id, 'article', i.article, 'name', i.name, 'brand', i.brand, 'unit', i.unit, " +
    "'section', i.section, 'quantity', i.quantity, 'quantitySource', i.quantity_source, 'conditionMatched', i.condition_matched, " +
    "'conditionKind', i.condition_kind, 'status', i.status, 'reviewReasons', i.review_reasons, 'price', i.price, " +
    "'source', jsonb_build_object('file', i.source_file, 'sheet', i.sheet_name, 'row', i.row_number))"

public func compactArticle(value: String): String {
    String(value.toUpper().replace("Ё", "Е").toRuneArray() |> filter { c: Rune =>
        (c >= r'0' && c <= r'9') || (c >= r'A' && c <= r'Z') || (c >= r'А' && c <= r'Я') } |> collectArray)
}

func escapeLike(text: String): String {
    text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
}

public class StockFilters {
    public var q = ""
    public var brand = ""
    public var stock = "all"
    public var review = false
    public var sort = "name"
    public var dir = "asc"

    public func toJson(): JsonObject {
        jsonOf([("q", JsonString(q)), ("brand", JsonString(brand)), ("stock", JsonString(stock)), ("review", JsonBool(review)),
            ("sort", JsonString(sort)), ("dir", JsonString(dir))])
    }
}

public func parseStockFilters(request: Request): StockFilters {
    let filters = StockFilters()
    filters.q = clippedQuery(request, "q", MAX_STOCK_QUERY)
    filters.brand = clippedQuery(request, "brand", MAX_STOCK_QUERY)
    filters.stock = choice(request.query("stock"), STOCK_FILTERS)
    filters.review = request.query("review") == Some("1")
    let sort = request.query("sort") ?? ""
    filters.sort = if (STOCK_SORTS.contains(sort)) { sort } else { "name" }
    filters.dir = if (request.query("dir") == Some("desc")) { "desc" } else { "asc" }
    filters
}

func stockWhere(filters: StockFilters, params: SqlParams): String {
    let clauses = ArrayList<String>()
    match (filters.stock) {
        case "in" => clauses.add("i.quantity > 0")
        case "out" => clauses.add("i.quantity = 0")
        case _ => ()
    }
    if (filters.review) {
        clauses.add("i.status = 'needs_review'")
    }
    if (filters.brand != "") {
        clauses.add("lower(i.brand) = lower(${params.bind(filters.brand)})")
    }
    let tokens = filters.q.toLower().replace("ё", "е").split(" ", removeEmpty: true)
    for (token in tokens[0..min(tokens.size, MAX_STOCK_TOKENS)]) {
        let like = params.bind("%${escapeLike(token)}%")
        let compact = compactArticle(token)
        clauses.add(if (compact.size >= MIN_COMPACT_ARTICLE) {
            "(i.search_text like ${like} or i.article_compact like ${params.bind("%${escapeLike(compact)}%")})"
        } else {
            "i.search_text like ${like}"
        })
    }
    whereOf(clauses)
}

public func listWarehouseStock(db: Db, filters: StockFilters, offset: Int64, limit: Int64): JsonObject {
    let params = SqlParams([])
    let condition = stockWhere(filters, params)
    let order = "${STOCK_SORTS.get(filters.sort).getOrThrow()} ${filters.dir} nulls last, i.sheet_index, i.row_number"
    let limitParam = params.bind(limit.toString())
    let offsetParam = params.bind(offset.toString())
    let page = db.json("select jsonb_build_object('items', (select coalesce(jsonb_agg(p.json order by p.n), '[]') from (" +
        "select ${STOCK_ITEM_JSON} as json, row_number() over (order by ${order}) as n from warehouse_stock_items i ${condition} " +
        "order by ${order} limit ${limitParam}::int offset ${offsetParam}::int) p), " +
        "'total', (select count(*) from warehouse_stock_items i ${condition}), " +
        "'summary', (select jsonb_build_object('total', count(*), 'inStock', count(*) filter (where quantity > 0), " +
        "'outOfStock', count(*) filter (where quantity = 0), 'needsReview', count(*) filter (where status = 'needs_review'), " +
        "'units', coalesce(sum(quantity) filter (where quantity > 0), 0), 'lastImport', (select jsonb_build_object(" +
        "'fileName', b.file_name, 'at', b.created_at) from warehouse_stock_import_batches b order by b.id desc limit 1)) " +
        "from warehouse_stock_items), 'facets', jsonb_build_object('brands', coalesce((select jsonb_agg(jsonb_build_object(" +
        "'value', f.brand, 'count', f.n) order by lower(f.brand)) from (select min(brand) as brand, count(*) as n " +
        "from warehouse_stock_items where brand is not null group by lower(brand)) f), '[]')))::text",
        params.array()).asObject()
    page.put("offset", JsonInt(offset))
    page.put("limit", JsonInt(limit))
    page.put("filters", filters.toJson())
    page
}

public func warehouseStockItem(db: Db, id: Int64): ?JsonObject {
    match (db.json("select (${STOCK_ITEM_JSON} || jsonb_build_object('articleRaw', i.article_raw, 'nameRaw', i.name_raw, " +
        "'brandSource', i.brand_source, 'formulaCheck', i.formula_check, 'qtyD', i.qty_d, 'qtyG', i.qty_g, 'qtyC', i.qty_c, " +
        "'surplus', i.surplus, 'shortage', i.shortage, 'lineValue', i.line_value, 'verification', i.verification, " +
        "'importedAt', i.imported_at, 'updatedAt', i.updated_at, 'batches', jsonb_build_object('first', case when fb.id " +
        "is not null then jsonb_build_object('uid', fb.batch_uid, 'file', fb.file_name, 'at', fb.created_at) end, " +
        "'last', case when lb.id is not null then jsonb_build_object('uid', lb.batch_uid, 'file', lb.file_name, " +
        "'at', lb.created_at) end)))::text from warehouse_stock_items i left join warehouse_stock_import_batches fb " +
        "on fb.id = i.first_batch_id left join warehouse_stock_import_batches lb on lb.id = i.last_batch_id " +
        "where i.id = $1::int", [id.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

public class AdminStock {
    public AdminStock(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/warehouse-stock", list)
        router.get("/api/admin/workspace/warehouse-stock/:id", item)
    }

    func list(request: Request): Response {
        auth.requireAdmin(request)
        let limit = match (Int64.tryParse(request.query("limit") ?? "")) {
            case Some(value) where value > 0 => min(value, MAX_STOCK_PAGE)
            case _ => STOCK_PAGE_SIZE
        }
        ok(listWarehouseStock(db, parseStockFilters(request), pageOffset(request), limit))
    }

    func item(request: Request): Response {
        auth.requireAdmin(request)
        let id = positiveId(request.param("id")) ?? throw workspaceError(404, "not_found", "Запись не найдена")
        ok(jsonOf([("item", warehouseStockItem(db, id) ?? throw workspaceError(404, "not_found", "Запись не найдена"))]))
    }
}
