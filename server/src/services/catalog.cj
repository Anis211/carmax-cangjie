package carmax_server.services

import carmax_server.http.*
import carmax_server.storage.*

public func catalogTree(db: Db): Response {
    ok(db.json("select jsonb_build_object('categories', coalesce(jsonb_agg(c.tree order by c.name), '[]'))::text " +
        "from (select u.category as name, jsonb_build_object('name', u.category, 'units', " +
        "jsonb_agg(u.tree order by u.unit)) as tree from (select category, unit, jsonb_build_object('name', unit, " +
        "'parts', jsonb_agg(to_jsonb(p) order by p.name)) as tree from catalog_parts p group by category, unit) u " +
        "group by u.category) c", []).asObject())
}
