"""Shared request building and response parsing for etp.alatrade.kz.

Everything here is a pure function over dicts/strings so it can be tested
against recorded responses (python/tests/fixtures/alatrade/*) without touching
the network. alatrade_auth.py and alatrade_analogs.py do the I/O.

What the site does, recorded 2026-12-13 from its own login JS
(/js/rz/<hash>.js) and live requests:

* Login is POST /authorization/auth/ with LOGIN, PASSWORD, CAPTCHA, KUNNR,
  CAPTCHA_HASH (form-encoded, X-Requested-With). The answer is always
  {"status", "arr_messages", "data"}; the reason for a refusal is in
  arr_messages[].text, never in data.
* The login page JS sets an `etp_fp` cookie (base64url JSON of a browser
  fingerprint) before the form can be posted. Without it every login is
  refused with "Не удалось определить цифровой отпечаток устройства" -- that is
  the `{"status": false}` the old spider reported on every attempt.
* status=true with data.captchaHash means "solve a captcha first", NOT logged
  in. status=true with data == [] (or data.redirectUrl) is the real success.
  data.twoFactor and data.clientChoice are further steps the site can ask for.
* A fresh session must load "/" once; the site may route it through
  /authorization/setVkorgInfo/ (303/307) to pick the sales org before search
  answers. Search on a session that is not (or no longer) logged in answers
  200 {"status": false, "arr_messages": [{"text": "Нет доступа к функционалу"}]}.
* nginx answers 403 to the default python-requests User-Agent.
"""

import base64
import json

BASE_URL = "https://etp.alatrade.kz"
HOST = "etp.alatrade.kz"
AUTH_URL = f"{BASE_URL}/authorization/auth/"
CAPTCHA_IMAGE_URL = f"{BASE_URL}/captcha/getCaptcha"
CONFIRM_CAPTCHA_URL = f"{BASE_URL}/captcha/confirmCaptcha"
SEARCH_URL = f"{BASE_URL}/search/getArticlesBySearch"
SEARCH_PAGE_URL = f"{BASE_URL}/search"

USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36"
)

# The shape collectFingerprint() builds in the site's JS. The server only
# checks that the cookie is present and decodes; one stable value keeps the
# login and every later search on the same "device".
FINGERPRINT = {
    "browserName": "Chrome",
    "browserVersion": "142.0.0.0",
    "browserEngine": "Blink",
    "browserLanguage": "ru-RU",
    "osName": "Windows",
    "osVersion": "10",
    "cpuCores": 8,
    "screenResolution": "1920x1080",
    "colorDepth": 24,
    "timezoneOffset": -300,
}
FINGERPRINT_COOKIE = "etp_fp"

# (connect, read) seconds for requests. The site answers in ~1-2s; a search
# with many crosses has taken up to ~6s.
TIMEOUT = (8, 30)

# arr_messages texts that mean "this session is not logged in".
_AUTH_LOST_MARKERS = (
    "нет доступа к функционалу",
    "только авторизованным",
    "авторизуйтесь",
)
# "Между поисковыми запросами должно пройти некоторое время ( 1 сек. )" -- the
# site wants at least a second between two searches of one session.
_RATE_LIMIT_MARKERS = ("должно пройти некоторое время",)
SEARCH_SPACING_SECONDS = 1.3


class AlatradeError(Exception):
    """A failure with a stable code the Node bridge can route on."""

    def __init__(self, code, message, retryable=False, details=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = retryable
        self.details = details or {}

    def payload(self):
        return {
            "error": self.code,
            "message": self.message,
            "retryable": self.retryable,
            "details": self.details,
        }


def fingerprint_cookie_value(fingerprint=None):
    raw = json.dumps(fingerprint or FINGERPRINT, separators=(",", ":"))
    return base64.urlsafe_b64encode(raw.encode("utf-8")).decode("ascii").rstrip("=")


def ajax_headers(referer=None):
    return {
        "Accept": "application/json, text/javascript, */*; q=0.01",
        "Accept-Language": "ru-RU,ru;q=0.9,en;q=0.8",
        "X-Requested-With": "XMLHttpRequest",
        "Origin": BASE_URL,
        "Referer": referer or f"{BASE_URL}/",
    }


def build_auth_form(login, password, captcha_hash="", kunnr=""):
    # The page strips a leading "+" from phone-number logins.
    login = str(login or "").strip().lstrip("+")
    return {
        "LOGIN": login,
        "PASSWORD": str(password or ""),
        "CAPTCHA": "",
        "KUNNR": str(kunnr or ""),
        "CAPTCHA_HASH": str(captcha_hash or ""),
    }


def build_confirm_captcha_form(captcha_hash, captcha_value, login):
    # getApiAjax() in the site's JS appends FORMAT and LANG to every call.
    return {
        "captchaHash": captcha_hash,
        "captchaValue": captcha_value,
        "login": str(login or "").strip().lstrip("+"),
        "FORMAT": "json",
        "LANG": "ru",
    }


def messages_text(response_json):
    """arr_messages[].text joined, de-duplicated, in order."""
    seen, out = set(), []
    if isinstance(response_json, dict):
        for item in response_json.get("arr_messages") or []:
            text = str((item or {}).get("text") or "").strip()
            if text and text not in seen:
                seen.add(text)
                out.append(text)
    return "; ".join(out)


def parse_auth_response(response_json):
    """Classify one /authorization/auth/ answer.

    Returns a dict with `kind` in:
      ok            logged in
      captcha       solve data.captchaHash, then post the login again
      two_factor    the account needs a TOTP code -- cannot be automated
      client_choice the login maps to several customers; re-post with KUNNR
      rejected      the site refused; `message` says why
    """
    if not isinstance(response_json, dict):
        return {"kind": "rejected", "message": "Alatrade login answered with non-JSON"}
    status = response_json.get("status")
    data = response_json.get("data")
    data = data if isinstance(data, dict) else {}
    message = messages_text(response_json)

    if data.get("twoFactor"):
        two_factor = data["twoFactor"] if isinstance(data["twoFactor"], dict) else {}
        return {
            "kind": "two_factor",
            "message": message or f"two-factor step: {two_factor.get('status') or 'code required'}",
        }
    if status is True and data.get("captchaHash"):
        return {"kind": "captcha", "captcha_hash": str(data["captchaHash"]), "message": message}
    if status is True:
        return {"kind": "ok", "redirect_url": data.get("redirectUrl"), "message": message}
    choices = data.get("clientChoice")
    if isinstance(choices, list) and choices:
        return {"kind": "client_choice", "choices": choices, "message": message}
    return {"kind": "rejected", "message": message or "Alatrade refused the login (no reason given)"}


def pick_kunnr(choices, preferred=""):
    """The KUNNR to log in as: ALATRADE_KUNNR when it is offered, else the first."""
    preferred = str(preferred or "").strip()
    ids = []
    for choice in choices or []:
        if isinstance(choice, dict):
            ids.append(str(choice.get("KUNNR") or choice.get("kunnr") or choice.get("id") or "").strip())
        else:
            ids.append(str(choice).strip())
    ids = [i for i in ids if i]
    if preferred and preferred in ids:
        return preferred
    return ids[0] if ids else ""


def build_search_form(query, step):
    """S1 searches the article; S2 prices one ARTID that S1 returned."""
    query = str(query or "").strip()
    if step == "S1":
        qtype, history = "1", query
    elif step == "S2":
        qtype, history = "5", ""
    else:
        raise ValueError(f"unknown search step {step!r}")
    return {
        "QUERY": query, "QUERY_TYPE": qtype, "QUERY_DATA": step,
        "QUERY_HYSTORY": history, "OPTRS": "true",
        "PKW": "", "LKW": "", "VIEW": "short", "GROUP": "0", "ZZSING": "S",
        "cashKey": "", "page": "1", "TTLLN": "0", "SRCNT": "0",
        "FORMAT": "json", "LANG": "ru",
    }


def is_auth_redirect(status_code, location):
    return 300 <= int(status_code or 0) < 400 and bool(location)


def classify_search_response(status_code, content_type, text):
    """One search answer -> ("ok", data) or raises AlatradeError.

    Redirects are handled by the caller (they may be the setVkorgInfo hop).
    """
    status_code = int(status_code or 0)
    if status_code in (403, 429):
        raise AlatradeError(
            "alatrade_blocked",
            f"Alatrade answered HTTP {status_code} to search",
            retryable=status_code == 429,
            details={"status": status_code},
        )
    if status_code >= 500:
        raise AlatradeError(
            "alatrade_server_error", f"Alatrade answered HTTP {status_code}",
            retryable=True, details={"status": status_code},
        )
    try:
        body = json.loads((text or "").strip())
    except ValueError:
        raise AlatradeError(
            "alatrade_bad_response",
            f"Alatrade search answered non-JSON ({content_type or 'no content-type'}, HTTP {status_code})",
            retryable=False,
            details={"status": status_code, "preview": (text or "")[:200]},
        )
    if not isinstance(body, dict):
        raise AlatradeError("alatrade_bad_response", "Alatrade search answered an unexpected JSON shape")
    if body.get("status") is not True:
        message = messages_text(body)
        lowered = message.lower()
        if any(marker in lowered for marker in _RATE_LIMIT_MARKERS):
            raise AlatradeError("alatrade_rate_limited", f"Alatrade throttled the search: {message}", retryable=True)
        if any(marker in lowered for marker in _AUTH_LOST_MARKERS):
            raise AlatradeError(
                "auth_expired", f"Alatrade session is not logged in: {message}",
                retryable=True,
            )
        raise AlatradeError(
            "alatrade_search_refused",
            f"Alatrade refused the search: {message or 'status=false, no reason given'}",
            retryable=False,
        )
    data = body.get("data")
    return "ok", (data if isinstance(data, dict) else {})


def choose_artid(data):
    """The ARTID S2 should price, or None when S1 found no article."""
    sdata = data.get("SDATA")
    if isinstance(sdata, list) and sdata and isinstance(sdata[0], dict) and sdata[0].get("ARTID"):
        return str(sdata[0]["ARTID"])
    tbl = data.get("TBL") or {}
    for key in ("FIRSTDATA", "SRCDATA"):
        rows = tbl.get(key) or []
        if isinstance(rows, list):
            for row in rows:
                if isinstance(row, dict) and row.get("ARTID"):
                    return str(row["ARTID"])
    return None


def needs_second_step(data):
    """S1 answers with priced rows directly only when SDATA is a non-empty list."""
    sdata = data.get("SDATA")
    return not (isinstance(sdata, list) and len(sdata) > 0)


OFFER_FIELDS = ("NAME", "BRAND", "PIN", "RVALUE", "SNAME", "PRICER1", "VENSL", "DLVDT")


def flatten_tbl(tbl):
    """TBL.SRCDATA[].NAMES[].PARAMS[] -> one dict per priced warehouse row."""
    results = []
    for row in (tbl or {}).get("SRCDATA") or []:
        if not isinstance(row, dict):
            continue
        for name_block in row.get("NAMES") or []:
            if not isinstance(name_block, dict):
                continue
            for params in name_block.get("PARAMS") or []:
                if not isinstance(params, dict):
                    continue
                item = {key: params.get(key) for key in OFFER_FIELDS}
                item["IMAGES_FULL"] = [x.strip() for x in (params.get("IMAGES_FULL") or []) if x]
                if item.get("PIN") or item.get("NAME"):
                    results.append(item)
    return results


def _normalize(value):
    # str.split() also splits on non-breaking spaces, tabs and newlines.
    return " ".join(str(value or "").lower().split())


def score_name(target, candidate):
    t, c = _normalize(target), _normalize(candidate)
    if not t or not c:
        return 0
    if c == t:
        return 100
    if c in t or t in c:
        return 80
    tt, ct = t.split(), c.split()
    common = [x for x in ct if x in tt]
    overlap = len(common) / max(len(tt), len(ct))
    first_bonus = 0.2 if tt[0] == ct[0] else 0
    return min(79, int((overlap + first_bonus) * 70))


def rank_by_part_name(results, part_name):
    """Best name match first. Never drops a row: the search is by article, and
    a catalog name in another language (or wording) must not empty the list."""
    if not part_name:
        return list(results)
    indexed = list(enumerate(results))
    indexed.sort(key=lambda pair: (-score_name(part_name, pair[1].get("NAME") or ""), pair[0]))
    return [row for _, row in indexed]
