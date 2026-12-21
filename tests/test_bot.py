import json
import tempfile
import threading
import unittest
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from twitterbot.analyze import build_report, score
from twitterbot.collector import collect
from twitterbot.config import Config
from twitterbot.getxapi import GetXAPI, GetXAPIError
from twitterbot.poster import add_to_queue, post_next
from twitterbot.store import Store, normalize, parse_twitter_date


def tw_date(hours_ago: float) -> str:
    return (datetime.now(timezone.utc) - timedelta(hours=hours_ago)).strftime("%a %b %d %H:%M:%S +0000 %Y")


def tweet(id, author="alice", followers=1000, text="hello", likes=10, quotes=0, quoted=None, hours_ago=2):
    return {
        "type": "tweet", "id": id, "url": f"https://x.com/{author}/status/{id}", "text": text,
        "retweetCount": 1, "replyCount": 2, "likeCount": likes, "quoteCount": quotes, "viewCount": 1000,
        "bookmarkCount": 0, "createdAt": tw_date(hours_ago), "lang": "en", "isReply": False,
        "author": {"userName": author, "followers": followers},
        "quoted_tweet": quoted, "retweeted_tweet": None,
    }


class FakeAPI:
    def __init__(self):
        self.original = tweet("1", author="bigacct", followers=100_000, text="Big news today", likes=5000, quotes=40)
        self.qt = tweet("2", author="smallacct", followers=500, text="This changes everything?", likes=900,
                        quoted={"id": "1", "text": "Big news today", "author": {"userName": "bigacct"}})
        self.posted = []

    def search(self, q, **kw):
        return iter([self.qt] if "filter:quote" in q and "-filter:quote" not in q else [self.original])

    def user_tweets(self, user, **kw):
        return iter([tweet("9" if user == "me" else "8", author=user, text="my post")])

    def quotes(self, tweet_id, **kw):
        return iter([tweet("3", author="carol", followers=2000, text="hot take", likes=50,
                           quoted={"id": tweet_id, "text": "x", "author": {"userName": "bigacct"}})])

    def create_tweet(self, **kw):
        self.posted.append(kw)
        return {"id": "777", "text": kw["text"]}


def cfg_for(tmp, **over):
    c = Config(api_key="k", auth_token="tok", ct0="", account="me", watch_queries=["ai"],
               watch_accounts=["bob"], data_dir=Path(tmp))
    for k, v in over.items():
        setattr(c, k, v)
    return c


class StoreTests(unittest.TestCase):
    def test_parse_date(self):
        self.assertEqual(parse_twitter_date("Thu Feb 05 04:18:34 +0000 2026"), "2026-02-05T04:18:34+00:00")

    def test_normalize_quote(self):
        row = normalize(FakeAPI().qt, "q")
        self.assertEqual(row["is_quote"], 1)
        self.assertEqual(row["quoted_id"], "1")
        self.assertEqual(row["quoted_author"], "bigacct")

    def test_unavailable_quoted(self):
        row = normalize(tweet("5", quoted={"id": "4", "text": None, "unavailable": True}), "q")
        self.assertEqual(row["is_quote"], 1)
        self.assertIsNone(row["quoted_author"])

    def test_upsert_updates_and_snapshots(self):
        s = Store(":memory:")
        s.upsert_tweet(tweet("1", likes=1), "a")
        s.upsert_tweet(tweet("1", likes=5), "b")
        self.assertEqual(s.tweets()[0]["likes"], 5)
        self.assertEqual(len(s.snapshots("1")), 2)

    def test_score_rewards_small_accounts(self):
        s = Store(":memory:")
        s.upsert_tweet(tweet("1", followers=1_000_000, likes=1000), "a")
        s.upsert_tweet(tweet("2", followers=1_000, likes=1000), "a")
        rows = {r["id"]: r for r in s.tweets()}
        self.assertGreater(score(rows["2"]), score(rows["1"]))


class CollectAndReportTests(unittest.TestCase):
    def test_cycle_and_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = cfg_for(tmp)
            store = Store(cfg.db_path)
            stats = collect(cfg, FakeAPI(), store)
            self.assertEqual(stats["errors"], 0)
            ids = {r["id"] for r in store.tweets()}
            self.assertTrue({"1", "2", "3", "8", "9"} <= ids)  # 3 came from the quote dive on tweet 1
            report = build_report(store, account="me")
            self.assertIn("Top quote tweets", report)
            self.assertIn("Quotes that beat the post they quoted", report)
            self.assertIn("@smallacct", report)
            self.assertIn("Your account (@me)", report)


class PosterTests(unittest.TestCase):
    def test_dry_run_then_live(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = cfg_for(tmp, dry_run=True)
            store, api = Store(cfg.db_path), FakeAPI()
            add_to_queue(cfg.queue_path, "my quote", quote="123")
            self.assertEqual(post_next(cfg, api, store)["status"], "dry_run")
            self.assertEqual(api.posted, [])
            cfg.dry_run = False
            res = post_next(cfg, api, store)
            self.assertEqual(res["status"], "posted")
            self.assertEqual(api.posted[0]["quote_tweet_url"], "https://x.com/i/status/123")
            self.assertIsNone(post_next(cfg, api, store))  # nothing left

    def test_pacing(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = cfg_for(tmp, dry_run=False, post_min_gap_minutes=90)
            store, api = Store(cfg.db_path), FakeAPI()
            add_to_queue(cfg.queue_path, "one")
            add_to_queue(cfg.queue_path, "two")
            post_next(cfg, api, store)
            self.assertIsNone(post_next(cfg, api, store))  # too soon
            later = datetime.now(timezone.utc) + timedelta(minutes=91)
            self.assertEqual(post_next(cfg, api, store, now=later)["text"], "two")

    def test_not_before(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = cfg_for(tmp, dry_run=False)
            store, api = Store(cfg.db_path), FakeAPI()
            add_to_queue(cfg.queue_path, "later", not_before="2999-01-01T00:00:00Z")
            self.assertIsNone(post_next(cfg, api, store))


class ClientHTTPTests(unittest.TestCase):
    """Run the real client against a local HTTP server."""

    def setUp(self):
        self.requests = []
        outer = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _send(self, code, obj):
                body = json.dumps(obj).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                u = urlparse(self.path)
                q = parse_qs(u.query)
                outer.requests.append(("GET", u.path, q, self.headers.get("Authorization")))
                if "cursor" not in q:
                    self._send(200, {"tweets": [tweet("1")], "has_more": True, "next_cursor": "c2"})
                else:
                    self._send(200, {"tweets": [tweet("2")], "has_more": False, "next_cursor": None})

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                outer.requests.append(("POST", self.path, body, self.headers.get("Authorization")))
                if body["text"] == "dup":
                    self._send(409, {"error": "Status is a duplicate."})
                else:
                    self._send(200, {"status": "success", "msg": "Tweet created successfully",
                                     "data": {"id": "42", "text": body["text"]}})

        self.server = HTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.api = GetXAPI("secret", base_url=f"http://127.0.0.1:{self.server.server_port}")

    def tearDown(self):
        self.server.shutdown()

    def test_search_paginates(self):
        got = [t["id"] for t in self.api.search("ai filter:quote", max_pages=3)]
        self.assertEqual(got, ["1", "2"])
        method, path, q, auth = self.requests[0]
        self.assertEqual(path, "/twitter/tweet/advanced_search")
        self.assertEqual(q["q"], ["ai filter:quote"])
        self.assertEqual(q["product"], ["Top"])
        self.assertEqual(auth, "Bearer secret")
        self.assertEqual(self.requests[1][2]["cursor"], ["c2"])

    def test_create_quote(self):
        data = self.api.create_tweet(auth_token="tok", text="nice", quote_tweet_url="https://x.com/a/status/1")
        self.assertEqual(data["id"], "42")
        _, path, body, _ = self.requests[0]
        self.assertEqual(path, "/twitter/tweet/create")
        self.assertEqual(body, {"auth_token": "tok", "text": "nice", "quote_tweet_url": "https://x.com/a/status/1"})

    def test_error_raises(self):
        with self.assertRaises(GetXAPIError) as cm:
            self.api.create_tweet(auth_token="tok", text="dup")
        self.assertEqual(cm.exception.status, 409)

    def test_budget(self):
        api = GetXAPI("k", base_url=self.api.base_url, budget_check=lambda: False)
        from twitterbot.getxapi import BudgetExceeded
        with self.assertRaises(BudgetExceeded):
            list(api.search("x"))


if __name__ == "__main__":
    unittest.main()
