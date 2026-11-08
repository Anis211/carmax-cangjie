# rossko_auth_playwright_stable.py
import os, json, sys, time, random
from dotenv import load_dotenv
from playwright.sync_api import sync_playwright, TimeoutError as PlaywrightTimeout

load_dotenv(dotenv_path=".env.local")
EMAIL = os.getenv("ROSSKO_EMAIL", "").strip()
PASSWORD = os.getenv("ROSSKO_PASSWORD", "").strip()
DEBUG = os.getenv("ROSSKO_DEBUG", "0") == "1"
TIMEOUT_MS = 60000

def _log(msg):
    if DEBUG: print(f"[DEBUG] {msg}", file=sys.stderr, flush=True)

def _extract_auth_cookie(context):
    for cookie in context.cookies():
        if cookie["name"] == "auth":
            return cookie["value"]
    return None

def wait_for_page_stability(page, context, timeout=15):
    """Wait for page to stop navigating and protection cookies to be ready"""
    start = time.time()
    while time.time() - start < timeout:
        # Check if page is still loading
        if page.is_closed():
            return False
        try:
            # Wait for network to be idle (no requests for 500ms)
            page.wait_for_load_state("networkidle", timeout=5000)
        except:
            pass  # Continue anyway
        
        # Check for required protection cookies
        cookies = {c["name"] for c in context.cookies()}
        required = {"__hash_", "__js_p_"}
        if required.issubset(cookies):
            # Extra small delay to ensure JS fully initialized
            time.sleep(random.uniform(0.8, 1.5))
            return True
        time.sleep(0.5)
    return False

def main():
    if not EMAIL or not PASSWORD:
        print(json.dumps({"error": "Missing ROSSKO_EMAIL or ROSSKO_PASSWORD"}), file=sys.stderr, flush=True)
        sys.exit(1)

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=not DEBUG)
        context = browser.new_context(
            user_agent="Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Mobile Safari/537.36",
            viewport={"width": 360, "height": 640},
            locale="ru-RU",
            timezone_id="Europe/Moscow",
        )
        page = context.new_page()
        
        if DEBUG:
            page.on("request", lambda r: _log(f"→ {r.method} {r.url.split('?')[0]}"))
            page.on("response", lambda r: _log(f"← {r.status} {r.url.split('?')[0]}"))

        try:
            # === STEP 1: Load homepage and wait for full stability ===
            _log("Step 1: Loading homepage...")
            response = page.goto("https://ns.rossko.ru/", wait_until="commit", timeout=TIMEOUT_MS)
            
            if not response or response.status not in [200, 301, 302]:
                raise Exception(f"Homepage failed: {response.status if response else 'No response'}")
            
            # Wait for redirects to complete
            page.wait_for_url("https://ns.rossko.ru/*", timeout=TIMEOUT_MS)
            
            # Wait for page to fully stabilize (JS protections initialized)
            _log("Waiting for page stability and protection cookies...")
            if not wait_for_page_stability(page, context, timeout=20):
                _log("⚠️ Warning: Page may not be fully stable")
            
            _log(f"Cookies ready: {[c['name'] for c in context.cookies()]}")
            
            # === STEP 2: Submit auth using page.request (respects browser context) ===
            _log("Step 2: Submitting auth request...")
            
            # Use page.request which automatically includes context cookies
            auth_response = page.request.post(
                "https://ns.rossko.ru/utils/",
                form={
                    "auth[email]": EMAIL,
                    "auth[password]": PASSWORD,
                    "action": "auth",
                    "type": "header"
                },
                headers={
                    "Accept": "application/json, text/javascript, */*; q=0.01",
                    "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                    "X-Requested-With": "XMLHttpRequest",
                    "Origin": "https://ns.rossko.ru",
                    "Referer": "https://ns.rossko.ru/",
                },
                timeout=30000
            )
            
            _log(f"Auth response: status={auth_response.status}")

            # === STEP 2b: Validate the login ACTUALLY succeeded ===
            # ns.rossko.ru issues the `auth` cookie on the very first homepage
            # hit, before any login, and the login POST returns that SAME value
            # back unchanged -- it binds the existing session id to the account
            # server-side instead of minting a new token. So neither the cookie's
            # presence nor any part of its value ("G-", "u-", "C-" ... the first
            # character is random) says anything about being logged in.
            #
            # The only real proof is this response body. A successful login
            # returns {"err":false,"location":false,"user_id":<int>}; bad
            # credentials return {"err":true,"msg":"Неверный логин или пароль!"}.
            # Requiring a positive user_id is what stops the script from handing
            # back a guest session that later 401s on the OEM catalog
            # ("Для гостей метод запрещён") and looks like a catalog bug.
            try:
                auth_json = json.loads(auth_response.text())
            except Exception:
                auth_json = None

            if not isinstance(auth_json, dict):
                print(json.dumps({
                    "error": "Rossko login response unreadable",
                    "detail": "expected a JSON object from /utils/ action=auth",
                    "response_status": auth_response.status,
                    "response_preview": auth_response.text()[:300],
                }, ensure_ascii=False), file=sys.stderr, flush=True)
                sys.exit(1)

            if auth_json.get("err"):
                print(json.dumps({
                    "error": "Rossko login rejected",
                    "detail": auth_json.get("msg") or "invalid credentials",
                    "hint": "Check ROSSKO_EMAIL / ROSSKO_PASSWORD in .env.local",
                    "response_status": auth_response.status,
                }, ensure_ascii=False), file=sys.stderr, flush=True)
                sys.exit(1)

            user_id = auth_json.get("user_id")
            if not isinstance(user_id, int) or isinstance(user_id, bool) or user_id <= 0:
                print(json.dumps({
                    "error": "Rossko login not authenticated",
                    "detail": "login response carried no positive user_id",
                    "hint": "The session would be a guest session on the OEM catalog",
                    "response_status": auth_response.status,
                    "response_preview": auth_response.text()[:300],
                }, ensure_ascii=False), file=sys.stderr, flush=True)
                sys.exit(1)

            _log(f"Login confirmed for user_id={user_id}")

            # === STEP 3: Small delay for cookies to be processed ===
            time.sleep(0.5)

            # === STEP 4: Extract auth cookie ===
            auth_value = _extract_auth_cookie(context)
            
            if auth_value:
                _log("✅ Success: auth cookie extracted")
                print(json.dumps({"auth": auth_value}), flush=True)
                sys.exit(0)
            else:
                # Debug info
                body = auth_response.text()
                all_cookies = [c["name"] for c in context.cookies()]
                
                _log(f"❌ Auth cookie not found. Available: {all_cookies}")
                _log(f"Response preview: {body[:200].replace(chr(10), ' ')}")
                
                # Determine error type
                if "captcha" in body.lower():
                    detail = "Captcha required"
                elif "невер" in body.lower() or "invalid" in body.lower():
                    detail = "Invalid credentials"
                elif "<html" in body.lower() or "<!doctype" in body.lower():
                    detail = "Received HTML (blocked by protection)"
                else:
                    detail = "Unknown error"
                
                print(json.dumps({
                    "error": "Auth cookie not found",
                    "detail": detail,
                    "response_status": auth_response.status,
                    "response_preview": body[:300],
                    "available_cookies": all_cookies
                }), file=sys.stderr, flush=True)
                sys.exit(1)
                
        except PlaywrightTimeout as e:
            print(json.dumps({"error": "Timeout", "details": str(e)}), file=sys.stderr, flush=True)
            sys.exit(1)
        except Exception as e:
            import traceback
            tb = traceback.format_exc() if DEBUG else str(e)
            print(json.dumps({"error": type(e).__name__, "details": tb}), file=sys.stderr, flush=True)
            sys.exit(1)
        finally:
            browser.close()

if __name__ == "__main__":
    main()