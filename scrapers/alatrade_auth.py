"""Log in to etp.alatrade.kz and print the session cookies as JSON.

stdout (exit 0): a JSON array of cookies [{name, value, domain, path, expires,
expires_epoch, max_age, secure, http_only, same_site}], ci_sessions among them.
stderr (exit 1): one JSON line {"error": <code>, "message", "retryable",
"details"} -- see AlatradeError. The Node bridge routes on `error`/`retryable`.

The request sequence is the one the site's own login page runs; see
alatrade_client.py for what each step is and why.
"""

import json
import os
import sys
import time
import base64
from datetime import datetime, timezone

import requests
from dotenv import load_dotenv

from alatrade_client import (
    AUTH_URL,
    BASE_URL,
    CAPTCHA_IMAGE_URL,
    CONFIRM_CAPTCHA_URL,
    FINGERPRINT_COOKIE,
    HOST,
    TIMEOUT,
    USER_AGENT,
    AlatradeError,
    ajax_headers,
    build_auth_form,
    build_confirm_captcha_form,
    fingerprint_cookie_value,
    parse_auth_response,
    pick_kunnr,
)

CREATE_TASK_URL = "https://api.anti-captcha.com/createTask"
GET_RESULT_URL = "https://api.anti-captcha.com/getTaskResult"
CAPTCHA_POLL_SECONDS = 45
# A wrong anti-captcha answer gets a fresh captcha from the site; one more try
# is worth it, an endless loop is not.
MAX_CAPTCHA_ROUNDS = 2

# The bridge spawns this with cwd=python/; .env.local lives one level up. Values
# already in the environment (Next.js loads .env.local) win.
_HERE = os.path.dirname(os.path.abspath(__file__))
load_dotenv(os.path.join(_HERE, "..", ".env.local"))

DEBUG_MODE = os.getenv("ALATRADE_DEBUG", "0") == "1"


def _log(message):
    if DEBUG_MODE:
        sys.stderr.write(f"[DEBUG] {message}\n")
        sys.stderr.flush()


def new_session():
    session = requests.Session()
    # trust_env stays on: HTTPS_PROXY / NO_PROXY decide the route (see
    # scripts/dev-cn.sh -- .alatrade.kz is in NO_PROXY).
    session.headers["User-Agent"] = USER_AGENT
    session.cookies.set(FINGERPRINT_COOKIE, fingerprint_cookie_value(), domain=HOST, path="/")
    return session


def _transport_error(step, exc):
    unreachable = isinstance(exc, (requests.ConnectTimeout, requests.ConnectionError))
    return AlatradeError(
        "alatrade_unreachable" if unreachable else "alatrade_timeout",
        f"etp.alatrade.kz did not answer at {step}: {type(exc).__name__}",
        retryable=not unreachable,
        details={"step": step, "proxy": _route()},
    )


def _route():
    """Which way requests went for this host -- for the error message only."""
    proxies = requests.utils.get_environ_proxies(BASE_URL)
    proxy = proxies.get("https") or proxies.get("all")
    if not proxy:
        return "direct"
    return "proxy " + proxy.split("@")[-1]


def _request(session, method, url, step, **kwargs):
    try:
        return session.request(method, url, timeout=TIMEOUT, **kwargs)
    except requests.RequestException as exc:
        raise _transport_error(step, exc)


def _json(response, step):
    if response.status_code in (403, 429):
        raise AlatradeError(
            "alatrade_blocked",
            f"Alatrade answered HTTP {response.status_code} at {step}",
            retryable=response.status_code == 429,
            details={"step": step, "status": response.status_code, "server": response.headers.get("server")},
        )
    try:
        return response.json()
    except ValueError:
        raise AlatradeError(
            "alatrade_bad_response",
            f"Alatrade answered non-JSON at {step} (HTTP {response.status_code})",
            retryable=response.status_code >= 500,
            details={"step": step, "status": response.status_code, "preview": response.text[:200]},
        )


def solve_captcha(session, captcha_hash, login, api_key):
    image = _request(
        session, "POST", CAPTCHA_IMAGE_URL, "captcha_image",
        data={"captchaHash": captcha_hash}, headers=ajax_headers(),
    )
    if image.status_code != 200 or not image.content:
        raise AlatradeError(
            "captcha_image_failed", f"Alatrade captcha image HTTP {image.status_code}", retryable=True,
        )
    if not api_key:
        raise AlatradeError(
            "captcha_required_no_key",
            "Alatrade asks for a captcha and ANTICAPTCHA_API_KEY is not set",
        )
    try:
        created = requests.post(CREATE_TASK_URL, json={
            "clientKey": api_key,
            "task": {
                "type": "ImageToTextTask",
                "body": base64.b64encode(image.content).decode("ascii"),
                "phrase": False, "case": False, "numeric": False, "math": False,
                "minLength": 4, "maxLength": 8,
            },
        }, timeout=(8, 20)).json()
    except (requests.RequestException, ValueError) as exc:
        raise AlatradeError("anticaptcha_unavailable", f"anti-captcha createTask failed: {type(exc).__name__}", retryable=True)
    if created.get("errorId") != 0 or not created.get("taskId"):
        raise AlatradeError(
            "anticaptcha_error",
            f"anti-captcha refused the task: {created.get('errorCode') or created.get('errorDescription') or created.get('errorId')}",
        )
    task_id = created["taskId"]
    deadline = time.monotonic() + CAPTCHA_POLL_SECONDS
    answer = ""
    while time.monotonic() < deadline:
        time.sleep(2)
        try:
            result = requests.post(GET_RESULT_URL, json={"clientKey": api_key, "taskId": task_id}, timeout=(8, 15)).json()
        except (requests.RequestException, ValueError):
            continue
        if result.get("errorId"):
            raise AlatradeError("anticaptcha_error", f"anti-captcha task failed: {result.get('errorCode')}", retryable=True)
        if result.get("status") == "ready":
            answer = str((result.get("solution") or {}).get("text") or "").strip()
            break
    if not answer:
        raise AlatradeError("captcha_solve_failed", "anti-captcha gave no answer in time", retryable=True)
    _log("captcha solved")

    confirm = _request(
        session, "POST", f"{CONFIRM_CAPTCHA_URL}?{time.time()}", "captcha_confirm",
        data=build_confirm_captcha_form(captcha_hash, answer, login), headers=ajax_headers(),
    )
    body = _json(confirm, "captcha_confirm")
    if body.get("status") is not True:
        # Wrong answer: the caller logs in again and gets a fresh captcha.
        return False
    return True


def login(session, user, password, api_key, kunnr_preference=""):
    _request(session, "GET", f"{BASE_URL}/", "login_page")
    captcha_hash, kunnr = "", ""
    captcha_rounds = 0
    for _ in range(MAX_CAPTCHA_ROUNDS + 3):
        response = _request(
            session, "POST", AUTH_URL, "auth",
            data=build_auth_form(user, password, captcha_hash, kunnr), headers=ajax_headers(),
        )
        verdict = parse_auth_response(_json(response, "auth"))
        _log(f"auth verdict: {verdict['kind']}")
        kind = verdict["kind"]
        if kind == "ok":
            return
        if kind == "captcha":
            if captcha_rounds >= MAX_CAPTCHA_ROUNDS:
                raise AlatradeError("captcha_solve_failed", "Alatrade kept rejecting the solved captcha", retryable=True)
            captcha_rounds += 1
            captcha_hash = verdict["captcha_hash"]
            if not solve_captcha(session, captcha_hash, user, api_key):
                captcha_hash = ""  # rejected answer -> ask for a new captcha
            continue
        if kind == "client_choice" and not kunnr:
            kunnr = pick_kunnr(verdict["choices"], kunnr_preference)
            if kunnr:
                continue
        if kind == "two_factor":
            raise AlatradeError(
                "alatrade_2fa_required",
                f"Alatrade account needs a two-factor code, which cannot be automated: {verdict['message']}",
            )
        raise AlatradeError("alatrade_login_rejected", f"Alatrade refused the login: {verdict['message']}")
    raise AlatradeError("alatrade_login_loop", "Alatrade login did not settle", retryable=True)


def finish_session(session):
    """Load "/" once so the site can run its setVkorgInfo hop (303/307) for the
    new session -- search answers "Нет доступа" until it has."""
    response = _request(session, "GET", f"{BASE_URL}/", "post_login", allow_redirects=True)
    hops = [h.headers.get("location") for h in response.history]
    _log(f"post-login hops: {hops}")
    return hops


def cookie_list(session):
    out = []
    for cookie in session.cookies:
        expires_epoch = int(cookie.expires) if cookie.expires else None
        out.append({
            "name": cookie.name,
            "value": cookie.value,
            "domain": cookie.domain,
            "path": cookie.path or "/",
            # ISO so `new Date(expires)` on the Node side parses it.
            "expires": datetime.fromtimestamp(expires_epoch, tz=timezone.utc).isoformat() if expires_epoch else None,
            "expires_epoch": expires_epoch,
            "max_age": None,
            "secure": bool(cookie.secure),
            "http_only": bool(cookie.has_nonstandard_attr("HttpOnly")),
            "same_site": cookie.get_nonstandard_attr("SameSite"),
        })
    return out


def main():
    user = os.getenv("ALATRADE_LOGIN", "").strip()
    password = os.getenv("ALATRADE_PASSWORD", "").strip()
    api_key = os.getenv("ANTICAPTCHA_API_KEY", "").strip()
    if not user or not password:
        raise AlatradeError("missing_credentials", "ALATRADE_LOGIN or ALATRADE_PASSWORD is not set")

    session = new_session()
    login(session, user, password, api_key, os.getenv("ALATRADE_KUNNR", ""))
    finish_session(session)
    cookies = cookie_list(session)
    if not any(c["name"] == "ci_sessions" and c["value"] for c in cookies):
        raise AlatradeError("alatrade_no_session_cookie", "Alatrade login succeeded but set no ci_sessions cookie", retryable=True)
    return cookies


if __name__ == "__main__":
    try:
        result = main()
    except AlatradeError as error:
        sys.stderr.write(json.dumps(error.payload(), ensure_ascii=False) + "\n")
        sys.stderr.flush()
        sys.exit(1)
    except Exception as error:  # a bug, not the vendor
        sys.stderr.write(json.dumps({
            "error": "alatrade_auth_crash", "message": f"{type(error).__name__}: {error}",
            "retryable": False, "details": {},
        }, ensure_ascii=False) + "\n")
        sys.exit(1)
    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    sys.stdout.flush()
