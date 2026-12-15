# === REACTOR + DNS FIX (MUST BE FIRST) ===
import sys, socket, json, time, logging, os
socket.setdefaulttimeout(10)
_original = socket.getaddrinfo
socket.getaddrinfo = lambda *a, **k: [r for r in _original(*a, **k) if r[0] == socket.AF_INET] or _original(*a, **k)
from twisted.internet import selectreactor; selectreactor.install()
# === END SETUP ===

import scrapy
from scrapy.crawler import CrawlerProcess
from scrapy import signals
from scrapy.exceptions import DontCloseSpider

BASE_URL = "https://shate-m.kz"
API_BASE = f"{BASE_URL}/api/searchPart"
MEDIA_BASE = f"{BASE_URL}/media/api/Media"
DEBUG_MODE = os.getenv("SHATEM_DEBUG", "0") == "1"

def _debug(msg: str):
    if DEBUG_MODE:
        sys.stderr.write(f"[DEBUG] {msg}\n")
        sys.stderr.flush()

class ShateAnalogsSpider(scrapy.Spider):
    name = "shate_analogs_spider"
    
    custom_settings = {
        "LOG_ENABLED": DEBUG_MODE, "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "USER_AGENT": "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36",
        "ROBOTSTXT_OBEY": False, "DOWNLOAD_DELAY": 0.0,
        "HTTPERROR_ALLOWED_CODES": [400, 401, 403, 404, 500],
        "RETRY_ENABLED": True, "RETRY_TIMES": 1, "COOKIES_ENABLED": False,
        "CONCURRENT_REQUESTS": 32, "CONCURRENT_REQUESTS_PER_DOMAIN": 16,
        "REACTOR_THREADPOOL_MAXSIZE": 40,
        "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
        "DOWNLOADER_CLIENT_TLS_CIPHERS": "DEFAULT:@SECLEVEL=1",
    }

    @classmethod
    def from_crawler(cls, crawler, *args, **kwargs):
        spider = super().from_crawler(crawler, *args, **kwargs)
        crawler.signals.connect(spider._on_spider_idle, signal=signals.spider_idle)
        return spider

    def __init__(self, part_id="", agreement="", antiforgery="", x_access_token="", x_refresh_token="", part_article="", part_brand="", *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.part_id = part_id.strip() if part_id else ""
        self.agreement = agreement.strip() if agreement else ""
        self.antiforgery = antiforgery.strip() if antiforgery else ""
        self.x_access_token = x_access_token.strip() if x_access_token else ""
        self.x_refresh_token = x_refresh_token.strip() if x_refresh_token else ""
        self.part_article = part_article.strip() if part_article else ""
        self.part_brand = part_brand.strip() if part_brand else ""
        self._pending = 0
        self._prevent_idle = False
        self._emitted = False
        self._store = {"original_prices": None, "analogs_prices": None}
        self._media_buckets = {}
        if DEBUG_MODE:
            _debug(f"INIT: part_id={self.part_id}, agreement={self.agreement}, article={self.part_article}, brand={self.part_brand}")

    def _cookie_header(self) -> str:
        parts = [f".AspNetCore.Antiforgery.VyLW6ORzMgk={self.antiforgery}", "CurrentCulture=ru",
                 f"X-Access-Token={self.x_access_token}", f"X-Refresh-Token={self.x_refresh_token}"]
        return "; ".join([p for p in parts if p.split("=", 1)[-1]])

    def _auth_headers(self):
        headers = {"Accept": "application/json, text/plain, */*", "Content-Type": "application/json; charset=utf-8",
                   "Origin": BASE_URL, "Referer": f"{BASE_URL}/", "Accept-Language": "ru,en-US;q=0.7,en;q=0.6",
                   "User-Agent": self.settings.get("USER_AGENT"), "Cookie": self._cookie_header()}
        if self.x_access_token:
            headers["Authorization"] = f"Bearer {self.x_access_token}"
        return headers

    def _on_spider_idle(self):
        if self._prevent_idle:
            raise DontCloseSpider

    # ✅ FIXED: Use start_requests() instead of async def start()
    def start_requests(self):
        if not self.part_id or not self.agreement:
            self._emit({"error": "Missing part_id or agreement"})
            return
        payload = json.dumps({"agreement": self.agreement, "partId": int(self.part_id)}).encode("utf-8")
        headers = self._auth_headers()
        
        # Fetch originals
        req_orig = scrapy.Request(url=f"{API_BASE}/GetOriginalsInternalPrices", method="POST", headers=headers, body=payload,
            callback=self.parse_originals, errback=self.on_error, dont_filter=True,
            meta={"_t0": time.monotonic(), "_step": "originals", "handle_httpstatus_all": True})
        # Fetch analogs
        req_analog = scrapy.Request(url=f"{API_BASE}/GetAnalogsInternalPrices", method="POST", headers=headers, body=payload,
            callback=self.parse_analogs, errback=self.on_error, dont_filter=True,
            meta={"_t0": time.monotonic(), "_step": "analogs", "handle_httpstatus_all": True})
        # Fetch media for selected part
        info_body = json.dumps({"number": self.part_article, "tradeMark": self.part_brand}).encode("utf-8")
        req_media = scrapy.Request(url=f"{MEDIA_BASE}/info", method="POST", headers=headers, body=info_body,
            callback=self.parse_media_info, errback=self.on_error, dont_filter=True,
            meta={"_t0": time.monotonic(), "_step": "media_info", "handle_httpstatus_all": True,
                  "is_analog": False, "article": self.part_article, "brand": self.part_brand,
                  "name": "", "key": f"{self.part_article}||{self.part_brand}"})
        
        self._pending = 3
        self._prevent_idle = True
        _debug(f"PENDING: Set to {self._pending}")
        
        # Yield all requests (Scrapy will process them)
        yield req_orig
        yield req_analog
        yield req_media

    def parse_originals(self, response):
        dur = time.monotonic() - response.meta.get("_t0", time.monotonic())
        _debug(f"ORIGINALS: status={response.status} time={dur:.3f}s")
        if response.status in (401, 403):
            self._store["original_prices"] = {"error": f"Auth required ({response.status})"}
        else:
            try:
                self._store["original_prices"] = json.loads(response.text)
            except Exception as e:
                _debug(f"ORIGINALS: JSON decode failed: {e}")
                self._store["original_prices"] = {"error": f"JSON decode failed: {e}"}
        self._pending -= 1
        _debug(f"PENDING: -1 after originals → {self._pending}")
        self._finish_if_ready()

    def parse_analogs(self, response):
        dur = time.monotonic() - response.meta.get("_t0", time.monotonic())
        _debug(f"ANALOGS: status={response.status} time={dur:.3f}s")
        if response.status in (401, 403):
            _debug(f"ANALOGS: Auth error {response.status}")
            self._store["analogs_prices"] = {"error": f"Auth required ({response.status})"}
        else:
            try:
                data = json.loads(response.text)
                _debug(f"ANALOGS: parsed, type={type(data).__name__}, len={len(data) if isinstance(data, (list, dict)) else 'N/A'}")
                if isinstance(data, list) and len(data) == 0:
                    _debug(f"⚠️ EMPTY ANALOGS: partId={self.part_id}, agreement={self.agreement}")
                self._store["analogs_prices"] = data
            except Exception as e:
                _debug(f"ANALOGS: JSON decode failed: {e}")
                self._store["analogs_prices"] = {"error": f"JSON decode failed: {e}"}
        
        # Schedule media for each analog
        try:
            analog_entries = self._store["analogs_prices"] if isinstance(self._store["analogs_prices"], list) else []
            headers = self._auth_headers()
            url_media_info = f"{MEDIA_BASE}/info"
            scheduled = 0
            for entry in analog_entries:
                partInfo = entry.get("partInfo") or {}
                art = (partInfo.get("article") or partInfo.get("itemNumber") or "").strip()
                brand = (partInfo.get("tradeMarkName") or partInfo.get("tradeMark") or "").strip()
                if not art or not brand:
                    continue
                key = f"{art}||{brand}"
                if key not in self._media_buckets:
                    self._media_buckets[key] = {"article": art, "brand": brand, "name": (partInfo.get("description") or "").strip(), "media": []}
                body = json.dumps({"number": art, "tradeMark": brand}).encode("utf-8")
                self._pending += 1
                scheduled += 1
                _debug(f"SCHEDULE media_info for analog: {key}")
                req = scrapy.Request(url=url_media_info, method="POST", headers=headers, body=body,
                    callback=self.parse_media_info, errback=self.on_error, dont_filter=True,
                    meta={"_t0": time.monotonic(), "_step": "media_info", "handle_httpstatus_all": True,
                          "is_analog": True, "article": art, "brand": brand, "name": (partInfo.get("description") or "").strip(), "key": key})
                self.crawler.engine.crawl(req)
            _debug(f"Scheduled {scheduled} media_info requests for analogs")
        except Exception as e:
            _debug(f"Failed to schedule analog media_info: {e}")
        self._pending -= 1
        _debug(f"PENDING: -1 after analogs → {self._pending}")
        self._finish_if_ready()

    def parse_media_info(self, response):
        dur = time.monotonic() - response.meta.get("_t0", time.monotonic())
        is_analog = response.meta.get("is_analog", False)
        key = response.meta.get("key")
        _debug(f"MEDIA-INFO: status={response.status} time={dur:.3f}s is_analog={is_analog} key={key}")
        try:
            data = json.loads(response.text)
        except Exception as e:
            _debug(f"MEDIA-INFO: JSON decode failed: {e}")
            self._pending = max(0, self._pending - 1)
            _debug(f"PENDING: -1 after media_info decode error → {self._pending}")
            self._finish_if_ready()
            return
        arr = data.get("value") or []
        n = len(arr) if isinstance(arr, list) else 0
        _debug(f"MEDIA-INFO: items={n}")
        if not isinstance(arr, list) or n == 0:
            self._pending = max(0, self._pending - 1)
            _debug(f"PENDING: -1 after media_info empty → {self._pending}")
            self._finish_if_ready()
            return
        headers = self._auth_headers()
        url_media_content = f"{MEDIA_BASE}/content"
        if is_analog and key and key not in self._media_buckets:
            self._media_buckets[key] = {"article": response.meta.get("article", ""), "brand": response.meta.get("brand", ""), "name": response.meta.get("name", ""), "media": []}
        self._pending += n
        _debug(f"PENDING: +{n} image-content children → {self._pending}")
        for idx, item in enumerate(arr):
            hex_blob = (item.get("content") or "").strip()
            mid = item.get("idMediaContent")
            if not hex_blob:
                self._pending -= 1
                continue
            body = json.dumps({"hSize": 100, "wSize": 100, "image": hex_blob}).encode("utf-8")
            _debug(f"SCHEDULE image-content #{idx} idMediaContent={mid}")
            req = scrapy.Request(url=url_media_content, method="POST", headers=headers, body=body,
                callback=self.parse_media_content, errback=self.on_error, dont_filter=True,
                meta={"_t0": time.monotonic(), "_step": "media_content", "idMediaContent": mid, "is_analog": is_analog, "key": key})
            self.crawler.engine.crawl(req)
        self._pending = max(0, self._pending - 1)
        _debug(f"PENDING: -1 after media_info (children queued) → {self._pending}")

    def parse_media_content(self, response):
        dur = time.monotonic() - response.meta.get("_t0", time.monotonic())
        mid = response.meta.get("idMediaContent")
        _debug(f"MEDIA-CONTENT: id={mid} status={response.status} time={dur:.3f}s")
        try:
            data = json.loads(response.text)
            val = data.get("value") or {}
            img_id = val.get("id") or mid
            img_data = val.get("value")
            is_analog = response.meta.get("is_analog", False)
            if is_analog and img_id and img_data:
                key = response.meta.get("key")
                bucket = self._media_buckets.setdefault(key, {"article": "", "brand": "", "name": "", "media": []})
                bucket["media"].append({"id": img_id, "value": img_data})
                _debug(f"Stored analog image: key={key} id={img_id} len={len(img_data)}")
        except Exception as e:
            _debug(f"MEDIA-CONTENT: JSON decode failed: {e}")
        finally:
            self._pending -= 1
            _debug(f"PENDING: -1 after image-content → {self._pending}")
            self._finish_if_ready()

    def on_error(self, failure):
        step = failure.request.meta.get("_step", "?")
        resp = getattr(failure.value, "response", None)
        status = getattr(resp, "status", None)
        msg = failure.getErrorMessage()
        _debug(f"ERROR: Transport at {step} status={status} detail={msg}")
        if step == "originals":
            self._store["original_prices"] = {"error": f"Transport error at {step}", "status": status, "detail": msg}
            self._pending = max(0, self._pending - 1)
        elif step == "analogs":
            self._store["analogs_prices"] = {"error": f"Transport error at {step}", "status": status, "detail": msg}
            self._pending = max(0, self._pending - 1)
        elif step in ("media_info", "media_content"):
            self._pending = max(0, self._pending - 1)
        else:
            self._emit({"error": f"Transport error at {step}", "status": status, "detail": msg})
            return
        self._finish_if_ready()

    def _finish_if_ready(self):
        _debug(f"CHECK: finish_if_ready? pending={self._pending} emitted={self._emitted}")
        if self._pending == 0 and not self._emitted:
            self._prevent_idle = False
            analogs_media = [{"article": b.get("article", ""), "brand": b.get("brand", ""), "name": b.get("name", ""), "media": b.get("media", [])} for b in self._media_buckets.values()]
            _debug(f"DONE: Emitting output with {len(analogs_media)} analog-media buckets")
            out = {"part_id": self.part_id, "original_prices": self._store["original_prices"],
                   "analogs_prices": self._store["analogs_prices"], "analogs_media": analogs_media}
            self._emit(out)

    def _emit(self, payload):
        if self._emitted:
            return
        self._emitted = True
        try:
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        except:
            sys.stdout.write("{}\n")
            sys.stdout.flush()

# -------- Runner --------
if __name__ == "__main__":
    part_id = sys.argv[1].strip() if len(sys.argv) > 1 else "4378416"
    agreement = sys.argv[2].strip() if len(sys.argv) > 2 else os.getenv("SHATEM_AGREEMENT", "").strip()
    antiforgery = sys.argv[3].strip() if len(sys.argv) > 3 else "CfDJ8BRlJW09mapOlcK9tRvTNIlAv2Bv9ky9sZ0pChg2gCpHo6ybuRQYw-tg4B8-UbbQ3pc9_zmzCIZlK8S8j63XjCYEiuiixcIL0lY-KUKAeGeWPJDdeGI6Hspfj76Crj0Hvsrl-RFd2AeOc7KGIw5Hym4"
    x_access_token = sys.argv[4].strip() if len(sys.argv) > 4 else "eyJhbGciOiJSUzI1NiIsInR5cCIgOiAiSldUIiwia2lkIiA6ICJKWEV0NzRhNFJrM1dlUTQycVNvV1Q2ZTNBbVdMYTVhRkRmZTdINlViWkxFIn0.eyJleHAiOjE3NzQ1MTE0NjUsImlhdCI6MTc3NDUwOTY2NSwianRpIjoiYjYzYmZmMDItNGM3MS00ZjE4LTk1MDgtNGFkZjljMmJiNDlhIiwiaXNzIjoiaHR0cHM6Ly9hdXRoLWtleWNsb2FrLW5ldy5zaGF0ZS1tLmt6L3JlYWxtcy9iMmIiLCJhdWQiOlsiU2hhdGUuQjJiLkFwcCIsImFjY291bnQiXSwic3ViIjoiM2UwOTg2MzMtOTMwMi00MDY3LWI0OTUtMmZkOWEzN2M5N2JiIiwidHlwIjoiQmVhcmVyIiwiYXpwIjoiU2hhdGUuQjJiLkFwcC5TaG9ydExpdmUiLCJzaWQiOiIzZjk2NDUyOS0wYWIyLTQ3OGEtYjdmZC02NGJkN2RjYmIyYzEiLCJhY3IiOiIxIiwiYWxsb3dlZC1vcmlnaW5zIjpbIi8qIl0sInJlYWxtX2FjY2VzcyI6eyJyb2xlcyI6WyJvZmZsaW5lX2FjY2VzcyIsInVtYV9hdXRob3JpemF0aW9uIiwiZGVmYXVsdC1yb2xlcy1iMmIiXX0sInJlc291cmNlX2FjY2VzcyI6eyJTaGF0ZS5CMmIuQXBwIjp7InJvbGVzIjpbInVzZXIiXX0sImFjY291bnQiOnsicm9sZXMiOlsibWFuYWdlLWFjY291bnQiLCJtYW5hZ2UtYWNjb3VudC1saW5rcyIsInZpZXctcHJvZmlsZSJdfX0sInNjb3BlIjoicHJvZmlsZSBlbWFpbCIsImVtYWlsX3ZlcmlmaWVkIjpmYWxzZSwibmFtZSI6ItCl0LXQudC40YDQvtCyINCt0YLQuNCx0LDRgCDQodC40YDQsNC00LbQtdC00LTQuNC90L7QstC40YciLCJjdXN0b21lckNvZGUiOiJLUzAwNjcwIiwicHJlZmVycmVkX3VzZXJuYW1lIjoiY2FybWF4IiwiZ2l2ZW5fbmFtZSI6ItCl0LXQudC40YDQvtCyINCt0YLQuNCx0LDRgCDQodC40YDQsNC00LbQtdC00LTQuNC90L7QstC40YciLCJ1bmlxdWVJZCI6IjY5NCJ9.i0oIs68Co0HTJ2H-ieDcbyuBhA7wS-IOQeb-q2ND_pJt-3Ptfco3kkymTqdHZ5RPlfVpoXAjnHJmFQCt11m1pbZbUVz6hbJ3YoTxLC1c9emqWPzYIS1NmzxkgwfuD4HKCdMkoXl9U4dO-QFiAc8iyg2rw9e7-jrRlZN89X57wx655LkmpegFfaK2cwEHzPPsZZ5Ly1LGC84eE-2cneZ7-3Jk0bhYb_C6qlu49IS5vFRiDhAKjFtXN3R-6gGkS7DySdnoVz4MTnRtoXixn1-snCkqo1v4JV0ou32kbeJLwVADQITxqBPaOUrI33BZXc9f7yO0mjmUitzjkG-lz1tg7A"
    x_refresh_token = sys.argv[5].strip() if len(sys.argv) > 5 else "eyJhbGciOiJIUzUxMiIsInR5cCIgOiAiSldUIiwia2lkIiA6ICI3OGRlZGE1Ny02YmM0LTQ4YzAtOGZkZi0xYzQzNzI1NWE1YzMifQ.eyJleHAiOjE3NzQ1NTI4NjUsImlhdCI6MTc3NDUwOTY2NSwianRpIjoiMzRiMjBjNzEtOGQzNS00YmE1LThlYWItYmYxMzI3NzZmM2Q1IiwiaXNzIjoiaHR0cHM6Ly9hdXRoLWtleWNsb2FrLW5ldy5zaGF0ZS1tLmt6L3JlYWxtcy9iMmIiLCJhdWQiOiJodHRwczovL2F1dGgta2V5Y2xvYWstbmV3LnNoYXRlLW0ua3ovcmVhbG1zL2IyYiIsInN1YiI6IjNlMDk4NjMzLTkzMDItNDA2Ny1iNDk1LTJmZDlhMzdjOTdiYiIsInR5cCI6IlJlZnJlc2giLCJhenAiOiJTaGF0ZS5CMmIuQXBwLlNob3J0TGl2ZSIsInNpZCI6IjNmOTY0NTI5LTBhYjItNDc4YS1iN2ZkLTY0YmQ3ZGNiYjJjMSIsInNjb3BlIjoicHJvZmlsZSB3ZWItb3JpZ2lucyBlbWFpbCByb2xlcyBiYXNpYyBhY3IifQ.QDyji06-7_y4V5Lrhw7giRfxDgTktQbAxftmaCMpeBvpMqOJeOzV0L9xE_zdUuJCzejwG6JiPZZ2yxjZ69NzaA"
    part_article = sys.argv[6].strip() if len(sys.argv) > 6 else "04152-31090"
    part_brand = sys.argv[7].strip() if len(sys.argv) > 7 else "TOYOTA"
    
    if not part_id or not agreement:
        sys.stderr.write(json.dumps({"error": "missing_required_args"}, ensure_ascii=False) + "\n")
        sys.stdout.write("{}\n")
        sys.exit(1)
    
    if not DEBUG_MODE:
        logging.getLogger("scrapy").setLevel(logging.CRITICAL)
        logging.getLogger("scrapy").propagate = False
        logging.getLogger("scrapy").disabled = True
        logging.getLogger("twisted").setLevel(logging.CRITICAL)
        logging.getLogger().setLevel(logging.CRITICAL)
    
    process = CrawlerProcess({
        "LOG_ENABLED": DEBUG_MODE, "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "TELNETCONSOLE_ENABLED": False, "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
    })
    process.crawl(ShateAnalogsSpider, part_id=part_id, agreement=agreement, antiforgery=antiforgery,
                  x_access_token=x_access_token, x_refresh_token=x_refresh_token,
                  part_article=part_article, part_brand=part_brand)
    try:
        process.start()
    except Exception as e:
        sys.stderr.write(json.dumps({"error": "crash", "details": str(e)}, ensure_ascii=False) + "\n")
        sys.stdout.write("{}\n")
        sys.exit(1)
    finally:
        sys.stdout.flush()
        sys.stderr.flush()