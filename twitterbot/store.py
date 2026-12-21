"""SQLite storage: tweets seen, engagement snapshots over time, API calls, posts."""
from __future__ import annotations

import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

SCHEMA = """
CREATE TABLE IF NOT EXISTS tweets (
    id TEXT PRIMARY KEY,
    url TEXT,
    author TEXT,
    author_followers INTEGER,
    text TEXT,
    lang TEXT,
    created_at TEXT,          -- ISO 8601 UTC
    is_quote INTEGER NOT NULL DEFAULT 0,
    is_reply INTEGER NOT NULL DEFAULT 0,
    is_retweet INTEGER NOT NULL DEFAULT 0,
    has_media INTEGER NOT NULL DEFAULT 0,
    quoted_id TEXT,
    quoted_author TEXT,
    quoted_text TEXT,
    source TEXT,              -- why we collected it (query, account, quotes:<id>, own)
    first_seen TEXT,
    last_seen TEXT,
    likes INTEGER, retweets INTEGER, replies INTEGER,
    quotes INTEGER, views INTEGER, bookmarks INTEGER
);
CREATE INDEX IF NOT EXISTS tweets_quoted ON tweets(quoted_id);
CREATE INDEX IF NOT EXISTS tweets_author ON tweets(author);

CREATE TABLE IF NOT EXISTS snapshots (
    tweet_id TEXT NOT NULL,
    ts TEXT NOT NULL,
    likes INTEGER, retweets INTEGER, replies INTEGER,
    quotes INTEGER, views INTEGER, bookmarks INTEGER
);
CREATE INDEX IF NOT EXISTS snapshots_tweet ON snapshots(tweet_id, ts);

CREATE TABLE IF NOT EXISTS api_calls (
    ts TEXT NOT NULL,
    path TEXT NOT NULL,
    status INTEGER
);
CREATE INDEX IF NOT EXISTS api_calls_ts ON api_calls(ts);

CREATE TABLE IF NOT EXISTS posts (
    queue_id TEXT PRIMARY KEY,
    text TEXT,
    quote_tweet_url TEXT,
    reply_to_tweet_id TEXT,
    status TEXT,              -- posted | dry_run | failed
    tweet_id TEXT,
    error TEXT,
    ts TEXT
);
"""

TWITTER_DATE = "%a %b %d %H:%M:%S %z %Y"


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def parse_twitter_date(value: str | None) -> str | None:
    if not value:
        return None
    for fmt in (TWITTER_DATE,):
        try:
            return datetime.strptime(value, fmt).astimezone(timezone.utc).isoformat(timespec="seconds")
        except ValueError:
            pass
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone(timezone.utc).isoformat(timespec="seconds")
    except ValueError:
        return None


def _n(value: Any) -> int | None:
    try:
        return int(value) if value is not None else None
    except (TypeError, ValueError):
        return None


def normalize(tweet: dict, source: str) -> dict:
    """Map a GetXAPI tweet object to a flat row."""
    author = tweet.get("author") or {}
    quoted = tweet.get("quoted_tweet") or None
    if quoted and quoted.get("unavailable"):
        quoted_author = None
    else:
        quoted_author = ((quoted or {}).get("author") or {}).get("userName")
    media = tweet.get("media")
    entities = tweet.get("entities") or {}
    has_media = bool(media) or bool(entities.get("media"))
    return {
        "id": str(tweet.get("id")),
        "url": tweet.get("url") or tweet.get("twitterUrl"),
        "author": author.get("userName"),
        "author_followers": _n(author.get("followers")),
        "text": tweet.get("text"),
        "lang": tweet.get("lang"),
        "created_at": parse_twitter_date(tweet.get("createdAt")),
        "is_quote": int(quoted is not None),
        "is_reply": int(bool(tweet.get("isReply"))),
        "is_retweet": int(tweet.get("retweeted_tweet") is not None),
        "has_media": int(has_media),
        "quoted_id": str(quoted["id"]) if quoted and quoted.get("id") else None,
        "quoted_author": quoted_author,
        "quoted_text": (quoted or {}).get("text"),
        "source": source,
        "likes": _n(tweet.get("likeCount")),
        "retweets": _n(tweet.get("retweetCount")),
        "replies": _n(tweet.get("replyCount")),
        "quotes": _n(tweet.get("quoteCount")),
        "views": _n(tweet.get("viewCount")),
        "bookmarks": _n(tweet.get("bookmarkCount")),
    }


METRICS = ("likes", "retweets", "replies", "quotes", "views", "bookmarks")


class Store:
    def __init__(self, path: str | Path):
        path = Path(path)
        if str(path) != ":memory:":
            path.parent.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(str(path))
        self.db.row_factory = sqlite3.Row
        self.db.executescript(SCHEMA)

    def close(self) -> None:
        self.db.close()

    # -- tweets --------------------------------------------------------------
    def upsert_tweet(self, tweet: dict, source: str) -> dict:
        row = normalize(tweet, source)
        if not row["id"] or row["id"] == "None":
            return row
        ts = now_iso()
        existing = self.db.execute("SELECT source FROM tweets WHERE id = ?", (row["id"],)).fetchone()
        if existing:
            sets = ", ".join(f"{m} = COALESCE(?, {m})" for m in METRICS)
            self.db.execute(
                f"UPDATE tweets SET {sets}, last_seen = ?, author_followers = COALESCE(?, author_followers) WHERE id = ?",
                (*[row[m] for m in METRICS], ts, row["author_followers"], row["id"]),
            )
        else:
            cols = list(row.keys()) + ["first_seen", "last_seen"]
            self.db.execute(
                f"INSERT INTO tweets ({', '.join(cols)}) VALUES ({', '.join('?' for _ in cols)})",
                (*row.values(), ts, ts),
            )
        self.db.execute(
            f"INSERT INTO snapshots (tweet_id, ts, {', '.join(METRICS)}) VALUES (?, ?, {', '.join('?' for _ in METRICS)})",
            (row["id"], ts, *[row[m] for m in METRICS]),
        )
        self.db.commit()
        return row

    def tweets(self, where: str = "1=1", params: tuple = ()) -> list[sqlite3.Row]:
        return self.db.execute(f"SELECT * FROM tweets WHERE {where}", params).fetchall()

    def snapshots(self, tweet_id: str) -> list[sqlite3.Row]:
        return self.db.execute(
            "SELECT * FROM snapshots WHERE tweet_id = ? ORDER BY ts", (tweet_id,)
        ).fetchall()

    # -- API budget ----------------------------------------------------------
    def record_call(self, path: str, status: int) -> None:
        self.db.execute("INSERT INTO api_calls (ts, path, status) VALUES (?, ?, ?)", (now_iso(), path, status))
        self.db.commit()

    def calls_today(self) -> int:
        day = datetime.now(timezone.utc).date().isoformat()
        return self.db.execute("SELECT COUNT(*) FROM api_calls WHERE ts >= ?", (day,)).fetchone()[0]

    # -- posts ---------------------------------------------------------------
    def record_post(self, item: dict, status: str, tweet_id: str | None = None, error: str | None = None) -> None:
        self.db.execute(
            "INSERT OR REPLACE INTO posts (queue_id, text, quote_tweet_url, reply_to_tweet_id, status, tweet_id, error, ts)"
            " VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (item["id"], item.get("text"), item.get("quote_tweet_url"), item.get("reply_to_tweet_id"),
             status, tweet_id, error, now_iso()),
        )
        self.db.commit()

    def post_status(self, queue_id: str) -> str | None:
        row = self.db.execute("SELECT status FROM posts WHERE queue_id = ?", (queue_id,)).fetchone()
        return row["status"] if row else None

    def recent_posts(self, since_iso: str, statuses: tuple[str, ...] = ("posted",)) -> list[sqlite3.Row]:
        marks = ", ".join("?" for _ in statuses)
        return self.db.execute(
            f"SELECT * FROM posts WHERE status IN ({marks}) AND ts >= ? ORDER BY ts", (*statuses, since_iso)
        ).fetchall()
