#!/bin/sh
set -u
cd "$(dirname "$0")/.."
OUT=../app/entry/src/main/resources/rawfile/mock
. scripts/fake-vendors.sh
trap 'rm -rf "$FAKE_PYTHON_DIR"' EXIT
PYTHON_EXE="$FAKE_PYTHON_DIR/python" ./target/release/bin/main --reset > /tmp/cmx.log 2>&1 &
SERVER=$!
for i in $(seq 1 30); do curl -s localhost:8080/api/health >/dev/null && break; sleep 1; done
curl -s -X POST -d '{"phone":"+77011000001"}' localhost:8080/api/auth/send-code >/dev/null
CODE=$(grep "code for +77011000001" /tmp/cmx.log | awk '{print $NF}')
T=$(curl -s -X POST -d "{\"phone\":\"+77011000001\",\"code\":\"$CODE\"}" localhost:8080/api/auth/verify-code | sed -n 's/.*"token":"\([0-9a-f]*\)".*/\1/p')
A="Authorization: Bearer $T"
get() { curl -s -H "$A" "localhost:8080/api/$1" > "$OUT/$2.json"; }
post() { curl -s -X POST -H "$A" -d "$2" "localhost:8080/api/$1" > "$OUT/$3.json"; }
get account/overview account_overview
get account/profile account_profile
get account/notifications account_notifications
get account/discount-card account_discount-card
get account/vehicles/1/history account_vehicles_1_history
get "account/events?since=0" account_events
get account/part-orders/1/items/1 account_part-orders_1_items_1
get account/part-orders/1/items/2 account_part-orders_1_items_2
post account/vehicles/1/part-lifespan '{"part_ids":[1,2,6]}' account_vehicles_1_part-lifespan
post account/vin-lookup '{"vin":"JTJBM7FX5K5099887"}' account_vin-lookup
post catalog/vehicle "{\"vin\":\"$VIN\"}" catalog_vehicle
post catalog/units "{\"vin\":\"$VIN\",\"group_id\":\"11\"}" catalog_units
post catalog/parts "{\"vin\":\"$VIN\",\"unit_id\":\"500\"}" catalog_parts
post catalog/offers '{"article":"04465-33471","name":"Колодки тормозные"}' catalog_offers
kill $SERVER
