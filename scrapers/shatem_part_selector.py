# === REACTOR + DNS FIX (MUST BE FIRST) ===
import sys
import socket

socket.setdefaulttimeout(10)
_original_getaddrinfo = socket.getaddrinfo
def _ipv4_getaddrinfo(*args, **kwargs):
    results = _original_getaddrinfo(*args, **kwargs)
    return [r for r in results if r[0] == socket.AF_INET] or results
socket.getaddrinfo = _ipv4_getaddrinfo

from twisted.internet import selectreactor
selectreactor.install()
# === END SETUP ===

import scrapy
import json
import time
import logging
import os
import re
from scrapy.crawler import CrawlerProcess
from scrapy import signals
from scrapy.exceptions import DontCloseSpider

# ---------- Configuration ----------
BASE_URL = "https://shate-m.kz"
API_BASE = f"{BASE_URL}/api/searchPart"
DEBUG_MODE = os.getenv("SHATEM_DEBUG", "0") == "1"

def _debug(msg: str):
    if DEBUG_MODE:
        sys.stderr.write(f"[DEBUG] {msg}\n")
        sys.stderr.flush()

# ---------- Utilities ----------
def _normalize(s: str) -> str:
    return (s or "").lower().strip().replace("\u00a0", " ").replace("\t", " ").replace("\n", " ")

def _normalize_article(s: str) -> str:
    """Normalize part numbers: remove dashes, spaces, special chars for matching"""
    return re.sub(r'[-/\s\.]+', '', _normalize(s))

def _ensure_dict(obj):
    """Ensure obj is a dict: parse JSON string if needed"""
    if isinstance(obj, dict):
        return obj
    if isinstance(obj, str) and obj.strip():
        try:
            return json.loads(obj)
        except:
            return {}
    return {}

def _score_part(part: dict, query: str, car_data=None) -> tuple:
    """Score a part candidate: (score, reason)"""
    # ✅ FIXED: Parameter name is car_data, and we ensure it's a dict
    car_data = _ensure_dict(car_data)
    
    article = _normalize(part.get("article") or part.get("fullArticle") or "")
    description = _normalize(part.get("description") or "")
    brand = _normalize(part.get("tradeMark") or "")
    query_norm = _normalize(query)
    
    # Normalize article for flexible matching
    query_article_norm = _normalize_article(query)
    part_article_norm = _normalize_article(article)
    
    score, reasons = 0, []
    
    # 1. Exact article match (with flexible normalization)
    if part_article_norm and query_article_norm == part_article_norm:
        score += 50
        reasons.append("exact_article")
    
    # 2. OEM brand bonus
    oem_brands = {"toyota", "lexus", "nissan", "honda", "mazda", "mitsubishi", "subaru", "suzuki", "daihatsu", "bentley"}
    if brand in oem_brands:
        score += 30
        reasons.append(f"oem_brand_{brand}")
    elif brand in {"original", "genuine", "oe", "oem"}:
        score += 25
        reasons.append("oem_keyword")
    
    # 3. Brand matches car make
    car_make = _normalize(car_data.get("make") or "")
    if car_make and brand == car_make:
        score += 20
        reasons.append(f"brand_matches_make_{brand}")
    
    # 4. Car model match from user data
    car_models = [_normalize(car_data.get("model") or ""), _normalize(car_data.get("vin_prefix") or "")]
    for model in car_models:
        if model and model in description:
            score += 15
            reasons.append(f"car_model_{model}")
            break
    
    # 5. Relevant keywords
    if any(kw in description for kw in {"фильтр", "масляный", "oil filter", "filter"}):
        score += 10
        reasons.append("relevant_keyword")
    
    # 6. Penalize vague descriptions
    if not description or description in {"", "деталь", "part", "item"}:
        score -= 20
        reasons.append("vague_description")
    
    return max(0, min(100, score)), "; ".join(reasons)

def _choose_best_part(parts: list, query: str, car_data=None) -> dict:
    """Select best part from liveSearch results"""
    if not parts:
        return None
    scored = [(*_score_part(p, query, car_data), p) for p in parts]
    scored.sort(key=lambda x: x[0], reverse=True)
    best = scored[0]
    _debug(f"SELECT: partId={best[2].get('partId')} score={best[0]} reason={best[1]}")
    if DEBUG_MODE:
        for i, (s, r, p) in enumerate(scored[:5], 1):
            _debug(f"  #{i}: partId={p.get('partId')} brand={p.get('tradeMark')} score={s} [{r}]")
    return best[2]

# ---------- Spider ----------
class ShatePartSelectorSpider(scrapy.Spider):
    name = "shate_part_selector_spider"
    
    custom_settings = {
        "LOG_ENABLED": DEBUG_MODE, "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "USER_AGENT": "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36",
        "ROBOTSTXT_OBEY": False, "DOWNLOAD_DELAY": 0.0,
        "HTTPERROR_ALLOWED_CODES": [400, 401, 403, 404, 500],
        "RETRY_ENABLED": True, "RETRY_TIMES": 1, "COOKIES_ENABLED": False,
        "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
        "DOWNLOADER_CLIENT_TLS_CIPHERS": "DEFAULT:@SECLEVEL=1",
    }

    def __init__(self, number="", car_data="", antiforgery="", x_access_token="", x_refresh_token="", *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.number = (number or "").strip()
        # ✅ Parse car_data safely using _ensure_dict
        self.car_data = _ensure_dict(car_data)
        self.antiforgery = (antiforgery or "").strip()
        self.x_access_token = (x_access_token or "").strip()
        self.x_refresh_token = (x_refresh_token or "").strip()
        self._emitted = False
        if DEBUG_MODE:
            _debug(f"INIT: number={self.number!r}, car_data={self.car_data}")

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

    # ✅ Use start_requests() (compatible with Scrapy 2.13)
    def start_requests(self):
        url = f"{API_BASE}/liveSearch"
        body = json.dumps({"query": self.number}).encode("utf-8")
        yield scrapy.Request(url=url, method="POST", headers=self._auth_headers(), body=body,
            callback=self.parse_live_search, errback=self.on_error, dont_filter=True,
            meta={"_step": "liveSearch", "handle_httpstatus_all": True})

    def parse_live_search(self, response):
        _debug(f"STEP: status={response.status}")
        if response.status not in (200, 400):
            self._emit({"error": f"LiveSearch HTTP {response.status}", "query": self.number})
            return
        try:
            parts = json.loads(response.text)
            if not isinstance(parts, list):
                raise ValueError(f"Expected list, got {type(parts).__name__}")
        except Exception as e:
            self._emit({"error": f"JSON decode failed: {e}"})
            return
        if not parts:
            self._emit({"query": self.number, "parts_found": 0, "selected_part": None})
            return
        
        # ✅ Pass self.car_data (already a dict) to _choose_best_part
        chosen = _choose_best_part(parts, self.number, self.car_data)
        if not chosen:
            self._emit({"query": self.number, "parts_found": len(parts), "selected_part": None})
            return
        
        score, reason = _score_part(chosen, self.number, self.car_data)
        
        # Include top candidates for debugging
        scored = [(*_score_part(p, self.number, self.car_data), p) for p in parts]
        scored.sort(key=lambda x: x[0], reverse=True)
        top_candidates = [
            {"partId": p.get("partId"), "brand": p.get("tradeMark"), "article": p.get("article"), "score": s, "reason": r}
            for s, r, p in scored[:5]
        ] if DEBUG_MODE else None
        
        self._emit({
            "query": self.number,
            "parts_found": len(parts),
            "selected_part": chosen,
            "selection_reason": reason,
            "selection_score": score,
            "top_candidates": top_candidates,
        })

    def on_error(self, failure):
        msg = failure.getErrorMessage()
        _debug(f"ERROR: {msg}")
        self._emit({"error": f"Request failed: {msg}", "query": self.number})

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
    number = sys.argv[1].strip() if len(sys.argv) > 1 else "04152-31090"
    car_data = sys.argv[2].strip() if len(sys.argv) > 2 else '{"make":"Toyota","model":"Camry","year":"2013","vin":"XW7BF4FK60S034402"}'
    antiforgery = sys.argv[3].strip() if len(sys.argv) > 3 else "CfDJ8BRlJW09mapOlcK9tRvTNIlAv2Bv9ky9sZ0pChg2gCpHo6ybuRQYw-tg4B8-UbbQ3pc9_zmzCIZlK8S8j63XjCYEiuiixcIL0lY-KUKAeGeWPJDdeGI6Hspfj76Crj0Hvsrl-RFd2AeOc7KGIw5Hym4"
    x_access_token = sys.argv[4].strip() if len(sys.argv) > 4 else "eyJhbGciOiJSUzI1NiIsInR5cCIgOiAiSldUIiwia2lkIiA6ICJKWEV0NzRhNFJrM1dlUTQycVNvV1Q2ZTNBbVdMYTVhRkRmZTdINlViWkxFIn0.eyJleHAiOjE3NzQ1MTE0NjUsImlhdCI6MTc3NDUwOTY2NSwianRpIjoiYjYzYmZmMDItNGM3MS00ZjE4LTk1MDgtNGFkZjljMmJiNDlhIiwiaXNzIjoiaHR0cHM6Ly9hdXRoLWtleWNsb2FrLW5ldy5zaGF0ZS1tLmt6L3JlYWxtcy9iMmIiLCJhdWQiOlsiU2hhdGUuQjJiLkFwcCIsImFjY291bnQiXSwic3ViIjoiM2UwOTg2MzMtOTMwMi00MDY3LWI0OTUtMmZkOWEzN2M5N2JiIiwidHlwIjoiQmVhcmVyIiwiYXpwIjoiU2hhdGUuQjJiLkFwcC5TaG9ydExpdmUiLCJzaWQiOiIzZjk2NDUyOS0wYWIyLTQ3OGEtYjdmZC02NGJkN2RjYmIyYzEiLCJhY3IiOiIxIiwiYWxsb3dlZC1vcmlnaW5zIjpbIi8qIl0sInJlYWxtX2FjY2VzcyI6eyJyb2xlcyI6WyJvZmZsaW5lX2FjY2VzcyIsInVtYV9hdXRob3JpemF0aW9uIiwiZGVmYXVsdC1yb2xlcy1iMmIiXX0sInJlc291cmNlX2FjY2VzcyI6eyJTaGF0ZS5CMmIuQXBwIjp7InJvbGVzIjpbInVzZXIiXX0sImFjY291bnQiOnsicm9sZXMiOlsibWFuYWdlLWFjY291bnQiLCJtYW5hZ2UtYWNjb3VudC1saW5rcyIsInZpZXctcHJvZmlsZSJdfX0sInNjb3BlIjoicHJvZmlsZSBlbWFpbCIsImVtYWlsX3ZlcmlmaWVkIjpmYWxzZSwibmFtZSI6ItCl0LXQudC40YDQvtCyINCt0YLQuNCx0LDRgCDQodC40YDQsNC00LbQtdC00LTQuNC90L7QstC40YciLCJjdXN0b21lckNvZGUiOiJLUzAwNjcwIiwicHJlZmVycmVkX3VzZXJuYW1lIjoiY2FybWF4IiwiZ2l2ZW5fbmFtZSI6ItCl0LXQudC40YDQvtCyINCt0YLQuNCx0LDRgCDQodC40YDQsNC00LbQtdC00LTQuNC90L7QstC40YciLCJ1bmlxdWVJZCI6IjY5NCJ9.i0oIs68Co0HTJ2H-ieDcbyuBhA7wS-IOQeb-q2ND_pJt-3Ptfco3kkymTqdHZ5RPlfVpoXAjnHJmFQCt11m1pbZbUVz6hbJ3YoTxLC1c9emqWPzYIS1NmzxkgwfuD4HKCdMkoXl9U4dO-QFiAc8iyg2rw9e7-jrRlZN89X57wx655LkmpegFfaK2cwEHzPPsZZ5Ly1LGC84eE-2cneZ7-3Jk0bhYb_C6qlu49IS5vFRiDhAKjFtXN3R-6gGkS7DySdnoVz4MTnRtoXixn1-snCkqo1v4JV0ou32kbeJLwVADQITxqBPaOUrI33BZXc9f7yO0mjmUitzjkG-lz1tg7A"
    x_refresh_token = sys.argv[5].strip() if len(sys.argv) > 5 else "eyJhbGciOiJIUzUxMiIsInR5cCIgOiAiSldUIiwia2lkIiA6ICI3OGRlZGE1Ny02YmM0LTQ4YzAtOGZkZi0xYzQzNzI1NWE1YzMifQ.eyJleHAiOjE3NzQ1NTI4NjUsImlhdCI6MTc3NDUwOTY2NSwianRpIjoiMzRiMjBjNzEtOGQzNS00YmE1LThlYWItYmYxMzI3NzZmM2Q1IiwiaXNzIjoiaHR0cHM6Ly9hdXRoLWtleWNsb2FrLW5ldy5zaGF0ZS1tLmt6L3JlYWxtcy9iMmIiLCJhdWQiOiJodHRwczovL2F1dGgta2V5Y2xvYWstbmV3LnNoYXRlLW0ua3ovcmVhbG1zL2IyYiIsInN1YiI6IjNlMDk4NjMzLTkzMDItNDA2Ny1iNDk1LTJmZDlhMzdjOTdiYiIsInR5cCI6IlJlZnJlc2giLCJhenAiOiJTaGF0ZS5CMmIuQXBwLlNob3J0TGl2ZSIsInNpZCI6IjNmOTY0NTI5LTBhYjItNDc4YS1iN2ZkLTY0YmQ3ZGNiYjJjMSIsInNjb3BlIjoicHJvZmlsZSB3ZWItb3JpZ2lucyBlbWFpbCByb2xlcyBiYXNpYyBhY3IifQ.QDyji06-7_y4V5Lrhw7giRfxDgTktQbAxftmaCMpeBvpMqOJeOzV0L9xE_zdUuJCzejwG6JiPZZ2yxjZ69NzaA"
    
    if not number:
        sys.stderr.write(json.dumps({"error": "missing_query"}, ensure_ascii=False) + "\n")
        sys.stdout.write("{}\n")
        sys.exit(1)
    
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
        "LOG_ENABLED": DEBUG_MODE, "LOG_LEVEL": "DEBUG" if DEBUG_MODE else "CRITICAL",
        "TELNETCONSOLE_ENABLED": False, "TWISTED_REACTOR": "twisted.internet.selectreactor.SelectReactor",
    })
    
    _debug("Starting CrawlerProcess...")
    process.crawl(
        ShatePartSelectorSpider,
        number=number,
        car_data=car_data,
        antiforgery=antiforgery,
        x_access_token=x_access_token,
        x_refresh_token=x_refresh_token,
    )
    
    try:
        process.start()
    except Exception as e:
        _debug(f"CrawlerProcess exception: {e}")
        sys.stderr.write(json.dumps({"error": "crash", "details": str(e)}, ensure_ascii=False) + "\n")
        sys.stdout.write("{}\n")
        sys.exit(1)
    finally:
        sys.stdout.flush()
        sys.stderr.flush()
