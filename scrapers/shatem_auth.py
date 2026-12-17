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

import os
import re
import json
import time
import logging
from http.cookies import SimpleCookie
from urllib.parse import urlparse
from email.utils import parsedate_to_datetime
from dotenv import load_dotenv

import scrapy
from scrapy.crawler import CrawlerProcess
from scrapy import signals
from scrapy.exceptions import CloseSpider

# --- Configuration (NO TRAILING SPACES) ---
BASE_URL = "https://shate-m.kz"
LOGIN_PAGE_URL = f"{BASE_URL}/"
AUTH_URL = f"{BASE_URL}/api/auth/Login"

# Relative to this file, not the cwd: the bridge may spawn us from python/.
load_dotenv(dotenv_path=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".env.local"))
LOGIN = os.getenv("SHATEM_LOGIN", "").strip()
PASSWORD = os.getenv("SHATEM_PASSWORD", "").strip()
REMEMBER = os.getenv("SHATEM_REMEMBER", "false").strip()
DEBUG_MODE = os.getenv("SHATEM_DEBUG", "0") == "1"  # ← Toggle debug output

# Seconds per request. A reachable shate-m.kz answers in well under a second
# from KZ; an unreachable one never completes the TCP handshake, so waiting
# longer only delays the error the catalog shows.
CONNECT_TIMEOUT_S = 10
UNREACHABLE_ERRORS = {
    "TimeoutError", "TCPTimedOutError", "ConnectError", "ConnectionRefusedError",
    "DNSLookupError", "NoRouteError", "ResponseNeverReceived", "TunnelError",
}


def _route():
    """How requests to shate-m.kz leave this machine, for the error message."""
    from urllib.request import getproxies, proxy_bypass
    if proxy_bypass("shate-m.kz"):
        return "direct"
    proxy = getproxies().get("https")
    return "proxy " + proxy.split("@")[-1] if proxy else "direct"


def _verification_token(html: str) -> str:
    """The ASP.NET antiforgery token the login form carries, if any."""
    match = re.search(r'name="__RequestVerificationToken"[^>]*value="([^"]+)"', html or "")
    return match.group(1) if match else ""


def _debug(msg: str):
    """Write to stderr only when DEBUG_MODE is enabled"""
    if DEBUG_MODE:
        sys.stderr.write(f"[DEBUG] {msg}\n")
        sys.stderr.flush()


class ShateAuthSpider(scrapy.Spider):
    name = "shate_auth_spider"

    custom_settings = {
        "LOG_ENABLED": DEBUG_MODE,
        "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "USER_AGENT": (
            'Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) '
            'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36'
        ),
        "ROBOTSTXT_OBEY": False,
        "DOWNLOAD_DELAY": 0.5,
        "COOKIES_ENABLED": True,
        "COOKIES_DEBUG": DEBUG_MODE,
        "TELNETCONSOLE_ENABLED": False,
        "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
        "DOWNLOADER_CLIENT_TLS_CIPHERS": "DEFAULT:@SECLEVEL=1",
        "REDIRECT_ENABLED": True,
        "REDIRECT_MAX_TIMES": 2,
        "HTTPERROR_ALLOW_ALL": True,
        # Node's bridge (shatem_auth.js) already retries with a fresh process and kills
        # us at 30s. Scrapy's own 2 retries pushed an unreachable host past that watchdog,
        # so the real error (request_failed) was never printed. Keep GET+POST < 30s.
        "RETRY_ENABLED": False,
    }

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._cookie_index = {}
        self._completed = False
        self._raw_responses = {}
        
        # Validate credentials upfront
        if not LOGIN or not PASSWORD:
            self._output_error_and_exit("missing_credentials", {"field": "SHATEM_LOGIN or SHATEM_PASSWORD"})
        
        if DEBUG_MODE:
            _debug(f"INIT: login={LOGIN[:10]}..., password_len={len(PASSWORD)}, remember={REMEMBER}")
            # DNS debug
            for host in ["shate-m.kz"]:
                try:
                    ip = socket.gethostbyname(host)
                    _debug(f"DNS ✓ {host} → {ip}")
                except Exception as e:
                    _debug(f"DNS ✗ {host} → {e}")

    @classmethod
    def from_crawler(cls, crawler, *args, **kwargs):
        spider = super().from_crawler(crawler, *args, **kwargs)
        crawler.signals.connect(spider._on_spider_closed, signal=signals.spider_closed)
        return spider

    # ---- Output helpers ----
    def _output_success_and_exit(self, cookies_list: list):
        """Output JSON to stdout and exit cleanly"""
        self._completed = True
        if DEBUG_MODE:
            _debug(f"SUCCESS: collected {len(cookies_list)} cookies")
        try:
            sys.stdout.write(json.dumps(cookies_list, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        finally:
            os._exit(0)

    def _output_error_and_exit(self, error_code: str, details: dict = None, retryable=None, message=None):
        """Output structured error to stderr and exit"""
        self._completed = True
        if DEBUG_MODE:
            _debug(f"ERROR: {error_code}")
        details = details or {}
        if retryable is None:
            retryable = bool(details.get("retryable", False))
        error_payload = {
            "error": error_code,
            "message": message or details.get("message") or error_code,
            "retryable": retryable,
            "details": details,
            "timestamp": time.time(),
            "pid": os.getpid()
        }
        try:
            sys.stderr.write(json.dumps(error_payload, ensure_ascii=False) + "\n")
            sys.stderr.flush()
        finally:
            os._exit(1)

    # ---- Cookie store ----
    def _collect_cookies_from_response(self, response):
        set_cookie_headers = response.headers.getlist("Set-Cookie") or []
        if DEBUG_MODE and set_cookie_headers:
            _debug(f"Set-Cookie headers: {len(set_cookie_headers)}")
        
        for raw_header in set_cookie_headers:
            try:
                raw = raw_header.decode("utf-8") if isinstance(raw_header, (bytes, bytearray)) else str(raw_header)
                sc = SimpleCookie()
                sc.load(raw)
                
                for name, morsel in sc.items():
                    domain = morsel["domain"] or urlparse(response.url).hostname
                    path = morsel["path"] or "/"
                    
                    expires_str = morsel["expires"] or None
                    expires_epoch = None
                    if expires_str:
                        try:
                            expires_epoch = int(parsedate_to_datetime(expires_str).timestamp())
                        except Exception:
                            pass
                    
                    max_age = None
                    if morsel["max-age"]:
                        try:
                            max_age = int(morsel["max-age"])
                        except Exception:
                            pass
                    
                    same_site = None
                    if morsel["samesite"]:
                        same_site = str(morsel["samesite"]).lower()
                    
                    cookie_obj = {
                        "name": name,
                        "value": morsel.value,
                        "domain": domain,
                        "path": path,
                        "expires": expires_str,
                        "expires_epoch": expires_epoch,
                        "max_age": max_age,
                        "secure": bool(morsel["secure"]),
                        "http_only": bool(morsel["httponly"]),
                        "same_site": same_site,
                    }
                    self._cookie_index[(name, domain, path)] = cookie_obj
            except Exception as e:
                if DEBUG_MODE:
                    _debug(f"Cookie parse error: {e}")
                continue

    def _validate_cookies(self, cookies_list: list) -> bool:
        """Ensure we have usable auth cookies"""
        if not cookies_list:
            return False
        # Check for common auth cookie names (adjust based on actual site)
        auth_cookies = [c for c in cookies_list if c["name"].lower() in {
            ".aspnet.core.authentication", "auth", "token", "session", 
            ".AspNetCore.Antiforgery", "X-Access-Token", "X-Refresh-Token"
        }]
        return len(auth_cookies) > 0 or len(cookies_list) >= 2  # At least 2 cookies = likely valid

    # ---- Request flow ----
    def start_requests(self):
        _debug(f"STEP: Requesting login page {LOGIN_PAGE_URL}")
        
        yield scrapy.Request(
            url=LOGIN_PAGE_URL,
            headers=self._common_headers(),
            callback=self.parse_login_page,
            errback=self._request_errback,
            dont_filter=True,
            meta={
                "dont_redirect": False,
                "handle_httpstatus_list": [200, 302, 400, 401, 403, 429, 500],
                "download_timeout": CONNECT_TIMEOUT_S,
            },
        )

    def _request_errback(self, failure):
        error_type = failure.type.__name__
        _debug(f"ERRBACK: {error_type}: {failure.value}")
        # A connect timeout / refused / DNS failure is the network, not the
        # site: shate-m.kz accepts TCP only from KZ/RU addresses (check-host
        # 2026-12-13: kz1, ru1 connect; de1, us1 time out). Retrying from the
        # same route cannot help, so say so once and fast.
        if error_type in UNREACHABLE_ERRORS:
            self._output_error_and_exit("shatem_unreachable", {
                "error_type": error_type,
                "route": _route(),
                "hint": "shate-m.kz only accepts connections from KZ/RU IPs; set SHATEM_PROXY_URL to a KZ/RU http proxy",
            }, retryable=False, message=f"shate-m.kz is not reachable from this network ({error_type} via {_route()})")
            return
        self._output_error_and_exit("request_failed", {
            "error_type": error_type,
        }, retryable=True, message=f"shate-m.kz request failed: {error_type}")

    def parse_login_page(self, response):
        _debug(f"PARSE_LOGIN: status={response.status}")
        
        # Handle redirects
        if response.status == 302:
            location = response.headers.get("Location")
            if location:
                loc_str = location.decode() if isinstance(location, bytes) else location
                _debug(f"PARSE_LOGIN: 302 redirect to {loc_str}")
                yield scrapy.Request(
                    url=response.urljoin(loc_str),
                    headers=self._common_headers(),
                    callback=self.parse_login_page,
                    dont_filter=True,
                    meta={"cookiejar": 1},
                )
                return
        
        if response.status not in [200, 403]:
            _debug(f"PARSE_LOGIN: unexpected status {response.status}")
            self._output_error_and_exit("login_page_failed", {
                "status": response.status,
                "retryable": response.status >= 500
            })
            return
        
        # Save raw response for debugging
        if DEBUG_MODE:
            self._raw_responses["login_page"] = response.text[:2000]
            cookies = response.headers.getlist(b"Set-Cookie")
            if cookies:
                _debug(f"PARSE_LOGIN: Set-Cookie: {len(cookies)} headers")
        
        self._collect_cookies_from_response(response)
        self._verification_token = _verification_token(response.text)

        # Prepare auth request. The login form on the June 2026 page (web
        # archive; the live site is not reachable from here to re-check) names
        # the field `userName` and carries an ASP.NET antiforgery token; the old
        # `login` field is sent too until a live capture says which one wins.
        form_data = {
            "login": LOGIN,
            "userName": LOGIN,
            "password": PASSWORD,
            "rememberMe": REMEMBER.lower() == "true",  # Convert to boolean if needed
        }
        if self._verification_token:
            form_data["__RequestVerificationToken"] = self._verification_token
        
        _debug(f"STEP: Submitting auth to {AUTH_URL}")
        yield scrapy.FormRequest(
            url=AUTH_URL,
            formdata={k: str(v).lower() if isinstance(v, bool) else str(v) for k, v in form_data.items()},
            method="POST",
            headers=self._auth_headers(),
            callback=self.parse_auth,
            errback=self._request_errback,
            dont_filter=True,
            meta={
                "dont_redirect": False,
                "handle_httpstatus_list": [200, 302, 400, 401, 403, 429, 500],
                "download_timeout": CONNECT_TIMEOUT_S,
            },
        )

    def parse_auth(self, response):
        _debug(f"PARSE_AUTH: status={response.status}")
        
        # Handle redirects
        if response.status == 302:
            location = response.headers.get("Location")
            if location:
                loc_str = location.decode() if isinstance(location, bytes) else location
                _debug(f"PARSE_AUTH: 302 redirect to {loc_str}")
                yield scrapy.Request(
                    url=response.urljoin(loc_str),
                    headers=self._common_headers(),
                    callback=self.parse_auth,
                    dont_filter=True,
                    meta={"cookiejar": 1},
                )
                return
        
        if response.status not in [200, 400, 401]:
            _debug(f"PARSE_AUTH: unexpected status {response.status}")
            self._output_error_and_exit("auth_request_failed", {
                "status": response.status,
                "retryable": response.status >= 500
            })
            return
        
        # Save raw response
        if DEBUG_MODE:
            self._raw_responses["auth"] = response.text[:2000]
            _debug(f"PARSE_AUTH: body preview: {response.text[:500]}")
        
        self._collect_cookies_from_response(response)
        
        # Parse JSON response
        try:
            data = json.loads(response.text.strip())
        except json.JSONDecodeError as e:
            _debug(f"PARSE_AUTH: JSON decode failed: {e}")
            # Try to extract JSON from HTML error page
            import re
            match = re.search(r'\{[\s\S]*\}', response.text)
            if match:
                try:
                    data = json.loads(match.group(0))
                except:
                    self._output_error_and_exit("auth_json_parse_failed", {
                        "preview": response.text[:300],
                        "retryable": False
                    })
                    return
            else:
                self._output_error_and_exit("auth_json_parse_failed", {
                    "preview": response.text[:300],
                    "retryable": False
                })
                return
        
        _debug(f"PARSE_AUTH: response keys={list(data.keys()) if isinstance(data, dict) else type(data)}")
        
        # Check for success (adjust field names based on actual API)
        success = (
            data.get("success") is True or
            data.get("status") is True or
            data.get("authenticated") is True or
            (isinstance(data, dict) and "token" in data) or
            (isinstance(data, dict) and "accessToken" in data)
        )
        
        if success:
            cookies_list = list(self._cookie_index.values())
            if self._validate_cookies(cookies_list):
                self._output_success_and_exit(cookies_list)
            else:
                _debug(f"PARSE_AUTH: auth succeeded but cookies look invalid: {[c['name'] for c in cookies_list]}")
                self._output_error_and_exit("auth_success_invalid_cookies", {
                    "collected": len(cookies_list),
                    "names": [c["name"] for c in cookies_list],
                    "retryable": True
                })
            return
        
        # Auth failed - extract error message
        error_msg = None
        if isinstance(data, dict):
            error_msg = (
                data.get("message") or 
                data.get("error") or 
                data.get("errorMessage") or
                data.get("errors")
            )
            if isinstance(error_msg, list):
                error_msg = "; ".join(str(m) for m in error_msg)
        
        _debug(f"PARSE_AUTH: auth failed - {error_msg or 'unknown reason'}")
        self._output_error_and_exit("auth_failed", {
            "message": str(error_msg) if error_msg else None,
            "response": data if DEBUG_MODE else None,
            "retryable": "temporary" in str(error_msg).lower() if error_msg else False
        })

    # ---- Headers ----
    def _common_headers(self):
        return {
            "Accept": "*/*",
            "Accept-Language": "ru,en;q=0.9,kk;q=0.8",
            "Accept-Encoding": "gzip, deflate, br, zstd",
            "Origin": BASE_URL,  # ✅ No trailing spaces
            "Referer": LOGIN_PAGE_URL,  # ✅ Clean
            "User-Agent": self.custom_settings["USER_AGENT"],
            "sec-ch-ua": '"Chromium";v="142", "YaBrowser";v="25.12", "Not_A Brand";v="99"',
            "sec-ch-ua-mobile": "?1",
            "sec-ch-ua-platform": '"Android"',
            "Connection": "keep-alive",
        }

    def _auth_headers(self):
        headers = self._common_headers()
        headers.update({
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "X-Requested-With": "XMLHttpRequest",
        })
        token = getattr(self, "_verification_token", "")
        if token:
            headers["RequestVerificationToken"] = token
        return headers

    # ---- Cleanup ----
    def _on_spider_closed(self, spider, reason):
        """Fallback: emit empty array if spider closed without output"""
        if not self._completed:
            _debug(f"SPIDER_CLOSED: reason={reason}, emitting empty []")
            try:
                sys.stdout.write("[]\n")
                sys.stdout.flush()
            except:
                pass


# -------- Runner --------
if __name__ == "__main__":
    # Silence ALL logging in production mode
    if not DEBUG_MODE:
        logging.getLogger("scrapy").setLevel(logging.CRITICAL)
        logging.getLogger("scrapy").propagate = False
        logging.getLogger("scrapy").disabled = True
        logging.getLogger("twisted").setLevel(logging.CRITICAL)
        logging.getLogger("asyncio").setLevel(logging.CRITICAL)
        logging.getLogger("urllib3").setLevel(logging.CRITICAL)
        logging.getLogger().setLevel(logging.CRITICAL)
        import warnings
        warnings.filterwarnings("ignore")

    process = CrawlerProcess({
        "LOG_ENABLED": DEBUG_MODE,
        "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "TELNETCONSOLE_ENABLED": False,
        "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
    })
    
    _debug("Starting CrawlerProcess...")
    process.crawl(ShateAuthSpider)
    
    try:
        process.start()
    except Exception as e:
        _debug(f"CrawlerProcess exception: {e}")
        sys.stderr.write(json.dumps({"error": "crawler_crash", "details": str(e)}, ensure_ascii=False) + "\n")
        sys.stderr.flush()
        sys.stdout.write("[]\n")
        sys.stdout.flush()
        os._exit(1)
    finally:
        sys.stdout.flush()
        sys.stderr.flush()