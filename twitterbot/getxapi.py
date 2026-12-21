"""Small GetXAPI client (https://docs.getxapi.com). Standard library only."""
from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Callable, Iterator

BASE_URL = "https://api.getxapi.com"


class GetXAPIError(Exception):
    def __init__(self, status: int, body: Any, path: str):
        self.status = status
        self.body = body
        self.path = path
        super().__init__(f"GetXAPI {path} -> HTTP {status}: {body}")


class BudgetExceeded(Exception):
    """Raised before a call when today's call budget is spent."""


class GetXAPI:
    def __init__(
        self,
        api_key: str,
        *,
        base_url: str = BASE_URL,
        timeout: float = 30,
        max_retries: int = 4,
        on_call: Callable[[str, int], None] | None = None,
        budget_check: Callable[[], bool] | None = None,
    ):
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.max_retries = max_retries
        self.on_call = on_call  # (path, http_status) -> None, used for budget tracking
        self.budget_check = budget_check  # () -> True if a call may be made

    # -- transport -----------------------------------------------------------
    def _request(self, method: str, path: str, params: dict | None = None, body: dict | None = None) -> Any:
        if self.budget_check and not self.budget_check():
            raise BudgetExceeded(f"daily call budget spent; skipped {path}")
        url = self.base_url + path
        if params:
            clean = {k: v for k, v in params.items() if v not in (None, "")}
            url += "?" + urllib.parse.urlencode(clean)
        data = json.dumps(body).encode() if body is not None else None
        headers = {
            "Authorization": f"Bearer {self.api_key}",
            "Accept": "application/json",
            "User-Agent": "twitterbot/0.1",
        }
        if data is not None:
            headers["Content-Type"] = "application/json"

        delay = 2.0
        for attempt in range(self.max_retries + 1):
            req = urllib.request.Request(url, data=data, method=method, headers=headers)
            try:
                with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                    status = resp.status
                    payload = json.loads(resp.read().decode() or "null")
                if self.on_call:
                    self.on_call(path, status)
                return payload
            except urllib.error.HTTPError as e:
                raw = e.read().decode(errors="replace")
                try:
                    payload = json.loads(raw)
                except ValueError:
                    payload = raw
                if self.on_call:
                    self.on_call(path, e.code)
                # Retry throttling / transient upstream errors. Never retry a
                # POST that might have gone through (502 on create can mean
                # "unknown"), only 429/503 which mean "not done".
                retryable = e.code in (429, 503) or (e.code == 502 and method == "GET")
                if retryable and attempt < self.max_retries:
                    retry_after = e.headers.get("Retry-After") if e.headers else None
                    wait = float(retry_after) if retry_after and retry_after.isdigit() else delay
                    time.sleep(wait)
                    delay = min(delay * 2, 60)
                    continue
                raise GetXAPIError(e.code, payload, path) from None
            except (urllib.error.URLError, TimeoutError) as e:
                if attempt < self.max_retries and method == "GET":
                    time.sleep(delay)
                    delay = min(delay * 2, 60)
                    continue
                raise GetXAPIError(0, str(e), path) from None
        raise AssertionError("unreachable")

    @staticmethod
    def _unwrap(payload: Any) -> Any:
        # Detail/info/create wrap results in {"status","msg","data"}; lists don't.
        if isinstance(payload, dict) and "data" in payload and "status" in payload:
            return payload["data"]
        return payload

    def _paged(self, path: str, params: dict, max_pages: int) -> Iterator[dict]:
        cursor = None
        for _ in range(max_pages):
            page = self._request("GET", path, {**params, "cursor": cursor})
            for tweet in page.get("tweets") or []:
                yield tweet
            cursor = page.get("next_cursor")
            if not page.get("has_more") or not cursor:
                return

    # -- reads ---------------------------------------------------------------
    def search(self, query: str, *, product: str = "Top", max_pages: int = 1) -> Iterator[dict]:
        return self._paged("/twitter/tweet/advanced_search", {"q": query, "product": product}, max_pages)

    def quotes(self, tweet_id: str, *, product: str = "Top", max_pages: int = 1) -> Iterator[dict]:
        return self._paged("/twitter/tweet/quotes", {"id": tweet_id, "product": product}, max_pages)

    def user_tweets(self, user_name: str, *, max_pages: int = 1) -> Iterator[dict]:
        return self._paged("/twitter/user/tweets", {"userName": user_name}, max_pages)

    def tweet(self, tweet_id: str) -> dict:
        return self._unwrap(self._request("GET", "/twitter/tweet/detail", {"id": tweet_id}))

    def user_info(self, user_name: str) -> dict:
        return self._unwrap(self._request("GET", "/twitter/user/info", {"userName": user_name.lstrip("@")}))

    # -- writes --------------------------------------------------------------
    def create_tweet(
        self,
        *,
        auth_token: str,
        text: str,
        quote_tweet_url: str | None = None,
        reply_to_tweet_id: str | None = None,
        ct0: str | None = None,
        proxy: str | None = None,
    ) -> dict:
        body: dict[str, Any] = {"auth_token": auth_token, "text": text}
        if quote_tweet_url:
            body["quote_tweet_url"] = quote_tweet_url
        if reply_to_tweet_id:
            body["reply_to_tweet_id"] = reply_to_tweet_id
        if ct0:
            body["ct0"] = ct0
        if proxy:
            body["proxy"] = proxy
        return self._unwrap(self._request("POST", "/twitter/tweet/create", body=body))
