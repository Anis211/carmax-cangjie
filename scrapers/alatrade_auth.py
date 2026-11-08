# === REACTOR SETUP (MUST BE FIRST - before any scrapy/twisted imports) ===
import sys
from twisted.internet import selectreactor
selectreactor.install()
# === END REACTOR SETUP ===

import os
import json
import base64
import time
import logging
import scrapy
import requests
from scrapy.crawler import CrawlerProcess
from http.cookies import SimpleCookie
from urllib.parse import urlparse
from email.utils import parsedate_to_datetime
from dotenv import load_dotenv
from twisted.internet import reactor

# --- Configuration ---
BASE_URL = "https://etp.alatrade.kz"
AUTH_URL = f"{BASE_URL}/authorization/auth/"
LOGIN_PAGE_URL = f"{BASE_URL}/"
CAPTCHA_IMAGE_URL = f"{BASE_URL}/captcha/getCaptcha/"
CONFIRM_CAPTCHA_URL = f"{BASE_URL}/captcha/confirmCaptcha/"
CREATE_TASK_URL = "https://api.anti-captcha.com/createTask"
GET_RESULT_URL = "https://api.anti-captcha.com/getTaskResult"

load_dotenv(dotenv_path=".env.local")

LOGIN = os.getenv("ALATRADE_LOGIN", "").strip()
PASSWORD = os.getenv("ALATRADE_PASSWORD", "").strip()
ANTICAPTCHA_API_KEY = os.getenv("ANTICAPTCHA_API_KEY", "").strip()
DEBUG_MODE = os.getenv("ALATRADE_DEBUG", "0") == "1"  # Default: OFF for production


def _log(msg: str):
    """Write to stderr only if DEBUG_MODE is enabled"""
    if DEBUG_MODE:
        sys.stderr.write(f"[DEBUG] {msg}\n")
        sys.stderr.flush()


class AlatradeAuthSpider(scrapy.Spider):
    name = "alatrade_auth_spider"

    custom_settings = {
        'LOG_ENABLED': DEBUG_MODE,
        'LOG_LEVEL': 'DEBUG' if DEBUG_MODE else 'CRITICAL',
        'USER_AGENT': ('Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) '
                       'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36'),
        'ROBOTSTXT_OBEY': False,
        'DOWNLOAD_DELAY': 1,
        'COOKIES_ENABLED': True,
        'COOKIES_DEBUG': DEBUG_MODE,
        'TELNETCONSOLE_ENABLED': False,
        'TWISTED_REACTOR': 'twisted.internet.selectreactor.SelectReactor',
    }

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._cookie_index = {}
        self._completed = False
        self._timeout_handle = None
        _log(f"Spider init: LOGIN={bool(LOGIN)}, PASSWORD={bool(PASSWORD)}, API_KEY={bool(ANTICAPTCHA_API_KEY)}")
        if not LOGIN or not PASSWORD:
            self._output_error_and_exit("Missing ALATRADE_LOGIN or ALATRADE_PASSWORD")
        if not ANTICAPTCHA_API_KEY:
            self._output_error_and_exit("Missing ANTICAPTCHA_API_KEY")

    def _output_success_and_exit(self, cookies_list: list):
        _log(f"SUCCESS: collected {len(cookies_list)} cookies")
        self._completed = True
        if self._timeout_handle:
            self._timeout_handle.cancel()
        try:
            sys.stdout.write(json.dumps(cookies_list, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        finally:
            os._exit(0)

    def _output_error_and_exit(self, message: str, details: dict = None):
        _log(f"ERROR: {message}")
        self._completed = True
        if self._timeout_handle:
            self._timeout_handle.cancel()
        error_payload = {
            "error": message,
            "details": details or {},
            "timestamp": time.time(),
            "python_pid": os.getpid()
        }
        try:
            sys.stderr.write(json.dumps(error_payload, ensure_ascii=False) + "\n")
            sys.stderr.flush()
        finally:
            os._exit(1)

    def _collect_cookies_from_response(self, response):
        set_cookie_headers = response.headers.getlist('Set-Cookie') or []
        for raw_header in set_cookie_headers:
            raw = raw_header.decode('utf-8') if isinstance(raw_header, (bytes, bytearray)) else str(raw_header)
            sc = SimpleCookie()
            try:
                sc.load(raw)
            except Exception:
                continue
            for name, morsel in sc.items():
                domain = morsel['domain'] or urlparse(response.url).hostname
                path = morsel['path'] or "/"
                expires_str = morsel['expires'] or None
                expires_epoch = None
                if expires_str:
                    try:
                        expires_epoch = int(parsedate_to_datetime(expires_str).timestamp())
                    except Exception:
                        pass
                max_age = None
                if morsel['max-age']:
                    try:
                        max_age = int(morsel['max-age'])
                    except Exception:
                        pass
                cookie_obj = {
                    "name": name, "value": morsel.value, "domain": domain, "path": path,
                    "expires": expires_str, "expires_epoch": expires_epoch, "max_age": max_age,
                    "secure": bool(morsel['secure']), "http_only": bool(morsel['httponly']),
                    "same_site": morsel['samesite'] or None,
                }
                self._cookie_index[(name, domain, path)] = cookie_obj

    def _gather_cookie_dict(self):
        return {c["name"]: c["value"] for c in self._cookie_index.values()}

    # === Scrapy 2.13+ compatibility: async start() method ===
    async def start(self):
        """Async alternative to start_requests for Scrapy 2.13+"""
        _log("start() called (async)")
        self._timeout_handle = reactor.callLater(90, self._handle_timeout)
        yield scrapy.Request(
            url=LOGIN_PAGE_URL,
            callback=self.parse_login_page,
            dont_filter=True,
            meta={'dont_redirect': True, 'handle_httpstatus_list': [301, 302, 403, 429]}
        )

    # === Keep start_requests() for backward compatibility ===
    def start_requests(self):
        _log("start_requests() called")
        self._timeout_handle = reactor.callLater(90, self._handle_timeout)
        yield scrapy.Request(
            url=LOGIN_PAGE_URL,
            callback=self.parse_login_page,
            dont_filter=True,
            meta={'dont_redirect': True, 'handle_httpstatus_list': [301, 302, 403, 429]}
        )

    def _handle_timeout(self):
        if not self._completed:
            _log("TIMEOUT: 90 seconds elapsed")
            self._output_error_and_exit("Spider timed out after 90 seconds", {
                "cookies_collected": len(self._cookie_index),
                "completed_flag": self._completed
            })

    def parse_login_page(self, response):
        _log(f"parse_login_page: status={response.status}")
        if response.status not in [200, 403, 429]:
            self._output_error_and_exit(f"Login page unexpected status: {response.status}", {
                "url": response.url,
                "body_preview": response.text[:200]
            })
            return
        if response.status in [403, 429]:
            self._output_error_and_exit(f"Login page blocked: {response.status}", {
                "url": response.url,
                "headers": {k: v.decode() if isinstance(v, bytes) else v for k, v in response.headers.items()}
            })
            return
        self._collect_cookies_from_response(response)
        _log(f"Cookies after login page: {len(self._cookie_index)}")
        yield self.make_auth_request("", "")

    def make_auth_request(self, captcha_code: str, captcha_hash: str):
        _log(f"make_auth_request: captcha_hash={'present' if captcha_hash else 'none'}")
        return scrapy.FormRequest(
            url=AUTH_URL,
            formdata={'LOGIN': LOGIN, 'PASSWORD': PASSWORD, 'REMEMBER': '0', 'CAPTCHA': captcha_code, 'KUNNR': '', 'CAPTCHA_HASH': captcha_hash},
            headers=self._get_headers(),
            callback=self.parse_auth,
            dont_filter=True,
            meta={'captcha_hash': captcha_hash, 'dont_redirect': True, 'handle_httpstatus_list': [400, 401, 403, 429]}
        )

    def _get_headers(self):
        return {
            "Accept": "application/json, text/javascript, */*; q=0.01",
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "Referer": LOGIN_PAGE_URL,
            "User-Agent": self.custom_settings['USER_AGENT'],
            "X-Requested-With": "XMLHttpRequest",
        }

    def parse_auth(self, response):
        _log(f"parse_auth: status={response.status}")
        if response.status not in [200, 400, 401]:
            self._output_error_and_exit(f"Auth request failed: {response.status}", {
                "url": response.url,
                "body_preview": response.text[:200]
            })
            return
        self._collect_cookies_from_response(response)
        try:
            data = json.loads(response.text)
        except json.JSONDecodeError as e:
            self._output_error_and_exit("Failed to parse auth response as JSON", {
                "error": str(e),
                "response_preview": response.text[:300]
            })
            return

        # Handle both dict and list responses
        if isinstance(data, list):
            _log(f"Auth response is a list")
            if len(data) >= 2 and isinstance(data[0], bool):
                status = data[0]
                payload = data[1] if len(data) > 1 else {}
            else:
                self._output_error_and_exit("Auth response is unexpected list format", {"data": data})
                return
        elif isinstance(data, dict):
            status = data.get("status")
            payload = data.get("data", {})
        else:
            self._output_error_and_exit("Auth response is neither dict nor list", {
                "type": type(data).__name__
            })
            return

        _log(f"Auth parsed: status={status}, has_captcha={bool(isinstance(payload, dict) and payload.get('captchaHash'))}")

        # SUCCESS - no captcha required
        if status is True:
            captcha_hash = payload.get("captchaHash") if isinstance(payload, dict) else None
            if not captcha_hash:
                cookies_list = list(self._cookie_index.values())
                if not cookies_list:
                    self._output_error_and_exit("Auth succeeded but no cookies collected")
                    return
                self._output_success_and_exit(cookies_list)
                return
            # Captcha required
            _log("Captcha required, fetching image")
            yield self.fetch_captcha_image(captcha_hash, self._gather_cookie_dict())
            return

        # FAILURE
        error_info = {"status": status}
        if isinstance(payload, dict):
            error_info["message"] = payload.get("message") or payload.get("error")
        self._output_error_and_exit("Auth failed", error_info)

    def fetch_captcha_image(self, captcha_hash: str, cookies: dict):
        return scrapy.FormRequest(
            url=CAPTCHA_IMAGE_URL,
            formdata={"captchaHash": captcha_hash},
            headers=self._get_headers(),
            cookies=cookies,
            callback=self.parse_captcha_image,
            meta={'captcha_hash': captcha_hash, 'login_cookies': cookies, 'dont_redirect': True},
            dont_filter=True
        )

    def parse_captcha_image(self, response):
        _log(f"parse_captcha_image: status={response.status}, body_len={len(response.body) if response.body else 0}")
        if response.status != 200 or not response.body:
            self._output_error_and_exit("Failed to fetch captcha image", {
                "status": response.status,
                "url": CAPTCHA_IMAGE_URL
            })
            return
        self._collect_cookies_from_response(response)
        captcha_hash = response.meta['captcha_hash']
        login_cookies = response.meta['login_cookies']
        b64_image = base64.b64encode(response.body).decode('utf-8')
        _log("Uploading captcha to Anti-Captcha")
        try:
            create_resp = requests.post(
                CREATE_TASK_URL,
                json={
                    "clientKey": ANTICAPTCHA_API_KEY,
                    "task": {
                        "type": "ImageToTextTask",
                        "body": b64_image,
                        "phrase": False, "case": False, "numeric": False, "math": False,
                        "minLength": 4, "maxLength": 8
                    }
                },
                timeout=15
            )
            create_resp.raise_for_status()
            create_data = create_resp.json()
        except Exception as e:
            self._output_error_and_exit("Anti-Captcha createTask request failed", {"error": str(e)})
            return
        if create_data.get('errorId') != 0:
            self._output_error_and_exit("Anti-Captcha returned error", {
                "errorId": create_data.get('errorId'),
                "description": create_data.get('errorDescription')
            })
            return
        task_id = create_data.get('taskId')
        if not task_id:
            self._output_error_and_exit("Anti-Captcha response missing taskId")
            return
        _log(f"Anti-Captcha task created: {task_id}")
        poll_start = time.time()
        while time.time() - poll_start < 45:
            time.sleep(1.5)
            try:
                result_resp = requests.post(
                    GET_RESULT_URL,
                    json={"clientKey": ANTICAPTCHA_API_KEY, "taskId": task_id},
                    timeout=10
                )
                result_resp.raise_for_status()
                result_data = result_resp.json()
            except Exception:
                continue
            if result_data.get('status') == 'ready':
                captcha_text = result_data.get('solution', {}).get('text', '').strip()
                if not captcha_text:
                    self._output_error_and_exit("Anti-Captcha returned empty solution")
                    return
                _log(f"Captcha solved")
                yield self.confirm_captcha(captcha_hash, captcha_text, login_cookies)
                return
            if result_data.get('errorId', 0) != 0:
                self._output_error_and_exit("Anti-Captcha poll error", {
                    "errorId": result_data.get('errorId')
                })
                return
            if result_data.get('status') == 'processing':
                continue
            self._output_error_and_exit("Anti-Captcha unknown status", {"status": result_data.get('status')})
            return
        self._output_error_and_exit("Anti-Captcha solution timed out", {"task_id": task_id})

    def confirm_captcha(self, captcha_hash: str, captcha_value: str, cookies: dict):
        _log("confirm_captcha called")
        return scrapy.FormRequest(
            url=CONFIRM_CAPTCHA_URL,
            formdata={'captchaHash': captcha_hash, 'captchaValue': captcha_value, 'login': LOGIN, 'FORMAT': 'json', 'LANG': 'ru'},
            headers=self._get_headers(),
            cookies=cookies,
            callback=self.after_captcha_confirm,
            meta={'login_cookies': cookies, 'captcha_hash': captcha_hash, 'dont_redirect': True},
            dont_filter=True
        )

    def after_captcha_confirm(self, response):
        _log(f"after_captcha_confirm: status={response.status}")
        if response.status != 200:
            self._output_error_and_exit(f"Captcha confirm failed: {response.status}", {
                "url": CONFIRM_CAPTCHA_URL
            })
            return
        self._collect_cookies_from_response(response)
        try:
            data = json.loads(response.text)
        except json.JSONDecodeError as e:
            self._output_error_and_exit("Failed to parse captcha confirm response", {"error": str(e)})
            return
        if data.get("status") is not True:
            self._output_error_and_exit("Captcha confirmation failed", {"status": data.get("status")})
            return
        captcha_hash = response.meta['captcha_hash']
        _log("Captcha confirmed, submitting final auth")
        yield scrapy.FormRequest(
            url=AUTH_URL,
            formdata={'LOGIN': LOGIN, 'PASSWORD': PASSWORD, 'REMEMBER': '0', 'KUNNR': '', 'CAPTCHA': '', 'CAPTCHA_HASH': captcha_hash},
            headers=self._get_headers(),
            cookies=response.meta.get('login_cookies', {}),
            callback=self.parse_final_auth,
            dont_filter=True,
            meta={'dont_redirect': True}
        )

    def parse_final_auth(self, response):
        _log(f"parse_final_auth: status={response.status}")
        if response.status != 200:
            self._output_error_and_exit(f"Final auth failed: {response.status}", {
                "url": AUTH_URL
            })
            return
        self._collect_cookies_from_response(response)
        try:
            data = json.loads(response.text)
        except json.JSONDecodeError as e:
            self._output_error_and_exit("Failed to parse final auth response", {"error": str(e)})
            return
        if data.get("status") is True:
            cookies_list = list(self._cookie_index.values())
            if not cookies_list:
                self._output_error_and_exit("Final auth succeeded but no cookies collected")
                return
            self._output_success_and_exit(cookies_list)
        else:
            self._output_error_and_exit("Final auth failed", {"status": data.get("status")})

    def closed(self, reason):
        """Fallback: if spider closes without outputting anything"""
        _log(f"Spider closed: reason={reason}, completed={self._completed}")
        if not self._completed:
            self._output_error_and_exit("Spider closed without completing", {
                "reason": reason,
                "cookies_collected": len(self._cookie_index)
            })


# --- Entry Point ---
if __name__ == "__main__":
    _log("=== SCRIPT STARTED ===")
    
    # Silence all logs in production mode
    if not DEBUG_MODE:
        logging.getLogger("scrapy").setLevel(logging.CRITICAL)
        logging.getLogger("twisted").setLevel(logging.CRITICAL)
        logging.getLogger("asyncio").setLevel(logging.CRITICAL)
        logging.getLogger().setLevel(logging.CRITICAL)

    process = CrawlerProcess({
        'LOG_ENABLED': DEBUG_MODE,
        'LOG_LEVEL': 'DEBUG' if DEBUG_MODE else 'CRITICAL',
        'TELNETCONSOLE_ENABLED': False,
        'TWISTED_REACTOR': 'twisted.internet.selectreactor.SelectReactor',
    })
    _log("Starting CrawlerProcess...")
    process.crawl(AlatradeAuthSpider)
    try:
        process.start()
    except Exception as e:
        _log(f"CrawlerProcess exception: {e}")
        sys.stderr.write(json.dumps({"error": "CrawlerProcess failed", "details": str(e)}, ensure_ascii=False) + "\n")
        sys.stderr.flush()
        os._exit(1)
    
    # Fallback exit
    if not hasattr(sys, '_completed') or not globals().get('_completed', False):
        _log("Process ended without completion")
        sys.stderr.write(json.dumps({"error": "Spider ended without output"}, ensure_ascii=False) + "\n")
        sys.stderr.flush()
    os._exit(0)