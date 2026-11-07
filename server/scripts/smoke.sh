#!/bin/sh
set -u
cd "$(dirname "$0")/.."

BASE=http://localhost:8080
LOG=$(mktemp)
ADMIN_PHONE=+77011000004
ADMIN_KEY=smoke-admin-key-0123456789
failures=0

ADMIN_PHONES=$ADMIN_PHONE ADMIN_KEY=$ADMIN_KEY ./target/release/bin/main --reset > "$LOG" 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null; rm -f "$LOG"' EXIT
for _ in $(seq 1 30); do
    curl -s "$BASE/api/health" > /dev/null && break
    sleep 1
done

expect() {
    name=$1
    pattern=$2
    shift 2
    out=$(curl -s "$@")
    if printf '%s' "$out" | grep -qF -- "$pattern"; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        echo "      expected: $pattern"
        echo "      got:      $out"
        failures=$((failures + 1))
    fi
}

post() {
    curl -s -X POST -H 'Content-Type: application/json' "$@"
}

code_for() {
    grep "verification code for $1:" "$LOG" | tail -n 1 | awk '{print $NF}'
}

login() {
    post -d "{\"phone\":\"$1\"}" "$BASE/api/auth/send-code" > /dev/null
    post -d "{\"phone\":\"$1\",\"code\":\"$(code_for "$1")\",\"name\":\"${2:-}\"}" "$BASE/api/auth/verify-code" |
        sed -n 's/.*"token":"\([0-9a-f]*\)".*/\1/p'
}

expect "health" '"success":true' "$BASE/api/health"
expect "send-code rejects a bad phone" 'Enter a valid phone number.' -X POST -d '{"phone":"12"}' "$BASE/api/auth/send-code"
expect "send-code masks the phone" '"sent_to":"+7******0001"' -X POST -d '{"phone":"8 701 100 00 01"}' "$BASE/api/auth/send-code"
expect "send-code enforces the cooldown" '"retry_after_seconds"' -X POST -d '{"phone":"+77011000001"}' "$BASE/api/auth/send-code"
expect "verify-code counts wrong codes" '"attempts_remaining":4' -X POST -d '{"phone":"+77011000001","code":"000000"}' "$BASE/api/auth/verify-code"
expect "verify-code rejects malformed codes" 'Incorrect verification code.' -X POST -d '{"phone":"+77011000001","code":"12ab"}' "$BASE/api/auth/verify-code"

CODE=$(code_for +77011000001)
TOKEN=$(post -d "{\"phone\":\"+77011000001\",\"code\":\"$CODE\"}" "$BASE/api/auth/verify-code" | sed -n 's/.*"token":"\([0-9a-f]*\)".*/\1/p')
AUTH="Authorization: Bearer $TOKEN"
expect "verify-code consumes the code" 'Request a new verification code' -X POST -d "{\"phone\":\"+77011000001\",\"code\":\"$CODE\"}" "$BASE/api/auth/verify-code"
expect "me knows the seeded client" '"name":"Айгүл Смагулова"' -H "$AUTH" "$BASE/api/auth/me"
expect "me without a token" '"authenticated":false' "$BASE/api/auth/me"
expect "account needs a token" 'You need to sign in' "$BASE/api/account/overview"

expect "overview garage" '"vin":"JT2BF22K1W0123456"' -H "$AUTH" "$BASE/api/account/overview"
expect "overview orders" '"order_id":"DEMO-PO-1"' -H "$AUTH" "$BASE/api/account/overview"
expect "overview visits" '"reservation_id":"DEMO-C1-TODAY"' -H "$AUTH" "$BASE/api/account/overview"
expect "overview live session" '"source":"booking"' -H "$AUTH" "$BASE/api/account/overview"
expect "profile" '"phone":"+77011000001"' -H "$AUTH" "$BASE/api/account/profile"
expect "profile rejects a bad email" 'Enter a valid email address.' -X PATCH -H "$AUTH" -d '{"email":"nope"}' "$BASE/api/account/profile"
expect "profile updates the email" '"email":"aigul.s@example.kz"' -X PATCH -H "$AUTH" -d '{"email":"Aigul.S@example.kz"}' "$BASE/api/account/profile"

expect "vehicles rejects a bad VIN" 'Enter a valid 17-character VIN' -X POST -H "$AUTH" -d '{"vin":"123"}' "$BASE/api/account/vehicles"
expect "vehicles adds a car" '"created":true' -X POST -H "$AUTH" -d '{"vin":"KNAPB81ABJ7650000","make":"Kia","model":"Rio","year":2020}' "$BASE/api/account/vehicles"
expect "vehicles keeps one car per VIN" '"created":false' -X POST -H "$AUTH" -d '{"vin":"KNAPB81ABJ7650000","make":"Kia","model":"Rio","year":2020}' "$BASE/api/account/vehicles"
expect "binding unbinds" '"unbound_at":"' -X POST -H "$AUTH" -d '{"bound":false}' "$BASE/api/account/vehicles/1/binding"
expect "binding rebinds" '"unbound_at":null' -X POST -H "$AUTH" -d '{"bound":true}' "$BASE/api/account/vehicles/1/binding"
expect "binding hides other clients' cars" 'Vehicle was not found' -X POST -H "$AUTH" -d '{"bound":false}' "$BASE/api/account/vehicles/2/binding"
expect "vehicle history" '"reservation_id":"DEMO-C1-PAST"' -H "$AUTH" "$BASE/api/account/vehicles/1/history"
expect "part lifespan" '"min_km":30000' -X POST -H "$AUTH" -d '{"part_ids":[1,6]}' "$BASE/api/account/vehicles/1/part-lifespan"
expect "part lifespan rejects foreign parts" 'Unknown parts for this vehicle' -X POST -H "$AUTH" -d '{"part_ids":[5]}' "$BASE/api/account/vehicles/1/part-lifespan"

expect "notifications" '"unread_count":2' -H "$AUTH" "$BASE/api/account/notifications"
expect "notifications mark read" '"unread_count":1' -X POST -H "$AUTH" -d '{"ids":[1]}' "$BASE/api/account/notifications"
expect "notifications reject bad ids" 'Invalid notification ids' -X POST -H "$AUTH" -d '{"ids":["x"]}' "$BASE/api/account/notifications"
expect "discount card" '"key":"start"' -H "$AUTH" "$BASE/api/account/discount-card"
expect "discount card next tier" '"name":"Серебро"' -H "$AUTH" "$BASE/api/account/discount-card"
expect "part order item" '"order_id":"DEMO-PO-1"' -H "$AUTH" "$BASE/api/account/part-orders/1/items/1"
expect "part order item of another client" 'Part was not found' -H "$AUTH" "$BASE/api/account/part-orders/2/items/3"
expect "vin lookup" '"make":"Lexus"' -X POST -H "$AUTH" -d '{"vin":"JTJBM7FX5K5099887"}' "$BASE/api/account/vin-lookup"
expect "vin lookup rejects a bad VIN" 'invalid_vin' -X POST -H "$AUTH" -d '{"vin":"nope"}' "$BASE/api/account/vin-lookup"
expect "conversations" 'Нужны тормозные колодки' -H "$AUTH" "$BASE/api/account/conversations"
expect "events" '"type":"part_analog_selected"' -H "$AUTH" "$BASE/api/account/events?since=0"
expect "events carry customer labels" '"label":"Асхат Тлеуов подключился к ремонту"' -H "$AUTH" "$BASE/api/account/events?since=0"
expect "events since" '"events":[]' -H "$AUTH" "$BASE/api/account/events?since=9"
expect "events reject bad since" 'since must be' -H "$AUTH" "$BASE/api/account/events?since=abc"
if curl -s -H "$AUTH" "$BASE/api/account/events" | grep -q admin_note; then
    echo "FAIL  events leak admin notes"
    failures=$((failures + 1))
else
    echo "ok    events hide admin notes"
fi

expect "overview order total" '"total":62500' -H "$AUTH" "$BASE/api/account/overview"
expect "overview visit cost" '"cost":42800' -H "$AUTH" "$BASE/api/account/overview"
expect "overview archive" '"archive":[]' -H "$AUTH" "$BASE/api/account/overview"
expect "part lifespan state" '"state":"' -X POST -H "$AUTH" -d '{"part_ids":[6]}' "$BASE/api/account/vehicles/1/part-lifespan"
expect "discount card next step" '"next_step":"До уровня «Серебро»' -H "$AUTH" "$BASE/api/account/discount-card"
expect "catalog" '"name":"Тормоза"' "$BASE/api/catalog"
expect "order needs a token" 'You need to sign in' -X POST -d '{"items":[{"part_id":1,"quantity":1}]}' "$BASE/api/account/part-orders"
expect "order rejects bad lines" 'Invalid order items' -X POST -H "$AUTH" -d '{"items":[{"part_id":1,"quantity":0}]}' "$BASE/api/account/part-orders"
expect "order rejects duplicate lines" 'Invalid order items' -X POST -H "$AUTH" -d '{"items":[{"part_id":1,"quantity":1},{"part_id":1,"quantity":2}]}' "$BASE/api/account/part-orders"
expect "order rejects unknown parts" 'Unknown catalog parts' -X POST -H "$AUTH" -d '{"items":[{"part_id":9999,"quantity":1}]}' "$BASE/api/account/part-orders"
expect "order prices from the catalog" '"total":12600' -X POST -H "$AUTH" -d '{"items":[{"part_id":1,"quantity":3}]}' "$BASE/api/account/part-orders"
expect "placed order is active" '"order_id":"CM-' -H "$AUTH" "$BASE/api/account/overview"

post -d '{"phone":"+77020000009"}' "$BASE/api/auth/send-code" > /dev/null
expect "sign-up needs a name" '"code_still_valid":true' -X POST -d "{\"phone\":\"+77020000009\",\"code\":\"$(code_for +77020000009)\"}" "$BASE/api/auth/verify-code"
expect "sign-up creates the account" '"created":true' -X POST -d "{\"phone\":\"+77020000009\",\"code\":\"$(code_for +77020000009)\",\"name\":\"  Новый   Клиент \"}" "$BASE/api/auth/verify-code"

expect "admin key is admin-only" 'Forbidden' -X POST -H "$AUTH" -d '{"key":"x"}' "$BASE/api/auth/admin-key"
ADMIN="Authorization: Bearer $(login $ADMIN_PHONE)"
expect "admin key rejects a wrong key" 'Invalid admin key' -X POST -H "$ADMIN" -d '{"key":"wrong"}' "$BASE/api/auth/admin-key"
expect "admin key elevates" '"success":true' -X POST -H "$ADMIN" -d "{\"key\":\"$ADMIN_KEY\"}" "$BASE/api/auth/admin-key"
expect "me shows the elevation" '"admin_elevated":true' -H "$ADMIN" "$BASE/api/auth/me"

expect "logout" '"success":true' -X POST -H "$AUTH" "$BASE/api/auth/logout"
expect "logout ends the session" '"authenticated":false' -H "$AUTH" "$BASE/api/auth/me"

echo
if [ "$failures" -eq 0 ]; then
    echo "all smoke checks passed"
else
    echo "$failures smoke checks failed"
    exit 1
fi
