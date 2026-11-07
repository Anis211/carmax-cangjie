#!/bin/sh
set -u
cd "$(dirname "$0")/.."
OUT=../app/entry/src/main/resources/rawfile/mock
./target/release/bin/main --reset > /tmp/cmx.log 2>&1 &
SERVER=$!
for i in $(seq 1 30); do curl -s localhost:8080/api/health >/dev/null && break; sleep 1; done
curl -s -X POST -d '{"phone":"+77011000001"}' localhost:8080/api/auth/send-code >/dev/null
CODE=$(grep "code for +77011000001" /tmp/cmx.log | awk '{print $NF}')
T=$(curl -s -X POST -d "{\"phone\":\"+77011000001\",\"code\":\"$CODE\"}" localhost:8080/api/auth/verify-code | sed -n 's/.*"token":"\([0-9a-f]*\)".*/\1/p')
A="Authorization: Bearer $T"
get() { curl -s -H "$A" "localhost:8080/api/$1" > "$OUT/$2.json"; }
get account/overview account_overview
get account/notifications account_notifications
get account/discount-card account_discount-card
get account/vehicles/1/history account_vehicles_1_history
get "account/events?since=0" account_events
get account/part-orders/1/items/1 account_part-orders_1_items_1
get account/part-orders/1/items/2 account_part-orders_1_items_2
get catalog catalog
curl -s -X POST -H "$A" -d '{"part_ids":[1,2,6]}' localhost:8080/api/account/vehicles/1/part-lifespan > "$OUT/account_vehicles_1_part-lifespan.json"
curl -s -X POST -H "$A" -d '{"vin":"JTJBM7FX5K5099887"}' localhost:8080/api/account/vin-lookup > "$OUT/account_vin-lookup.json"
kill $SERVER

