# === REACTOR + DNS FIX (MUST BE FIRST) ===
import sys
import socket

# Force IPv4-only DNS resolution (Windows fix)
socket.setdefaulttimeout(10)
_original_getaddrinfo = socket.getaddrinfo
def _ipv4_getaddrinfo(*args, **kwargs):
    results = _original_getaddrinfo(*args, **kwargs)
    return [r for r in results if r[0] == socket.AF_INET] or results
socket.getaddrinfo = _ipv4_getaddrinfo

# Install reactor BEFORE any scrapy imports
from twisted.internet import selectreactor
selectreactor.install()
# === END SETUP ===

import scrapy
import json
import random
import time
import os
import logging
from pathlib import Path
from scrapy.crawler import CrawlerProcess
from twisted.internet import reactor
from scrapy import signals
from scrapy.exceptions import DontCloseSpider
from urllib.parse import urljoin

# --- Configuration ---
BASE_URL = "https://etp.alatrade.kz"
SEARCH_URL = f"{BASE_URL}/search/getArticlesBySearch"
SEARCH_PAGE_URL = f"{BASE_URL}/search"
DEBUG_MODE = os.getenv("ALATRADE_DEBUG", "0") == "1"  # ← Default: OFF for production
LOG_DIR = Path("logs")
if DEBUG_MODE:
    LOG_DIR.mkdir(exist_ok=True)

SLICE = 2000


def _normalize(s: str) -> str:
    return (s or "").lower().strip().replace("\u00a0", " ").replace("\t", " ").replace("\n", " ")


def _score_name(target: str, candidate: str) -> int:
    t = _normalize(target); c = _normalize(candidate)
    if not t or not c: return 0
    if c == t: return 100
    if c in t or t in c: return 80
    tt = [x for x in t.split() if x]; ct = [x for x in c.split() if x]
    if not tt or not ct: return 0
    common = [x for x in ct if x in tt]
    overlap = len(common) / max(len(tt), len(ct))
    first_bonus = 0.2 if (tt and ct and tt[0] == ct[0]) else 0
    return min(79, int((overlap + first_bonus) * 70))


class AlatradeSearchSpider(scrapy.Spider):
    name = "alatrade_search_spider"
    
    custom_settings = {
        "USER_AGENT": (
            "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) "
            "AppleWebKit/537.36 (KHTML, like Gecko) "
            "Chrome/138.0.0.0 Mobile Safari/537.36"
        ),
        "LOG_ENABLED": DEBUG_MODE,
        "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "ROBOTSTXT_OBEY": False,
        "DOWNLOAD_DELAY": 0.8,
        "COOKIES_ENABLED": True,
        "COOKIES_DEBUG": DEBUG_MODE,
        "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
        "DOWNLOADER_CLIENT_TLS_CIPHERS": "DEFAULT:@SECLEVEL=1",
        "REDIRECT_ENABLED": True,
        "REDIRECT_MAX_TIMES": 2,
        "HTTPERROR_ALLOW_ALL": True,
    }

    @classmethod
    def from_crawler(cls, crawler, *args, **kwargs):
        spider = super().from_crawler(crawler, *args, **kwargs)
        crawler.signals.connect(spider._on_spider_idle, signal=signals.spider_idle)
        crawler.signals.connect(spider._on_closed, signal=signals.spider_closed)
        return spider

    def __init__(self, query="", ci_session="", rem_id="", part_name="", *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.query = str(query).strip()
        self.session = str(ci_session).strip() if ci_session else ""
        self.rem_id = str(rem_id).strip() if rem_id else ""
        self.part_name = str(part_name).strip() if part_name else ""
        self._emitted = False
        self._pending_s2 = False
        self._raw_responses = {}
        self._auth_completed = False
        
        # Debug init (only if DEBUG_MODE)
        if DEBUG_MODE:
            self._debug(f"INIT: query={self.query!r}, session_len={len(self.session)}, rem_len={len(self.rem_id)}")
            for host in ["etp.alatrade.kz", "alatrade.kz"]:
                try:
                    ip = socket.gethostbyname(host)
                    self._debug(f"DNS ✓ {host} → {ip}")
                except Exception as e:
                    self._debug(f"DNS ✗ {host} → {e}")

    def _debug(self, msg: str):
        """Write to stderr ONLY when DEBUG_MODE is enabled"""
        if DEBUG_MODE:
            sys.stderr.write(f"[DEBUG] {msg}\n")
            sys.stderr.flush()

    def _save_raw(self, step: str, content: str, headers: dict = None):
        """Save raw response to file (only in debug mode)"""
        if not DEBUG_MODE:
            return
        filename = LOG_DIR / f"{step}_{int(time.time()*1000)}.json"
        try:
            with open(filename, "w", encoding="utf-8") as f:
                json.dump({
                    "step": step, "timestamp": time.time(),
                    "headers": dict(headers) if headers else {},
                    "body_preview": content[:SLICE], "body_length": len(content)
                }, f, ensure_ascii=False, indent=2)
        except:
            pass

    def _emit_once(self, results, reason="success"):
        """Output JSON to stdout (clean, no extra output)"""
        if self._emitted:
            return
        self._emitted = True
        
        # Debug logging for empty results (stderr only)
        if not results and DEBUG_MODE:
            self._debug(f"EMIT: 0 results (reason: {reason})")
            for step, content in self._raw_responses.items():
                self._save_raw(step, content)
            diag = {"error": "no_results", "reason": reason, "query": self.query}
            sys.stderr.write(json.dumps(diag, ensure_ascii=False) + "\n")
            sys.stderr.flush()
        elif DEBUG_MODE:
            self._debug(f"EMIT: {len(results)} items")
        
        # ✅ CRITICAL: Output ONLY JSON to stdout, nothing else
        try:
            output = json.dumps(results, ensure_ascii=False)
            sys.stdout.write(output + "\n")  # Single newline, then flush
            sys.stdout.flush()
        except Exception as e:
            # Fallback: empty array (still clean stdout)
            sys.stdout.write("[]\n")
            sys.stdout.flush()
            # Error details go to stderr only if debug mode
            if DEBUG_MODE:
                sys.stderr.write(json.dumps({"error": "emit_failed", "details": str(e)}, ensure_ascii=False) + "\n")
                sys.stderr.flush()

    def _url(self, cache_bust=True):
        base = SEARCH_URL.rstrip("/")
        return f"{base}?_={random.random()}" if cache_bust else base

    def _headers(self):
        return {
            "Accept": "application/json, text/javascript, */*; q=0.01",
            "Accept-Language": "ru,en;q=0.9,kk;q=0.8,zh-CN;q=0.7",
            "Accept-Encoding": "gzip, deflate, br, zstd",
            "Origin": BASE_URL,
            "Referer": SEARCH_PAGE_URL,
            "User-Agent": self.settings.get("USER_AGENT"),
            "X-Requested-With": "XMLHttpRequest",
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "Sec-Ch-Ua": '"Chromium";v="142", "YaBrowser";v="25.12", "Not_A Brand";v="99"',
            "Sec-Ch-Ua-Mobile": "?1",
            "Sec-Ch-Ua-Platform": '"Android"',
            "Sec-Fetch-Dest": "empty",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Site": "same-origin",
            "Connection": "keep-alive",
        }

    def _form_s1(self, query):
        return {
            "QUERY": str(query).strip(), "QUERY_TYPE": "1", "QUERY_DATA": "S1",
            "QUERY_HYSTORY": str(query).strip(), "OPTRS": "true",
            "PKW": "", "LKW": "", "VIEW": "short", "GROUP": "0", "ZZSING": "S",
            "cashKey": "", "page": "1", "TTLLN": "0", "SRCNT": "0",
            "FORMAT": "json", "LANG": "ru",
        }

    def _form_s2(self, artid):
        return {
            "QUERY": str(artid).strip(), "QUERY_TYPE": "5", "QUERY_DATA": "S2",
            "QUERY_HYSTORY": "", "OPTRS": "true",
            "PKW": "", "LKW": "", "VIEW": "short", "GROUP": "0", "ZZSING": "S",
            "cashKey": "", "page": "1", "TTLLN": "0", "SRCNT": "0",
            "FORMAT": "json", "LANG": "ru",
        }

    def _seed_cookies(self):
        cookies = {"VKORG": "8800", "rPrice": "0", "_ym_isad": "2", "_enable-cookie": "111"}
        if self.session: cookies["ci_sessions"] = self.session
        if self.rem_id: cookies["REMMEID"] = self.rem_id
        return cookies

    def _flatten_tbl(self, tbl, step="unknown"):
        results = []
        src = tbl.get("SRCDATA") or []
        if DEBUG_MODE:
            self._debug(f"FLATTEN[{step}]: SRCDATA count={len(src)}")
        
        for row in src:
            if not isinstance(row, dict): continue
            for nb in (row.get("NAMES") or []):
                if not isinstance(nb, dict): continue
                for p in (nb.get("PARAMS") or []):
                    if not isinstance(p, dict): continue
                    item = {
                        "NAME": p.get("NAME"), "BRAND": p.get("BRAND"),
                        "IMAGES_FULL": [x.strip() for x in (p.get("IMAGES_FULL") or []) if x],
                        "PIN": p.get("PIN"), "RVALUE": p.get("RVALUE"),
                        "SNAME": p.get("SNAME"), "PRICER1": p.get("PRICER1"),
                        "VENSL": p.get("VENSL"), "DLVDT": p.get("DLVDT"),
                    }
                    if item.get("PIN") or item.get("NAME"):
                        results.append(item)
        if DEBUG_MODE:
            self._debug(f"FLATTEN[{step}]: Produced {len(results)} items")
        return results

    def _rank_by_part_name(self, results):
        if not self.part_name: return results
        scored = []
        for r in results:
            s = _score_name(self.part_name, r.get("NAME") or "")
            if s > 0:
                rr = dict(r); rr["__score"] = s; scored.append(rr)
        scored.sort(key=lambda x: x["__score"], reverse=True)
        return [{k: v for k, v in x.items() if k != "__score"} for x in scored]

    def _on_spider_idle(self):
        if self._pending_s2:
            if DEBUG_MODE:
                self._debug("IDLE: Waiting for S2 timer")
            raise DontCloseSpider
        
    def _on_closed(self, spider):
        if not self._emitted:
            if DEBUG_MODE:
                self._debug("CLOSED: Emitting empty [] as fallback")
            self._emit_once([], reason="spider_closed")

    def start_requests(self):
        if DEBUG_MODE:
            self._debug(f"STEP: S1 request to {self._url()}")
        
        yield scrapy.FormRequest(
            url=self._url(),
            cookies=self._seed_cookies(),
            headers=self._headers(),
            formdata=self._form_s1(self.query),
            callback=self.parse_first,
            errback=self._request_errback,
            dont_filter=True,
            meta={
                "cookiejar": 1,
                "dont_redirect": False,
                "handle_httpstatus_list": [200, 302, 400, 401, 403, 429, 500],
            },
        )

    def _request_errback(self, failure):
        if DEBUG_MODE:
            self._debug(f"ERRBACK: {failure.type.__name__}: {failure.value}")
        self._emit_once([], reason=f"request_error_{failure.type.__name__}")

    def _choose_artid(self, data):
        sdata = data.get("SDATA")
        if isinstance(sdata, list) and sdata and isinstance(sdata[0], dict):
            artid = sdata[0].get("ARTID")
            if artid: return artid
        tbl = data.get("TBL") or {}
        fd = tbl.get("FIRSTDATA") or []
        if isinstance(fd, list) and fd and isinstance(fd[0], dict):
            artid = fd[0].get("ARTID")
            if artid: return artid
        for row in (tbl.get("SRCDATA") or []):
            if isinstance(row, dict) and row.get("ARTID"):
                return row.get("ARTID")
        return None

    def _handle_auth_redirect(self, response, callback):
        """Handle redirect to /authorization/setVkorgInfo/"""
        location = response.headers.get("Location")
        if not location:
            if DEBUG_MODE:
                self._debug("302 redirect has no Location header")
            self._emit_once([], reason="redirect_no_location")
            return
        
        loc_str = location.decode() if isinstance(location, bytes) else location
        full_url = urljoin(response.url, loc_str)
        if DEBUG_MODE:
            self._debug(f"Auth redirect: visiting {full_url}")
        
        yield scrapy.Request(
            url=full_url,
            headers=self._headers(),
            callback=self._on_auth_redirect_complete,
            dont_filter=True,
            meta={
                "cookiejar": response.meta.get("cookiejar", 1),
                "_original_callback": callback,
                "_original_url": response.url,
            },
        )

    def _on_auth_redirect_complete(self, response):
        if DEBUG_MODE:
            self._debug(f"Auth redirect complete: status={response.status}")
        
        self._auth_completed = True
        
        original_callback = response.meta.get("_original_callback")
        original_url = response.meta.get("_original_url")
        
        if original_callback and original_url:
            if DEBUG_MODE:
                self._debug(f"Retrying original request to {original_url}")
            yield scrapy.FormRequest(
                url=original_url,
                headers=self._headers(),
                formdata=self._form_s1(self.query),
                callback=original_callback,
                dont_filter=True,
                meta={
                    "cookiejar": response.meta.get("cookiejar", 1),
                    "_auth_retry": True,
                },
            )
        else:
            self._emit_once([], reason="auth_redirect_failed")

    def parse_first(self, response):
        if DEBUG_MODE:
            self._debug(f"PARSE_S1: status={response.status}")
        
        # Handle 302 redirect to auth page
        if response.status == 302 and not response.meta.get("_auth_retry"):
            location = response.headers.get("Location")
            if location:
                loc_str = location.decode() if isinstance(location, bytes) else str(location)
                if DEBUG_MODE:
                    self._debug(f"PARSE_S1: 302 redirect to {loc_str}")
                
                if "/authorization/" in loc_str or "setVkorgInfo" in loc_str:
                    yield from self._handle_auth_redirect(response, self.parse_first)
                    return
                elif location:
                    yield scrapy.Request(
                        url=urljoin(response.url, loc_str),
                        headers=self._headers(),
                        callback=self.parse_first,
                        dont_filter=True,
                        meta={"cookiejar": response.meta.get("cookiejar", 1)},
                    )
                    return
        
        # Log cookies (debug only)
        if DEBUG_MODE:
            cookies = response.headers.getlist(b"Set-Cookie")
            if cookies:
                self._debug(f"PARSE_S1: Set-Cookie: {len(cookies)} headers")
        
        body = response.text
        if DEBUG_MODE:
            self._raw_responses["s1"] = body
            self._debug(f"PARSE_S1: body length={len(body)}, preview: {body[:SLICE]}")
        
        # Parse JSON
        try:
            res = json.loads(body.strip())
        except json.JSONDecodeError:
            import re
            match = re.search(r'\{[\s\S]*"status"[\s\S]*\}', body)
            if match:
                try:
                    res = json.loads(match.group(0))
                except:
                    self._emit_once([], reason="s1_json_parse_failed")
                    return
            else:
                self._emit_once([], reason="s1_json_parse_failed")
                return
        
        if res.get("status") is not True:
            if DEBUG_MODE:
                self._debug(f"PARSE_S1: server status={res.get('status')}")
            self._emit_once([], reason=f"s1_status_{res.get('status')}")
            return
        
        data = res.get("data") or {}
        sdata = data.get("SDATA")
        
        if isinstance(sdata, list) and len(sdata) > 0:
            if DEBUG_MODE:
                self._debug("PARSE_S1: SDATA list → direct results")
            tbl = data.get("TBL") or {}
            results = self._flatten_tbl(tbl, step="S1_direct")
            results = self._rank_by_part_name(results)
            self._emit_once(results, reason="s1_direct")
            return
        
        if DEBUG_MODE:
            self._debug("PARSE_S1: SDATA empty → need S2")
        artid = self._choose_artid(data)
        if not artid:
            self._emit_once([], reason="s1_no_artid")
            return
        
        self._pending_s2 = True
        def _fire_s2():
            self._pending_s2 = False
            self.crawler.engine.crawl(
                scrapy.FormRequest(
                    url=self._url(),
                    headers=self._headers(),
                    formdata=self._form_s2(artid),
                    callback=self.parse_second,
                    errback=self._request_errback,
                    dont_filter=True,
                    meta={"cookiejar": response.meta.get("cookiejar", 1), "handle_httpstatus_list": [200, 302, 400, 403]},
                )
            )
        reactor.callLater(1.5, _fire_s2)

    def parse_second(self, response):
        if DEBUG_MODE:
            self._debug(f"PARSE_S2: status={response.status}")
        
        if response.status == 302 and not response.meta.get("_auth_retry"):
            location = response.headers.get("Location")
            if location:
                loc_str = location.decode() if isinstance(location, bytes) else location
                if "/authorization/" in loc_str:
                    yield from self._handle_auth_redirect(response, self.parse_second)
                    return
                yield scrapy.Request(
                    url=urljoin(response.url, loc_str),
                    headers=self._headers(),
                    callback=self.parse_second,
                    dont_filter=True,
                    meta={"cookiejar": response.meta.get("cookiejar", 1)},
                )
                return
        
        body = response.text
        if DEBUG_MODE:
            self._raw_responses["s2"] = body
        
        try:
            res = json.loads(body.strip())
        except json.JSONDecodeError:
            self._emit_once([], reason="s2_json_parse_failed")
            return
        
        if res.get("status") is not True:
            self._emit_once([], reason=f"s2_status_{res.get('status')}")
            return
        
        data = res.get("data") or {}
        tbl = data.get("TBL") or {}
        results = self._flatten_tbl(tbl, step="S2")
        results = self._rank_by_part_name(results)
        if DEBUG_MODE:
            self._debug(f"PARSE_S2: Final {len(results)} results")
        self._emit_once(results, reason="s2_complete")


# -------- Runner --------
if __name__ == "__main__":
    query     = sys.argv[1] if len(sys.argv) > 1 else "45470-39345"
    ci_sess   = sys.argv[2] if len(sys.argv) > 2 else "j2gl2pvtlqjdhu9vsfki678tdr1tndqb"
    rem_id    = sys.argv[3] if len(sys.argv) > 3 else "6d21636e36ab07915feacdd3f60b676e"
    part_name = sys.argv[4] if len(sys.argv) > 4 else "Рулевой наконечник"
    
    if not query:
        # Error output to stderr only
        sys.stderr.write(json.dumps({"error": "missing_query"}, ensure_ascii=False) + "\n")
        sys.stderr.flush()
        # Clean empty result to stdout
        sys.stdout.write("[]\n")
        sys.stdout.flush()
        sys.exit(1)
    
    # === CRITICAL: Silence ALL logging in production mode ===
    if not DEBUG_MODE:
        # Disable Scrapy logging completely
        logging.getLogger("scrapy").setLevel(logging.CRITICAL)
        logging.getLogger("scrapy").propagate = False
        logging.getLogger("scrapy").disabled = True
        logging.getLogger("twisted").setLevel(logging.CRITICAL)
        logging.getLogger("asyncio").setLevel(logging.CRITICAL)
        logging.getLogger("urllib3").setLevel(logging.CRITICAL)
        logging.getLogger().setLevel(logging.CRITICAL)
        # Also disable Python warnings
        import warnings
        warnings.filterwarnings("ignore")

    process = CrawlerProcess({
        "TELNETCONSOLE_ENABLED": False,
        "LOG_ENABLED": DEBUG_MODE,
        "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
    })
    
    process.crawl(
        AlatradeSearchSpider,
        query=query, ci_session=ci_sess, rem_id=rem_id, part_name=part_name,
    )
    
    try:
        process.start()
    except Exception as e:
        # Production: clean empty output + error to stderr
        sys.stdout.write("[]\n")
        sys.stdout.flush()
        if DEBUG_MODE:
            sys.stderr.write(json.dumps({"error": "spider_crash", "details": str(e)}, ensure_ascii=False) + "\n")
        sys.stderr.flush()
        sys.exit(1)
    finally:
        # Ensure buffers are flushed
        sys.stdout.flush()
        sys.stderr.flush()