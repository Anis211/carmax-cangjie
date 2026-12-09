package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func stockRequest(query: String): Request {
    Request("GET", "/api/admin/workspace/warehouse-stock", "", HashMap<String, String>(), query, "", "")
}

@Test
class AdminStockTest {
    @TestCase
    func searchesWarehouseStockByWordsAndCompactArticles(): Unit {
        let db = freshOrderDb()
        db.query("insert into warehouse_stock_items (import_key, source_file, sheet_name, sheet_index, row_number, article, " +
            "article_compact, name, brand, quantity, quantity_source, row_hash, search_text) values " +
            "('a', 'stock.xlsx', 'Лист1', 0, 2, '04465-33471', '0446533471', 'Колодки', 'Toyota', 4, 'D', 'h1', " +
            "'04465-33471 колодки toyota'), ('b', 'stock.xlsx', 'Лист1', 0, 3, 'OC 90', 'OC90', 'Фильтр масляный', 'Mahle', 0, " +
            "'G', 'h2', 'oc 90 фильтр масляный mahle')", [])
        @Expect(compactArticle("04465-33 471"), "0446533471")
        let all = listWarehouseStock(db, parseStockFilters(stockRequest("")), 0, STOCK_PAGE_SIZE)
        @Expect(jsonScalar(all.get("total")), "2")
        let byArticle = listWarehouseStock(db, parseStockFilters(stockRequest("q=0446533")), 0, STOCK_PAGE_SIZE)
        @Expect(jsonObjects(byArticle.get("items")).size, 1)
        let out = listWarehouseStock(db, parseStockFilters(stockRequest("stock=out&sort=quantity&dir=desc")), 0, STOCK_PAGE_SIZE)
        @Expect(jsonText(jsonObjects(out.get("items"))[0], "brand"), "Mahle")
        let id = integer(jsonObjects(all.get("items"))[0], "id").getOrThrow()
        @Expect(warehouseStockItem(db, id).isSome(), true)
        @Expect(jsonObjects(objectAt(all.get("facets")).get("brands")).size, 2)
    }
}
