VIN=JT2BF22K1W0123456
FAKE_PYTHON_DIR=$(mktemp -d)
export FAKE_PYTHON_DIR

printf '#!/bin/sh\ncat "$FAKE_PYTHON_DIR/$(basename "$2" .py).stdout" 2>/dev/null\n' > "$FAKE_PYTHON_DIR/python"
chmod 755 "$FAKE_PYTHON_DIR/python"
fake() {
    printf '%s' "$2" > "$FAKE_PYTHON_DIR/$1.stdout"
}
fake rossko_auth '{"auth": "K-smoke"}'
fake rossko_vin '{"ok": true, "data": {"car": {"id": 123, "brand": "TOYOTA", "name": "CAMRY", "catalog": "TOYOTA00", "ssd": "$*vehicle-ssd$", "catalogAggregator": "agg", "attributes": [{"key": "date", "value": "2019"}]}}}'
fake rossko_groups '{"ok": true, "response_text": "[{\"id\": \"10\", \"name\": \"Тормоза\", \"isLink\": false}, {\"id\": \"11\", \"name\": \"Колодки\", \"isLink\": true, \"parentId\": \"10\"}]"}'
fake rossko_details '{"ok": true, "response_text": "{\"units\": [{\"id\": \"500\", \"name\": \"Передние тормоза\", \"imageUrl\": \"https://img.laximo.ru/TOY/%size%/a.gif\", \"ssd\": \"$*unit-ssd$\"}]}"}'
fake rossko_unit '{"ok": true, "response_text": "{\"unit\": {\"id\": \"500\", \"imageUrl\": \"https://img.laximo.ru/TOY/%size%/a.gif\"}, \"parts\": [{\"name\": \"Колодки тормозные\", \"oemCode\": \"04465-33471\", \"codeOnImage\": \"1\"}]}"}'
fake rossko_link '{"ok": true, "products": [{"id": 1, "article": "0446533471", "brand": "TOYOTA", "stocks": [{"basePrice": 30000, "name": "Астана"}]}], "analogs": []}'
fake rossko_analogs '{"ok": true, "analogs": [{"article": "GDB3425", "brand": "TRW", "stocks": [{"basePrice": 12000, "name": "Астана"}]}]}'
