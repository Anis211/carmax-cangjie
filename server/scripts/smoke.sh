#!/bin/sh
set -u
cd "$(dirname "$0")/.."

BASE=http://localhost:8080
LOG=$(mktemp)
ADMIN_PHONE=+77011000004
ADMIN_KEY=smoke-admin-key-0123456789
failures=0
. scripts/fake-vendors.sh

PYTHON_EXE="$FAKE_PYTHON_DIR/python" AUTH_TRUST_PROXY=1 ADMIN_PHONES=$ADMIN_PHONE ADMIN_KEY=$ADMIN_KEY ./target/release/bin/main --reset > "$LOG" 2>&1 &
SERVER=$!
STREAM=$(mktemp)
trap 'kill $SERVER 2>/dev/null; rm -rf "$LOG" "$STREAM" "$FAKE_PYTHON_DIR"' EXIT
for _ in $(seq 1 30); do
    curl -s "$BASE/api/health" > /dev/null && break
    sleep 1
done

fake_ip() {
    echo "10.$(od -An -N1 -tu1 /dev/urandom | tr -d ' ').$(od -An -N1 -tu1 /dev/urandom | tr -d ' ').$(od -An -N1 -tu1 /dev/urandom | tr -d ' ')"
}

check() {
    name=$1
    pattern=$2
    out=$3
    if printf '%s' "$out" | grep -qiF -- "$pattern"; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        echo "      expected: $pattern"
        echo "      got:      $out"
        failures=$((failures + 1))
    fi
}

expect() {
    name=$1
    pattern=$2
    shift 2
    check "$name" "$pattern" "$(curl -s -H "X-Forwarded-For: $(fake_ip)" "$@")"
}

post() {
    curl -s -X POST -H 'Content-Type: application/json' -H "X-Forwarded-For: $(fake_ip)" "$@"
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
expect "send-code rejects an unknown contact" 'Enter a phone number or an email address.' -X POST -d '{"phone":"12"}' "$BASE/api/auth/send-code"
expect "send-code rejects a bad phone" 'Enter a valid phone number.' -X POST -d '{"channel":"phone","identifier":"12"}' "$BASE/api/auth/send-code"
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
expect "live session names the current work" '"next_step":"Завершить: Замена тормозных колодок"' -H "$AUTH" "$BASE/api/account/overview"
expect "live session marks work stages" '"stage":"current"' -H "$AUTH" "$BASE/api/account/overview"
expect "live session counts completed works" '"completed":1' -H "$AUTH" "$BASE/api/account/overview"
expect "live session totals the works" '"pending_lines":' -H "$AUTH" "$BASE/api/account/overview"
expect "live session carries its activity" '"label":"Сеанс ремонта начат"' -H "$AUTH" "$BASE/api/account/overview"
expect "profile" '"phone":"+77011000001"' -H "$AUTH" "$BASE/api/account/profile"
expect "profile rejects a bad email" 'Enter a valid email address.' -X PATCH -H "$AUTH" -d '{"email":"nope"}' "$BASE/api/account/profile"
expect "profile updates the email" '"email":"aigul.s@example.kz"' -X PATCH -H "$AUTH" -d '{"email":"Aigul.S@example.kz"}' "$BASE/api/account/profile"
expect "profile asks to verify a changed email" '"needs_verification":["email"]' -X PATCH -H "$AUTH" -d '{"email":"aigul.home@example.kz"}' "$BASE/api/account/profile"
expect "profile leaves a changed email unverified" '"email_verified":false' -H "$AUTH" "$BASE/api/account/profile"
expect "profile ignores an unchanged email" '"needs_verification":[]' -X PATCH -H "$AUTH" -d '{"email":"aigul.home@example.kz"}' "$BASE/api/account/profile"
expect "profile keeps the phone verified" '"phone_verified":true' -H "$AUTH" "$BASE/api/account/profile"
expect "profile rejects a bad phone" 'Enter a valid phone number.' -X PATCH -H "$AUTH" -d '{"phone":"12"}' "$BASE/api/account/profile"
expect "profile refuses a taken phone" 'An account with this phone number already exists.' -X PATCH -H "$AUTH" -d '{"phone":"+77011000002"}' "$BASE/api/account/profile"
expect "profile refuses a taken email" 'An account with this email already exists.' -X PATCH -H "Authorization: Bearer $(login +77011000005)" -d '{"email":"aigul.home@example.kz"}' "$BASE/api/account/profile"
expect "profile keeps one contact" 'Enter a phone number or an email address.' -X PATCH -H "$AUTH" -d '{"email":"","phone":""}' "$BASE/api/account/profile"
expect "profile saves the city" '"city":"Алматы"' -X PATCH -H "$AUTH" -d '{"city":"  Алматы "}' "$BASE/api/account/profile"

expect "vehicles rejects a bad VIN" 'Enter a valid 17-character VIN' -X POST -H "$AUTH" -d '{"vin":"123"}' "$BASE/api/account/vehicles"
expect "vehicles adds a car" '"created":true' -X POST -H "$AUTH" -d '{"vin":"KNAPB81ABJ7650000","make":"Kia","model":"Rio","year":2020}' "$BASE/api/account/vehicles"
expect "vehicles keeps one car per VIN" '"created":false' -X POST -H "$AUTH" -d '{"vin":"KNAPB81ABJ7650000","make":"Kia","model":"Rio","year":2020}' "$BASE/api/account/vehicles"
expect "binding unbinds" '"unbound_at":"' -X POST -H "$AUTH" -d '{"bound":false}' "$BASE/api/account/vehicles/1/binding"
expect "binding rebinds" '"unbound_at":null' -X POST -H "$AUTH" -d '{"bound":true}' "$BASE/api/account/vehicles/1/binding"
expect "binding hides other clients' cars" 'Vehicle was not found' -X POST -H "$AUTH" -d '{"bound":false}' "$BASE/api/account/vehicles/2/binding"
KIA=$(post -H "$AUTH" -d '{"vin":"KNAPB81ABJ7650000","make":"Kia","model":"Rio","year":2020}' "$BASE/api/account/vehicles" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
expect "focus rejects other clients' cars" 'That vehicle is not in your garage' -X PATCH -H "$AUTH" -d '{"car_id":2}' "$BASE/api/account/vehicle-focus"
expect "focus rejects a bad car id" 'That vehicle is not in your garage' -X PATCH -H "$AUTH" -d '{"car_id":"x"}' "$BASE/api/account/vehicle-focus"
expect "focus pins a car" "\"pinned_car_id\":$KIA" -X PATCH -H "$AUTH" -d "{\"car_id\":$KIA}" "$BASE/api/account/vehicle-focus"
expect "pinned overview reports the pin" "\"pinned_car_id\":$KIA" -H "$AUTH" "$BASE/api/account/overview"
expect "pinned overview narrows orders" '"orders":[]' -H "$AUTH" "$BASE/api/account/overview"
expect "pinned overview keeps the unpinned priority" '"order_id":"DEMO-PO-1"' -H "$AUTH" "$BASE/api/account/overview"
expect "focus on the Camry keeps its orders" '"pinned_car_id":1' -X PATCH -H "$AUTH" -d '{"car_id":1}' "$BASE/api/account/vehicle-focus"
expect "Camry overview keeps its visits" '"reservation_id":"DEMO-C1-TODAY"' -H "$AUTH" "$BASE/api/account/overview"
post -H "$AUTH" -d "{\"car_id\":$KIA}" -X PATCH "$BASE/api/account/vehicle-focus" > /dev/null
post -H "$AUTH" -d '{"bound":false}' "$BASE/api/account/vehicles/$KIA/binding" > /dev/null
expect "archiving the pinned car clears the pin" '"pinned_car_id":null' -H "$AUTH" "$BASE/api/account/overview"
post -H "$AUTH" -d '{"bound":true}' "$BASE/api/account/vehicles/$KIA/binding" > /dev/null
expect "focus unpins" '"pinned_car_id":null' -X PATCH -H "$AUTH" -d '{"car_id":null}' "$BASE/api/account/vehicle-focus"
expect "focus without a car unpins" '"pinned_car_id":null' -X PATCH -H "$AUTH" -d '{}' "$BASE/api/account/vehicle-focus"
expect "unpinned overview has no priority copy" '"priority":null' -H "$AUTH" "$BASE/api/account/overview"
expect "vehicle history" '"reservation_id":"DEMO-C1-PAST"' -H "$AUTH" "$BASE/api/account/vehicles/1/history"
NEXT_OWNER="Authorization: Bearer $(login +77011000009 "Новый Владелец")"
SECOND_HAND=$(post -H "$NEXT_OWNER" -d '{"vin":"JT2BF22K1W0123456","make":"Toyota","model":"Camry","year":2019}' "$BASE/api/account/vehicles")
check "adding a second-hand car imports its history" '"imported_count":2' "$SECOND_HAND"
SECOND_HAND_ID=$(printf '%s' "$SECOND_HAND" | sed -n 's/.*"car":{"id":\([0-9]*\).*/\1/p')
expect "imported history shows the previous owner's completed work" '"title":"Диагностика двигателя"' -H "$NEXT_OWNER" "$BASE/api/account/vehicles/$SECOND_HAND_ID/history"
check "imported history hides what the previous owner paid" 'no-amount' "$(curl -s -H "$NEXT_OWNER" "$BASE/api/account/vehicles/$SECOND_HAND_ID/history" | grep -q '"amount"' || echo no-amount)"
post -H "$NEXT_OWNER" -d '{"bound":false}' "$BASE/api/account/vehicles/$SECOND_HAND_ID/binding" > /dev/null
expect "rebinding imports again without duplicates" '"imported_count":2' -X POST -H "$NEXT_OWNER" -d '{"bound":true}' "$BASE/api/account/vehicles/$SECOND_HAND_ID/binding"
check "imported history has no duplicates" '2' "$(curl -s -H "$NEXT_OWNER" "$BASE/api/account/vehicles/$SECOND_HAND_ID/history" | grep -o '"kind":"work"' | wc -l | tr -d ' ')"
expect "own history is never imported" '"imported":[]' -H "$AUTH" "$BASE/api/account/vehicles/1/history"
expect "part lifespan" '"min_km":30000' -X POST -H "$AUTH" -d '{"part_ids":[1,6]}' "$BASE/api/account/vehicles/1/part-lifespan"
expect "part lifespan rejects foreign parts" 'Unknown parts for this vehicle' -X POST -H "$AUTH" -d '{"part_ids":[5]}' "$BASE/api/account/vehicles/1/part-lifespan"

expect "notifications" '"unread_count":2' -H "$AUTH" "$BASE/api/account/notifications"
expect "notifications mark read" '"unread_count":1' -X POST -H "$AUTH" -d '{"ids":[1]}' "$BASE/api/account/notifications"
expect "notifications reject bad ids" 'Invalid notification ids' -X POST -H "$AUTH" -d '{"ids":["x"]}' "$BASE/api/account/notifications"
expect "discount card" '"key":"start"' -H "$AUTH" "$BASE/api/account/discount-card"
expect "discount card next tier" '"name":"Серебро"' -H "$AUTH" "$BASE/api/account/discount-card"
expect "part order item" '"order_id":"DEMO-PO-1"' -H "$AUTH" "$BASE/api/account/part-orders/1/items/1"
expect "part order item of another client" 'Part was not found' -H "$AUTH" "$BASE/api/account/part-orders/2/items/3"
expect "vin lookup rejects a bad VIN" '"reason":"invalid_syntax"' -X POST -H "$AUTH" -d '{"vin":"nope"}' "$BASE/api/account/vin-lookup"
VIN_STREAM=$(curl -s -N -m 10 -X POST -H "$AUTH" -H 'Accept: text/event-stream' -d '{"vin":"nope"}' "$BASE/api/account/vin-lookup")
check "vin lookup streams its stages" 'event: stage' "$VIN_STREAM"
check "vin lookup streams its result" '"reason":"invalid_syntax"' "$VIN_STREAM"
expect "vin lookup needs a session" 'You need to sign in' -X POST -d '{"vin":"nope"}' "$BASE/api/account/vin-lookup"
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
expect "overview visit cost after the card" '"cost":40600' -H "$AUTH" "$BASE/api/account/overview"
expect "overview visit list cost" '"list_cost":42800' -H "$AUTH" "$BASE/api/account/overview"
expect "overview strikes the repair-discount reference" '"reference_total":64700' -H "$AUTH" "$BASE/api/account/overview"
expect "overview reports the repair-discount saving" '"discount_saved":2200' -H "$AUTH" "$BASE/api/account/overview"
expect "overview applies the card to a visit" '"discount_percent":5' -H "$AUTH" "$BASE/api/account/overview"
for path in account/overview account/vehicles/1/history account/part-orders/1/items/1; do
    if curl -s -H "$AUTH" "$BASE/api/$path" | grep -q vendor_price; then
        echo "FAIL  $path leaks the vendor price"
        failures=$((failures + 1))
    else
        echo "ok    $path hides the vendor price"
    fi
done
expect "overview archive" '"archive":[]' -H "$AUTH" "$BASE/api/account/overview"
expect "part lifespan state" '"state":"' -X POST -H "$AUTH" -d '{"part_ids":[6]}' "$BASE/api/account/vehicles/1/part-lifespan"
expect "discount card next step" '"next_step":"До уровня «Серебро»' -H "$AUTH" "$BASE/api/account/discount-card"
expect "catalog needs a token" 'You need to sign in' -X POST -d "{\"vin\":\"$VIN\"}" "$BASE/api/catalog/vehicle"
expect "catalog rejects a bad VIN" 'invalid_vin' -X POST -H "$AUTH" -d '{"vin":"123"}' "$BASE/api/catalog/vehicle"
VEHICLE=$(curl -s -X POST -H "$AUTH" -d "{\"vin\":\"$VIN\"}" "$BASE/api/catalog/vehicle")
check "catalog finds the car" '"make":"TOYOTA"' "$VEHICLE"
check "catalog lists its groups" '"is_link":true,"parent_id":"10"' "$VEHICLE"
check "catalog reads the model year" '"year":2019' "$VEHICLE"
UNITS=$(curl -s -X POST -H "$AUTH" -d "{\"vin\":\"$VIN\",\"group_id\":\"11\"}" "$BASE/api/catalog/units")
check "catalog lists a group's units" '"id":"500"' "$UNITS"
check "catalog serves unit images at source size" 'https://img.laximo.ru/TOY/source/a.gif' "$UNITS"
PARTS=$(curl -s -X POST -H "$AUTH" -d "{\"vin\":\"$VIN\",\"unit_id\":\"500\"}" "$BASE/api/catalog/parts")
check "catalog lists a unit's parts" '"article":"04465-33471"' "$PARTS"
for body in "$VEHICLE" "$UNITS" "$PARTS"; do
    if printf '%s' "$body" | grep -q 'ssd'; then
        echo "FAIL  catalog leaks a Rossko ssd"
        failures=$((failures + 1))
    else
        echo "ok    catalog hides the Rossko ssd"
    fi
done
expect "catalog refuses an unseen unit" 'unit_not_found' -X POST -H "$AUTH" -d "{\"vin\":\"$VIN\",\"unit_id\":\"999\"}" "$BASE/api/catalog/parts"
expect "offers need a token" 'You need to sign in' -X POST -d '{"article":"04465-33471"}' "$BASE/api/catalog/offers"
expect "offers reject a non-article" 'not a part-number shape' -X POST -H "$AUTH" -d '{"article":"brake pads"}' "$BASE/api/catalog/offers"
OFFERS=$(curl -s -X POST -H "$AUTH" -d '{"article":"04465-33471","name":"Колодки тормозные"}' "$BASE/api/catalog/offers")
check "offers rank the cheapest stocked part first" '"offers":[{"quote_id":"' "$OFFERS"
check "offers charge the retail price with the card" '"brand":"TRW","article":"GDB3425","name":"TRW GDB3425","price":16400,"list_price":16800,"discount_percent":2' "$OFFERS"
check "offers say they are live, not a snapshot" '"from_snapshot":false' "$OFFERS"
check "offers include the original part" '"brand":"TOYOTA"' "$OFFERS"
if printf '%s' "$OFFERS" | grep -q 'vendor_price\|"source"'; then
    echo "FAIL  offers leak the vendor or its price"
    failures=$((failures + 1))
else
    echo "ok    offers hide the vendor and its price"
fi
QUOTE=$(printf '%s' "$OFFERS" | sed -n 's/^{"success":true,"article":"04465-33471","offers":\[{"quote_id":"\([0-9a-f]*\)".*/\1/p')
expect "order needs a token" 'You need to sign in' -X POST -d "{\"items\":[{\"quote_id\":\"$QUOTE\",\"quantity\":1}]}" "$BASE/api/account/part-orders"
expect "order rejects bad lines" 'Invalid order items' -X POST -H "$AUTH" -d "{\"items\":[{\"quote_id\":\"$QUOTE\",\"quantity\":0}]}" "$BASE/api/account/part-orders"
expect "order rejects duplicate lines" 'Invalid order items' -X POST -H "$AUTH" -d "{\"items\":[{\"quote_id\":\"$QUOTE\",\"quantity\":1},{\"quote_id\":\"$QUOTE\",\"quantity\":2}]}" "$BASE/api/account/part-orders"
expect "order rejects catalog ids" 'Invalid order items' -X POST -H "$AUTH" -d '{"items":[{"part_id":1,"quantity":1}]}' "$BASE/api/account/part-orders"
expect "order rejects an unknown quote" 'Offer has expired' -X POST -H "$AUTH" -d '{"items":[{"quote_id":"00000000000000000000000000000000","quantity":1}]}' "$BASE/api/account/part-orders"
OTHER="Authorization: Bearer $(login +77011000003)"
expect "order refuses another client's quote" 'Offer has expired' -X POST -H "$OTHER" -d "{\"items\":[{\"quote_id\":\"$QUOTE\",\"quantity\":1}]}" "$BASE/api/account/part-orders"
expect "order charges the quoted price" '"total":32800' -X POST -H "$AUTH" -d "{\"items\":[{\"quote_id\":\"$QUOTE\",\"quantity\":2}]}" "$BASE/api/account/part-orders"
expect "order records the list price" '"list_price":16800' -H "$AUTH" "$BASE/api/account/overview"
expect "order keeps the vendor article" '"article":"GDB3425"' -H "$AUTH" "$BASE/api/account/overview"
expect "placed order is active" '"order_id":"CM-' -H "$AUTH" "$BASE/api/account/overview"

post -d '{"phone":"+77020000009"}' "$BASE/api/auth/send-code" > /dev/null
expect "sign-up needs a name" '"code_still_valid":true' -X POST -d "{\"phone\":\"+77020000009\",\"code\":\"$(code_for +77020000009)\"}" "$BASE/api/auth/verify-code"
expect "sign-up creates the account" '"created":true' -X POST -d "{\"phone\":\"+77020000009\",\"code\":\"$(code_for +77020000009)\",\"name\":\"  Новый   Клиент \"}" "$BASE/api/auth/verify-code"

expect "send-code takes an email" '"sent_to":"ne********@example.kz"' -X POST -d '{"email":"New.Client@Example.kz"}' "$BASE/api/auth/send-code"
EMAIL_SIGNUP=$(post -d "{\"email\":\"new.client@example.kz\",\"code\":\"$(code_for new.client@example.kz)\",\"name\":\"Почтовый Клиент\"}" "$BASE/api/auth/verify-code")
check "email sign-up creates an account without a phone" '"phone":null' "$EMAIL_SIGNUP"
MAILER="Authorization: Bearer $(printf '%s' "$EMAIL_SIGNUP" | sed -n 's/.*"token":"\([0-9a-f]*\)".*/\1/p')"
expect "an app account has no linked history" '"channels":["website"]' -H "$MAILER" "$BASE/api/account/overview"
expect "channel email rejects a phone" 'Enter a valid email address.' -X POST -d '{"channel":"email","identifier":"+77011000001"}' "$BASE/api/auth/send-code"
check "send-code limits one address" '"success":true' "$(curl -s -X POST -H 'X-Forwarded-For: 10.250.0.1' -d '{"phone":"+77011000006"}' "$BASE/api/auth/send-code")"
check "send-code limits one address" 'Please wait before requesting' "$(curl -s -X POST -H 'X-Forwarded-For: 10.250.0.1' -d '{"phone":"+77011000007"}' "$BASE/api/auth/send-code")"
check "rate limit sets Retry-After" 'Retry-After:' "$(curl -s -i -X POST -H 'X-Forwarded-For: 10.250.0.1' -d '{"phone":"+77011000008"}' "$BASE/api/auth/send-code")"

post -d '{"email":"aigul.work@example.kz"}' "$BASE/api/auth/send-code" > /dev/null
expect "verify-contact rejects a wrong code" '"attempts_remaining":4' -X POST -H "$AUTH" -d '{"email":"aigul.work@example.kz","code":"000000"}' "$BASE/api/account/verify-contact"
expect "verify-contact attaches the email" '"email":"aigul.work@example.kz"' -X POST -H "$AUTH" -d "{\"email\":\"aigul.work@example.kz\",\"code\":\"$(code_for aigul.work@example.kz)\"}" "$BASE/api/account/verify-contact"
expect "verify-contact marks the email verified" '"email_verified":true' -H "$AUTH" "$BASE/api/auth/me"
post -d '{"phone":"+77011000002"}' "$BASE/api/auth/send-code" > /dev/null
expect "verify-contact refuses a taken phone" 'An account with this phone number already exists.' -X POST -H "$AUTH" -d "{\"phone\":\"+77011000002\",\"code\":\"$(code_for +77011000002)\"}" "$BASE/api/account/verify-contact"
expect "verify-contact needs a token" 'You need to sign in' -X POST -d '{"phone":"+77011000002","code":"123456"}' "$BASE/api/account/verify-contact"
post -H "$MAILER" -d '{"vin":"JA4J4UA84NZ667788","make":"Mitsubishi","model":"Outlander","year":2022}' "$BASE/api/account/vehicles" > /dev/null
post -H "$MAILER" -d '{"vin":"KNAPB81ABJ7650001","make":"Kia","model":"Rio","year":2020}' "$BASE/api/account/vehicles" > /dev/null
expect "verify-contact links a Telegram customer by phone" '"merged":true' -X POST -H "$MAILER" -d "{\"phone\":\"+77011000006\",\"code\":\"$(code_for +77011000006)\"}" "$BASE/api/account/verify-contact"
expect "linked account keeps the app name and email" '"email":"new.client@example.kz"' -H "$MAILER" "$BASE/api/auth/me"
expect "linked account names the Telegram history" '"channels":["telegram"]' -H "$MAILER" "$BASE/api/account/overview"
expect "linked account keeps the app car" '"vin":"KNAPB81ABJ7650001"' -H "$MAILER" "$BASE/api/account/overview"
check "linked account keeps one car per VIN" '1' "$(curl -s -H "$MAILER" "$BASE/api/account/overview" | grep -o '"garage":\[[^]]*\]' | grep -o '"vin":"JA4J4UA84NZ667788"' | wc -l | tr -d ' ')"

expect "maxibot refuses a malformed turn" 'Invalid request' -X POST -d '{"source":"chat","chatId":"1","userMessages":[],"userImages":[]}' "$BASE/api/chat/user-question"
expect "maxibot refuses a claimed Telegram identity" 'Invalid request' -X POST -d '{"source":"telegram","chatId":"7","userMessages":["мой заказ"],"userImages":[]}' "$BASE/api/chat/user-question"
expect "maxibot refuses a guest claiming an account chat" 'Sign in to continue this conversation' -X POST -d '{"source":"chat","chatId":"1000000001","userMessages":["история"],"userImages":[]}' "$BASE/api/chat/user-question"
expect "maxibot without an AI key fails cleanly" 'Internal server error' -X POST -d '{"source":"chat","chatId":"424242","userMessages":["привет"],"userImages":[]}' "$BASE/api/chat/user-question"
PNG='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFUlEQVR4nGP4z8DQAMIMDAz//4MwADfmBvtNyy9AAAAAAElFTkSuQmCC'
UPLOAD=$(post -d "{\"images\":[\"$PNG\",\"bm90IGFuIGltYWdl\"]}" "$BASE/api/images/bulk-upload")
check "image upload keeps only real images" '"urls":["http://localhost:8080/api/images/' "$UPLOAD"
IMAGE=$(printf '%s' "$UPLOAD" | grep -o 'http://[^"]*' | head -n 1)
check "image is re-encoded as JPEG" 'Content-Type: image/jpeg' "$(curl -s -D - -o /dev/null "$IMAGE")"
check "image is served without sniffing" 'X-Content-Type-Options: nosniff' "$(curl -s -D - -o /dev/null "$IMAGE")"
expect "image bulk delete" '"deleted":1,"failed":1' -X POST -d "{\"ids\":[\"$IMAGE\",\"abc\"]}" "$BASE/api/images/bulk-delete"
expect "deleted image is gone" 'Not found' "$IMAGE"
expect "image upload needs images" 'images must be a non-empty array' -X POST -d '{"images":[]}' "$BASE/api/images/bulk-upload"
expect "database health" '"status":"ok"' "$BASE/api/health/db"
check "account stream opens" 'retry: 15000' "$(curl -s -N -m 2 -H "$AUTH" "$BASE/api/account/events/stream")"
expect "account stream needs a token" 'You need to sign in' "$BASE/api/account/events/stream"

expect "stock check needs a session" 'You need to sign in' -X POST -d '{"article":"04465-02220"}' "$BASE/api/search/warehouse-availability"
expect "stock check needs an article or a name" 'Provide an article/oem' -X POST -H "$AUTH" -d '{}' "$BASE/api/search/warehouse-availability"
expect "stock check rejects a non-article" 'not a part-number shape' -X POST -H "$AUTH" -d '{"article":"brake pads"}' "$BASE/api/search/warehouse-availability"
expect "stock check by name waits for Gemini" 'OEM resolution is unavailable' -X POST -H "$AUTH" -d '{"partName":"тормозные колодки"}' "$BASE/api/search/warehouse-availability"

expect "admin key is admin-only" 'Forbidden' -X POST -H "$AUTH" -d '{"key":"x"}' "$BASE/api/auth/admin-key"
ADMIN="Authorization: Bearer $(login $ADMIN_PHONE)"
expect "admin key rejects a wrong key" 'Invalid admin key' -X POST -H "$ADMIN" -d '{"key":"wrong"}' "$BASE/api/auth/admin-key"
expect "admin key elevates" '"success":true' -X POST -H "$ADMIN" -d "{\"key\":\"$ADMIN_KEY\"}" "$BASE/api/auth/admin-key"
expect "me shows the elevation" '"admin_elevated":true' -H "$ADMIN" "$BASE/api/auth/me"
expect "admin stream is admin-only" 'Forbidden' -H "$AUTH" "$BASE/api/admin/events/stream"
curl -s -N -m 4 -H "$ADMIN" "$BASE/api/admin/events/stream" > "$STREAM" &
sleep 1
post -H "$AUTH" -d "{\"items\":[{\"quote_id\":\"$QUOTE\",\"quantity\":1}]}" "$BASE/api/account/part-orders" > /dev/null
sleep 1
check "admin stream sees a new order" '"type":"order.created"' "$(cat "$STREAM")"
expect "catalog part lookup is admin-only" 'Admin key required' -X POST -H "$AUTH" -d '{}' "$BASE/api/search/resolveCatalogPart"
expect "catalog part lookup validates its request" 'invalid_request' -X POST -H "$ADMIN" -d '{"ssd":"x","unitId":"1"}' "$BASE/api/search/resolveCatalogPart"
expect "analog check is admin-only" 'Admin key required' -X POST -H "$AUTH" -d '{}' "$BASE/api/search/verifyAnalogCompatibility"
expect "analog check refuses a caller-chosen target" 'caller_target_rejected' -X POST -H "$ADMIN" -d '{"oemCode":"X"}' "$BASE/api/search/verifyAnalogCompatibility"
expect "analog check validates its request" 'invalid_request' -X POST -H "$ADMIN" -d '{"ssd":"x"}' "$BASE/api/search/verifyAnalogCompatibility"
expect "catalog search is admin-only" 'Admin key required' -X POST -H "$AUTH" -d '{}' "$BASE/api/search/catalogSearch"
expect "catalog search needs a part name" 'Missing required fields' -X POST -H "$ADMIN" -d '{"vin":"JT2BF22K1W0123456"}' "$BASE/api/search/catalogSearch"
expect "catalog search runs every stage" '"matchSource":"none"' -X POST -H "$ADMIN" -d '{"vin":"JT2BF22K1W0123456","partName":"колодки тормозные"}' "$BASE/api/search/catalogSearch"
expect "calendar top-up is admin-only" 'Admin key required' -X POST -H "$AUTH" "$BASE/api/add"
expect "calendar top-up" '"success":true' -X POST -H "$ADMIN" "$BASE/api/add"

expect "logout" '"success":true' -X POST -H "$AUTH" "$BASE/api/auth/logout"
expect "logout ends the session" '"authenticated":false' -H "$AUTH" "$BASE/api/auth/me"

echo
if [ "$failures" -eq 0 ]; then
    echo "all smoke checks passed"
else
    echo "$failures smoke checks failed"
    exit 1
fi
