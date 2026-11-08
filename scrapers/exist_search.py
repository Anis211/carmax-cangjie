"""One-shot exist.ru search script (Phase 10 Plan 10-05, AVC-05, Tier 2).

Implements exactly the STATUS=READY machine-validated extraction contract
recorded in `.planning/phases/10-analog-compatibility-verification-via-catalog-
image-based-oe/10-EXIST-CONTRACT.md` (Plan 10-02 reconnaissance): RESULT_MODE=
DOM -- exist.ru's `/Price/?pid=<catalogId>` pages embed the *entire*
cross-reference offer table as a server-rendered inline
`var _data = [...]; var _favs = [];` JSON assignment. No separate REST/XHR
call is required. An OEM number that matches more than one manufacturer
catalog resolves `/Price/?pcode=<oemCode>` to a catalog-picker page instead;
this script follows a bounded number of `/Price/?pid=` candidate links and
stops at the first candidate whose `_data` array has more than one real
cross-referenced entry (STATE.md Phase 10-02 decision).

Before ANY live search, this script refuses to run unless the contract file
is `STATUS=READY`, its recorded fixture evidence hashes verify against the
actual committed fixtures on disk, and its recorded RESULT_MODE/
CONTRACT_MARKER/BRAND_FIELD/PART_NUMBER_FIELD values exactly match this
script's own hardcoded extraction contract (drift detection) -- see
`load_and_verify_contract()`. This closes the loop the recon contract opened:
selectors/fields can never silently diverge between the recorded evidence and
the production parser.

Contract (stdout, exactly one JSON document):
  success:  {"ok": true, "offers": [{"brand","partNumber","price","name"}, ...]}
  failure:  {"ok": false, "error": "<code>", "retryable": <bool>}

Error codes: missing_args, contract_not_ready, contract_drift, unhydrated,
blocked, rate_limited, network, unexpected, invalid_contract_case
(offline-test-double guard only).

Fixture/offline test-double mode: ROSSKO_CONTRACT_TEST=1 with
ROSSKO_CONTRACT_CASE=<case> never touches the network (matches
python/carreta_search.py's convention). ROSSKO_CONTRACT_CASE=fixture_html
reads the checked-in real captured fixture
(tests/fixtures/exist-search.sample.html), verifies the contract exactly as
the live path would, and runs it through the exact same
classify_page()/offers_from_entries() functions the live path uses -- fixture
mode cannot bypass production parsing or contract verification.
"""

import hashlib
import json
import os
import re
import sys
import threading
from pathlib import Path
from urllib.parse import quote

_EMITTED = False

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = Path(SCRIPT_DIR).resolve().parent
PHASE_DIR = (
    REPO_ROOT
    / ".planning"
    / "phases"
    / "10-analog-compatibility-verification-via-catalog-image-based-oe"
)

DEFAULT_CONTRACT_PATH = PHASE_DIR / "10-EXIST-CONTRACT.md"
DEFAULT_FIXTURE_JSON_PATH = REPO_ROOT / "tests" / "fixtures" / "exist-search.sample.json"
DEFAULT_FIXTURE_HTML_PATH = REPO_ROOT / "tests" / "fixtures" / "exist-search.sample.html"

BASE_URL = "https://www.exist.ru"

HARD_TIMEOUT_SECONDS = 90  # bounds up to 1 pcode fetch + MAX_PICKER_FOLLOWS pid fetches
FETCH_TIMEOUT_MS = 15_000
MAX_PICKER_FOLLOWS = 3

# Literal machine-validated contract values (Plan 10-02, 10-EXIST-CONTRACT.md).
# load_and_verify_contract() asserts these exactly match the contract file's
# own recorded fields at every invocation -- this script never guesses at
# selectors independent of that recorded evidence.
RESULT_MODE = "DOM"
CONTRACT_MARKER = r"var\s+_data\s*=\s*(\[.*?\])\s*;\s*var\s+_favs"
BRAND_FIELD = "CatalogName"
PART_NUMBER_FIELD = "PartNumber"

DATA_BLOB_RE = re.compile(CONTRACT_MARKER, re.DOTALL)
PICKER_LINK_RE = re.compile(r'href="(/Price/\?pid=([0-9A-Za-z]+))"')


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
        # exist.ru's public /Price/ search has no auth realm -- a 401/403/503
        # here is an anti-bot challenge/block signal, not a credential
        # failure (mirrors carreta_search.py's identical policy).
        return error_payload("blocked", True)
    return error_payload("unexpected", False)


# ---------------------------------------------------------------------------
# Contract verification. Runs before every live search AND before the
# fixture_html offline case (both consume the same pinned evidence).
# ---------------------------------------------------------------------------


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parse_contract(text: str) -> dict:
    fields = {}
    for line in text.splitlines():
        line = line.strip()
        m = re.match(r"^([A-Z0-9_]+)=(.*)$", line)
        if m:
            fields[m.group(1)] = m.group(2)
    return fields


def _contract_path() -> Path:
    return Path(os.environ.get("EXIST_CONTRACT_PATH", str(DEFAULT_CONTRACT_PATH)))


def _fixture_json_path() -> Path:
    return Path(os.environ.get("EXIST_FIXTURE_JSON_PATH", str(DEFAULT_FIXTURE_JSON_PATH)))


def _fixture_html_path() -> Path:
    return Path(os.environ.get("EXIST_FIXTURE_HTML_PATH", str(DEFAULT_FIXTURE_HTML_PATH)))


def load_and_verify_contract():
    """Fail closed unless 10-EXIST-CONTRACT.md is STATUS=READY, its recorded
    evidence hashes verify against the actual fixtures on disk, and its
    recorded RESULT_MODE/CONTRACT_MARKER/BRAND_FIELD/PART_NUMBER_FIELD/
    fixture-path fields exactly match this script's own hardcoded extraction
    contract. Returns (True, None) on success or (False, error_code) on the
    first failure encountered.
    """
    contract_path = _contract_path()
    if not contract_path.exists():
        return False, "contract_not_ready"

    fields = parse_contract(contract_path.read_text(encoding="utf-8"))

    if fields.get("STATUS") != "READY":
        return False, "contract_not_ready"

    if fields.get("RESULT_MODE") != RESULT_MODE:
        return False, "contract_drift"
    if fields.get("CONTRACT_MARKER") != CONTRACT_MARKER:
        return False, "contract_drift"
    if fields.get("BRAND_FIELD") != BRAND_FIELD:
        return False, "contract_drift"
    if fields.get("PART_NUMBER_FIELD") != PART_NUMBER_FIELD:
        return False, "contract_drift"

    fixture_json_path = _fixture_json_path()
    fixture_html_path = _fixture_html_path()

    expected_json_field = fixture_json_path.name and _relative_or_none(fixture_json_path)
    expected_html_field = fixture_html_path.name and _relative_or_none(fixture_html_path)
    if expected_json_field and fields.get("FIXTURE_JSON") != expected_json_field:
        return False, "contract_drift"
    if expected_html_field and fields.get("FIXTURE_HTML") != expected_html_field:
        return False, "contract_drift"

    fixture_json_sha = fields.get("FIXTURE_JSON_SHA256")
    fixture_html_sha = fields.get("FIXTURE_HTML_SHA256")
    if not fixture_json_sha or not fixture_html_sha:
        return False, "contract_drift"

    if not fixture_json_path.exists() or not fixture_html_path.exists():
        return False, "contract_drift"

    if sha256_hex(fixture_json_path.read_bytes()) != fixture_json_sha:
        return False, "contract_drift"
    if sha256_hex(fixture_html_path.read_bytes()) != fixture_html_sha:
        return False, "contract_drift"

    return True, None


def _relative_or_none(path: Path):
    try:
        return path.resolve().relative_to(REPO_ROOT).as_posix()
    except ValueError:
        return None


# ---------------------------------------------------------------------------
# Pure production parser. Both the live DynamicFetcher path and
# ROSSKO_CONTRACT_CASE=fixture_html call these exact functions -- fixture
# mode must not bypass production parsing.
# ---------------------------------------------------------------------------


def _find_picker_links(html_text):
    seen = []
    for href, pid in PICKER_LINK_RE.findall(html_text or ""):
        if href not in [h for h, _ in seen]:
            seen.append((href, pid))
    return seen


def classify_page(html_text) -> dict:
    """Classify one fetched exist.ru page's rendered HTML into exactly one
    outcome kind, using ONLY the machine-validated CONTRACT_MARKER evidence
    (RESULT_MODE=DOM). Never falls back to a guessed selector.

    Returns one of:
      {"kind": "entries", "entries": [...]}  -- blob matched and parsed
      {"kind": "picker", "pids": [...]}      -- no blob, but catalog-picker
                                                 links were found (multi-catalog
                                                 OEM match)
      {"kind": "unhydrated"}                  -- neither blob nor picker links
                                                 found (JS-shell/anti-bot shape)
      {"kind": "malformed"}                   -- blob marker matched but its
                                                 content failed to parse as a
                                                 JSON array
    """
    match = DATA_BLOB_RE.search(html_text or "")
    if match is None:
        pids = [pid for _, pid in _find_picker_links(html_text)]
        if pids:
            return {"kind": "picker", "pids": pids}
        return {"kind": "unhydrated"}
    try:
        entries = json.loads(match.group(1))
    except json.JSONDecodeError:
        return {"kind": "malformed"}
    if not isinstance(entries, list):
        return {"kind": "malformed"}
    return {"kind": "entries", "entries": entries}


def offers_from_entries(entries):
    """Map raw `_data` entries to {brand, partNumber, price, name}. Malformed
    rows (missing brand/partNumber) are skipped individually without any code
    execution on entry content -- pure dict field access only. No single
    reliable top-level numeric price exists on the DOM `_data` blob (observed
    minPrice/maxPrice are always 0; real per-offer prices live nested under
    AggregatedParts[].price, not a field the machine-validated contract
    names), so price always stays null rather than fabricating a selector
    outside BRAND_FIELD/PART_NUMBER_FIELD.
    """
    offers = []
    for entry in entries or []:
        if not isinstance(entry, dict):
            continue
        brand = entry.get(BRAND_FIELD)
        part_number = entry.get(PART_NUMBER_FIELD)
        if not brand or not part_number:
            continue
        description = entry.get("Description")
        offers.append(
            {
                "brand": str(brand).strip(),
                "partNumber": str(part_number).strip(),
                "price": None,
                "name": str(description).strip() if description else "",
            }
        )
    return offers


def _outcome_from_entries(entries):
    if not entries:
        # Explicit empty `_data = []` -- the SAME evidence source used for
        # positive matches (RESULT_MODE=DOM); a genuinely empty array is as
        # explicit a "no cross-references" signal as this contract can give,
        # analogous to carreta_search.py's own site-rendered no-results marker.
        return {"ok": True, "offers": []}
    offers = offers_from_entries(entries)
    if offers:
        return {"ok": True, "offers": offers}
    # Entries existed but none had a valid brand/partNumber pair: the row
    # shape drifted or is corrupted, not a real empty catalog -- fail closed.
    return error_payload("unexpected", False)


def emit_fixture_html_case() -> None:
    ok, error_code = load_and_verify_contract()
    if not ok:
        emit(error_payload(error_code, False))
        return
    try:
        html = _fixture_html_path().read_text(encoding="utf-8")
    except OSError:
        emit(error_payload("unexpected", False))
        return
    result = classify_page(html)
    if result["kind"] != "entries":
        emit(error_payload("unexpected", False))
        return
    emit(_outcome_from_entries(result["entries"]))


def emit_malformed_markup_case() -> None:
    """Proves classify_page/offers_from_entries fail closed (T-10-07): a
    `_data` blob whose every entry is missing its brand or partNumber
    counterpart must never become a false empty success. Uses a small
    synthetic blob embedded here (not the checked-in real fixture) so this
    case is self-contained and cannot be satisfied by editing the fixture.
    """
    bad_html = (
        '<script type="text/javascript">'
        'var _data = [{"CatalogName":"Toyota"},{"PartNumber":"90915-YZZD4"}];'
        " var _favs = [];</script>"
    )
    result = classify_page(bad_html)
    if result["kind"] != "entries":
        emit({"ok": False, "error": "fail_closed_violation", "retryable": False})
        return
    outcome = _outcome_from_entries(result["entries"])
    if outcome.get("ok") is True:
        # A malformed-row blob that somehow produced a "successful" result is
        # exactly the failure this case guards against.
        emit({"ok": False, "error": "fail_closed_violation", "retryable": False})
        return
    emit(outcome)


def emit_unhydrated_case() -> None:
    """Proves the JS-shell/anti-bot shape (no `_data` blob, no picker links)
    -- the exact shape RESEARCH.md's Pitfall 3 warned about before Plan
    10-02's recon proved the hydrated-DOM contract -- classifies as a
    retryable failure, never a false empty success.
    """
    bad_html = "<html><body><noscript>Please enable JavaScript</noscript></body></html>"
    result = classify_page(bad_html)
    if result["kind"] != "unhydrated":
        emit({"ok": False, "error": "fail_closed_violation", "retryable": False})
        return
    emit(error_payload("unhydrated", True))


def emit_contract_case(oem_code: str) -> None:
    contract_case = os.getenv("ROSSKO_CONTRACT_CASE", "")
    if contract_case == "fixture_html":
        emit_fixture_html_case()
        return
    if contract_case == "malformed_markup":
        emit_malformed_markup_case()
        return
    if contract_case == "unhydrated_markup":
        emit_unhydrated_case()
        return

    payloads = {
        "success": {
            "ok": True,
            "offers": [
                {
                    "brand": "CONTRACT",
                    "partNumber": oem_code,
                    "price": None,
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
    """Force-exits the process if the live fetch(es) ever hang past the bound.

    Windows has no SIGALRM, so a daemon timer thread + os._exit is the
    portable equivalent of a hard wall-clock kill switch (matches
    python/carreta_search.py's identical pattern).
    """

    def _kill():
        sys.stderr.write(
            f"FATAL: exist_search exceeded the hard {seconds}s bound; force-exiting.\n"
        )
        sys.stderr.flush()
        emit(error_payload("network", True))
        os._exit(1)

    timer = threading.Timer(seconds, _kill)
    timer.daemon = True
    timer.start()
    return timer


def run_live_search(oem_code: str) -> None:
    """One script invocation per original OEM number, never per analog
    (Pattern 1). Bounded two-hop flow (Plan 10-02 decision): GET the pcode
    search page; if it embeds `_data` directly, use it. If it instead
    resolves to a catalog-picker page, follow up to MAX_PICKER_FOLLOWS
    candidate `/Price/?pid=` links and stop at the first candidate whose
    `_data` array has more than one real cross-referenced entry.
    """
    from scrapling.fetchers import DynamicFetcher

    fetch_kwargs = dict(headless=True, network_idle=True, timeout=FETCH_TIMEOUT_MS)

    def fetch(url):
        return DynamicFetcher.fetch(url, **fetch_kwargs)

    search_url = f"{BASE_URL}/Price/?pcode={quote(oem_code)}"
    try:
        response = fetch(search_url)
    except Exception as exc:
        sys.stderr.write(f"exist_search fetch failed: {exc}\n")
        emit(error_payload("network", True))
        return

    status = getattr(response, "status", None)
    if status is None or not (200 <= status < 300):
        emit(classify_http_status(status or 0))
        return

    result = classify_page(response.html_content or "")

    if result["kind"] == "entries":
        emit(_outcome_from_entries(result["entries"]))
        return

    if result["kind"] == "malformed":
        emit(error_payload("unexpected", False))
        return

    if result["kind"] == "unhydrated":
        emit(error_payload("unhydrated", True))
        return

    # result["kind"] == "picker"
    candidates = result["pids"][:MAX_PICKER_FOLLOWS]
    if not candidates:
        emit(error_payload("unhydrated", True))
        return

    fallback_offers = None
    saw_malformed = False
    saw_unhydrated = False
    saw_explicit_empty = False

    for pid in candidates:
        pid_url = f"{BASE_URL}/Price/?pid={quote(pid)}"
        try:
            candidate_response = fetch(pid_url)
        except Exception as exc:
            sys.stderr.write(f"exist_search candidate fetch failed ({pid_url}): {exc}\n")
            saw_unhydrated = True
            continue

        candidate_status = getattr(candidate_response, "status", None)
        if candidate_status is None or not (200 <= candidate_status < 300):
            saw_unhydrated = True
            continue

        candidate_result = classify_page(candidate_response.html_content or "")

        if candidate_result["kind"] == "malformed":
            saw_malformed = True
            continue
        if candidate_result["kind"] in ("picker", "unhydrated"):
            saw_unhydrated = True
            continue

        entries = candidate_result["entries"]
        if not entries:
            saw_explicit_empty = True
            continue

        offers = offers_from_entries(entries)
        if not offers:
            saw_malformed = True
            continue

        if len(entries) > 1:
            # First candidate with a real (>1 entry) cross-reference table --
            # stop here (STATE.md Phase 10-02 decision).
            emit({"ok": True, "offers": offers})
            return
        if fallback_offers is None:
            fallback_offers = offers

    if fallback_offers:
        emit({"ok": True, "offers": fallback_offers})
        return
    if saw_malformed:
        emit(error_payload("unexpected", False))
        return
    if saw_unhydrated:
        emit(error_payload("unhydrated", True))
        return
    if saw_explicit_empty:
        emit({"ok": True, "offers": []})
        return
    emit(error_payload("unhydrated", True))


def main() -> None:
    if len(sys.argv) < 2 or not sys.argv[1].strip():
        emit(error_payload("missing_args", False))
        return
    oem_code = sys.argv[1].strip()

    if os.getenv("ROSSKO_CONTRACT_TEST") == "1":
        emit_contract_case(oem_code)
        return

    ok, error_code = load_and_verify_contract()
    if not ok:
        sys.stderr.write(f"exist_search refusing to run: contract check failed ({error_code})\n")
        emit(error_payload(error_code, False))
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
        print(f"exist_search failed: {exc}", file=sys.stderr)
        emit(error_payload("unexpected", False))
