"""One-shot carreta.ru search script (Phase 10 Plan 10-04, AVC-04, Tier 1).

Searches carreta.ru's public offer catalog exactly once per invocation using
the *original* OEM number and decodes every `data-dumps` offer row on the
results page. carreta.ru requires no authentication -- it is a public search
site (D-07) -- so this script never sends or masks any session/auth header.

Contract (stdout, exactly one JSON document):
  success:  {"ok": true, "offers": [{"brand","partNumber","price","name"}, ...]}
  failure:  {"ok": false, "error": "<code>", "retryable": <bool>}

Error codes: missing_args, blocked, rate_limited, network, unexpected,
invalid_contract_case (offline-test-double guard only).

Fixture/offline test-double mode: ROSSKO_CONTRACT_TEST=1 with
ROSSKO_CONTRACT_CASE=<case> never touches the network. ROSSKO_CONTRACT_CASE=
fixture_html reads the checked-in real captured fixture
(tests/fixtures/carreta-search.sample.html) and runs it through the exact
same classify_search_page()/extract_offers() functions the live path uses --
fixture mode cannot bypass production parsing (mirrors
python/rossko_productcard.py's fixture_files convention).
"""

import base64
import json
import os
import sys
import threading
from urllib.parse import urlencode

_EMITTED = False

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(SCRIPT_DIR)
FIXTURE_PATH = os.path.join(
    REPO_ROOT, "tests", "fixtures", "carreta-search.sample.html"
)

HARD_TIMEOUT_SECONDS = 25
FETCH_TIMEOUT_MS = 20_000

# The exact phrase carreta.ru's own "no offers found" alert uses (verified via
# live capture, 2026-07-24: `<div class="alert alert-warning"><p><strong>
# Предложений не найдено</strong></p>...`).
NO_RESULTS_MARKER = "не найдено"


def emit(payload: dict) -> None:
    """Write the process contract exactly once, leaving diagnostics on stderr."""
    global _EMITTED
    if _EMITTED:
        return
    _EMITTED = True
    sys.stdout.buffer.write(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
    sys.stdout.buffer.write(b"\n")
    sys.stdout.flush()


def error_payload(error: str, retryable: bool) -> dict:
    return {"ok": False, "error": error, "retryable": retryable}


def classify_http_status(status: int) -> dict:
    if status == 429:
        return error_payload("rate_limited", True)
    if status >= 500:
        return error_payload("network", True)
    if status in (401, 403, 503):
        # carreta.ru has no auth realm -- a 401/403/503 here is an anti-bot
        # challenge/block signal, not a credential failure (Pitfall 4).
        return error_payload("blocked", True)
    return error_payload("unexpected", False)


# ---------------------------------------------------------------------------
# Pure production parser. Both the live DynamicFetcher path and
# ROSSKO_CONTRACT_CASE=fixture_html call these exact functions -- fixture
# mode must not bypass production parsing.
# ---------------------------------------------------------------------------


def extract_offers(page):
    """Decode every a.js-page-add-to-cart[data-dumps] row into
    {brand, partNumber, price, name}. Malformed base64/JSON rows (or rows
    missing maker/code_orig) are skipped individually; the caller uses the
    raw row count to distinguish "genuinely no result rows" from "result
    rows exist but none were parsable" (see classify_search_page).
    """
    rows = page.css('a.js-page-add-to-cart[data-dumps]')
    offers = []
    for el in rows:
        raw = el.attrib.get("data-dumps")
        if not raw:
            continue
        try:
            obj = json.loads(base64.b64decode(raw + "=="))
        except Exception:
            continue
        maker = obj.get("maker")
        code = obj.get("code_orig")
        if not maker or not code:
            continue
        offers.append(
            {
                "brand": str(maker),
                "partNumber": str(code),
                "price": obj.get("price"),
                "name": obj.get("name"),
            }
        )
    return offers, len(rows)


def has_no_results_marker(page) -> bool:
    for el in page.css("div.alert-warning"):
        text = el.get_all_text() or ""
        if NO_RESULTS_MARKER in text:
            return True
    return False


def classify_search_page(page) -> dict:
    """Given a parsed carreta.ru search-results page, decide the exactly-one
    outcome: real offers, explicit empty success, malformed-shape failure, or
    an ambiguous (possibly blocked/challenged) failure. Never returns a
    synthetic empty success unless the site's own no-results UI marker is
    present (must-have: blocked/challenged/timed-out responses stay
    retryable rather than becoming false empty success).
    """
    offers, row_count = extract_offers(page)
    if offers:
        return {"ok": True, "offers": offers}
    if row_count > 0:
        # Result markers exist but nothing decoded: the row shape changed or
        # is corrupted -- this is not an empty catalog, fail closed.
        return error_payload("unexpected", False)
    if has_no_results_marker(page):
        return {"ok": True, "offers": []}
    # Zero rows and no explicit no-results marker: cannot distinguish a real
    # empty catalog from a challenge/block page -- fail closed as retryable.
    return error_payload("blocked", True)


def emit_fixture_html_case() -> None:
    try:
        with open(FIXTURE_PATH, "r", encoding="utf-8") as fh:
            html = fh.read()
        from scrapling.parser import Selector

        page = Selector(content=html)
    except Exception:
        emit(error_payload("unexpected", False))
        return
    emit(classify_search_page(page))


def emit_malformed_markup_case() -> None:
    """Proves classify_search_page/extract_offers fail closed (T-10-07):
    result markers present but every data-dumps row is corrupt must never
    become an empty success. Uses a small synthetic HTML snippet embedded
    here (not the checked-in real fixture) so this case is self-contained
    and cannot be satisfied by editing the real fixture file.
    """
    from scrapling.parser import Selector

    bad_html = (
        '<div class="main__content"><table class="result-table"><tbody>'
        '<tr><td><a class="js-page-add-to-cart" data-dumps="not-valid-base64!!!"></a></td></tr>'
        '<tr><td><a class="js-page-add-to-cart" data-dumps="AAAA"></a></td></tr>'
        "</tbody></table></div>"
    )
    page = Selector(content=bad_html)
    result = classify_search_page(page)
    if result.get("ok") is True:
        # A malformed-row page that somehow produced a "successful" result is
        # exactly the failure this case guards against -- surface it
        # distinctly rather than folding it into a normal success payload.
        emit({"ok": False, "error": "fail_closed_violation", "retryable": False})
        return
    emit(result)


def emit_contract_case(oem_code: str) -> None:
    contract_case = os.getenv("ROSSKO_CONTRACT_CASE", "")
    if contract_case == "fixture_html":
        emit_fixture_html_case()
        return
    if contract_case == "malformed_markup":
        emit_malformed_markup_case()
        return

    payloads = {
        "success": {
            "ok": True,
            "offers": [
                {
                    "brand": "CONTRACT",
                    "partNumber": oem_code,
                    "price": 100.0,
                    "name": "Offline contract offer",
                }
            ],
        },
        "empty": {"ok": True, "offers": []},
        "blocked": error_payload("blocked", True),
        "rate_limited": error_payload("rate_limited", True),
        "retryable_network": error_payload("network", True),
        "nonretryable_http": error_payload("unexpected", False),
    }
    emit(
        payloads.get(
            contract_case,
            error_payload("invalid_contract_case", False),
        )
    )


def _start_watchdog(seconds):
    """Force-exits the process if the live fetch ever hangs past the bound.

    Windows has no SIGALRM, so a daemon timer thread + os._exit is the
    portable equivalent of a hard wall-clock kill switch (matches
    tests/scrapling-dynamic-fetcher-smoke.py's Plan 10-01 pattern).
    """

    def _kill():
        sys.stderr.write(
            f"FATAL: carreta_search exceeded the hard {seconds}s bound; force-exiting.\n"
        )
        sys.stderr.flush()
        emit(error_payload("network", True))
        os._exit(1)

    timer = threading.Timer(seconds, _kill)
    timer.daemon = True
    timer.start()
    return timer


def run_live_search(oem_code: str) -> None:
    """Exactly one DynamicFetcher fetch per script invocation (Pattern 1):
    one call per original OEM number, never per analog."""
    from scrapling.fetchers import DynamicFetcher

    query = urlencode({"q": oem_code})
    url = f"https://carreta.ru/search/?{query}"

    try:
        response = DynamicFetcher.fetch(
            url,
            headless=True,
            network_idle=True,
            timeout=FETCH_TIMEOUT_MS,
        )
    except Exception as exc:
        sys.stderr.write(f"carreta_search fetch failed: {exc}\n")
        emit(error_payload("network", True))
        return

    status = getattr(response, "status", None)
    if status is None or not (200 <= status < 300):
        emit(classify_http_status(status or 0))
        return

    emit(classify_search_page(response))


def main() -> None:
    if len(sys.argv) < 2 or not sys.argv[1].strip():
        emit(error_payload("missing_args", False))
        return
    oem_code = sys.argv[1].strip()

    if os.getenv("ROSSKO_CONTRACT_TEST") == "1":
        emit_contract_case(oem_code)
        return

    watchdog = _start_watchdog(HARD_TIMEOUT_SECONDS)
    try:
        run_live_search(oem_code)
    finally:
        watchdog.cancel()
    if not _EMITTED:
        emit(error_payload("network", True))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"carreta_search failed: {exc}", file=sys.stderr)
        emit(error_payload("unexpected", False))
