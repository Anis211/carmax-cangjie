"""Search etp.alatrade.kz for an article and print every priced offer as JSON.

    alatrade_analogs.py <query> <ci_session> [rem_id] [part_name]

stdout (exit 0): JSON array of offers {NAME, BRAND, PIN, RVALUE, SNAME, PRICER1,
VENSL, DLVDT, IMAGES_FULL}. An empty array means Alatrade genuinely has no
article for the query -- every failure exits 1 instead, with one JSON line on
stderr {"error": <code>, "message", "retryable", "details"}. `auth_expired`
means the session must be renewed (alatrade_auth.py) and the search re-run.

Search is two steps: S1 finds the article (one row per brand, unpriced); S2
prices one ARTID with its crosses. See alatrade_client.py for the recorded
behaviour this follows.
"""

import json
import os
import random
import sys
import time
from urllib.parse import urljoin

import requests

from alatrade_client import (
    BASE_URL,
    FINGERPRINT_COOKIE,
    HOST,
    SEARCH_PAGE_URL,
    SEARCH_SPACING_SECONDS,
    SEARCH_URL,
    TIMEOUT,
    USER_AGENT,
    AlatradeError,
    ajax_headers,
    build_search_form,
    choose_artid,
    classify_search_response,
    fingerprint_cookie_value,
    flatten_tbl,
    is_auth_redirect,
    needs_second_step,
    rank_by_part_name,
)

DEBUG_MODE = os.getenv("ALATRADE_DEBUG", "0") == "1"


def _log(message):
    if DEBUG_MODE:
        sys.stderr.write(f"[DEBUG] {message}\n")
        sys.stderr.flush()


def new_session(ci_session, rem_id=""):
    session = requests.Session()
    session.headers["User-Agent"] = USER_AGENT
    session.cookies.set("ci_sessions", ci_session, domain=HOST, path="/")
    if rem_id:
        session.cookies.set("REMMEID", rem_id, domain=HOST, path="/")
    session.cookies.set(FINGERPRINT_COOKIE, fingerprint_cookie_value(), domain=HOST, path="/")
    return session


def _post_search(session, form, step):
    try:
        return session.post(
            f"{SEARCH_URL}?_={random.random()}",
            data=form,
            headers=ajax_headers(SEARCH_PAGE_URL),
            timeout=TIMEOUT,
            allow_redirects=False,
        )
    except requests.RequestException as exc:
        unreachable = isinstance(exc, (requests.ConnectTimeout, requests.ConnectionError))
        raise AlatradeError(
            "alatrade_unreachable" if unreachable else "alatrade_timeout",
            f"etp.alatrade.kz did not answer the {step} search: {type(exc).__name__}",
            retryable=not unreachable,
            details={"step": step},
        )


def search_step(session, form, step):
    """One search call, following the site's setVkorgInfo hop at most once."""
    response = _post_search(session, form, step)
    if is_auth_redirect(response.status_code, response.headers.get("location")):
        location = urljoin(BASE_URL + "/", response.headers["location"])
        _log(f"{step}: {response.status_code} -> {location}")
        try:
            session.get(location, timeout=TIMEOUT, allow_redirects=True)
        except requests.RequestException as exc:
            raise AlatradeError("alatrade_timeout", f"Alatrade redirect hop failed: {type(exc).__name__}", retryable=True)
        response = _post_search(session, form, step)
        if is_auth_redirect(response.status_code, response.headers.get("location")):
            raise AlatradeError(
                "auth_expired",
                f"Alatrade keeps redirecting search to {response.headers.get('location')}",
                retryable=True,
            )
    try:
        _, data = classify_search_response(
            response.status_code, response.headers.get("content-type"), response.text,
        )
    except AlatradeError as error:
        if error.code != "alatrade_rate_limited":
            raise
        # Another search on this session ran within the last second.
        time.sleep(SEARCH_SPACING_SECONDS)
        response = _post_search(session, form, step)
        _, data = classify_search_response(
            response.status_code, response.headers.get("content-type"), response.text,
        )
    return data


def search(session, query, part_name=""):
    data = search_step(session, build_search_form(query, "S1"), "S1")
    if not needs_second_step(data):
        _log("S1 answered with priced rows")
        return rank_by_part_name(flatten_tbl(data.get("TBL")), part_name)
    artid = choose_artid(data)
    if not artid:
        _log("S1 found no article")
        return []
    _log(f"S2 for ARTID {artid}")
    time.sleep(SEARCH_SPACING_SECONDS)
    data = search_step(session, build_search_form(artid, "S2"), "S2")
    return rank_by_part_name(flatten_tbl(data.get("TBL")), part_name)


def main(argv):
    query = argv[1].strip() if len(argv) > 1 else ""
    ci_session = argv[2].strip() if len(argv) > 2 else ""
    rem_id = argv[3].strip() if len(argv) > 3 else ""
    part_name = argv[4].strip() if len(argv) > 4 else ""
    if not query:
        raise AlatradeError("missing_query", "No article to search for")
    if not ci_session:
        raise AlatradeError("auth_expired", "No Alatrade session was passed", retryable=True)
    return search(new_session(ci_session, rem_id), query, part_name)


if __name__ == "__main__":
    try:
        offers = main(sys.argv)
    except AlatradeError as error:
        sys.stderr.write(json.dumps(error.payload(), ensure_ascii=False) + "\n")
        sys.stderr.flush()
        sys.exit(1)
    except Exception as error:  # a bug, not the vendor
        sys.stderr.write(json.dumps({
            "error": "alatrade_search_crash", "message": f"{type(error).__name__}: {error}",
            "retryable": False, "details": {},
        }, ensure_ascii=False) + "\n")
        sys.exit(1)
    sys.stdout.write(json.dumps(offers, ensure_ascii=False) + "\n")
    sys.stdout.flush()
