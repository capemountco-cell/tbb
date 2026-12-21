"""Posting queue. You (or a later AI drafting step) add posts to data/queue.json;
the bot posts them under your account, spaced out and capped per day.

TWITTER_DRY_RUN defaults to true: nothing is sent to X until you set it to false.
"""
from __future__ import annotations

import json
import logging
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

from .config import Config
from .getxapi import BudgetExceeded, GetXAPI, GetXAPIError
from .store import Store

log = logging.getLogger(__name__)

MAX_LEN = 280  # standard accounts; X Premium allows longer posts


def load_queue(path: Path) -> list[dict]:
    if not path.is_file():
        return []
    return json.loads(path.read_text() or "[]")


def save_queue(path: Path, items: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(items, indent=2, ensure_ascii=False))
    tmp.replace(path)


def add_to_queue(path: Path, text: str, *, quote: str | None = None, reply_to: str | None = None,
                 not_before: str | None = None) -> dict:
    text = text.strip()
    if not text:
        raise ValueError("text is empty")
    if quote and not quote.startswith("http"):
        quote = f"https://x.com/i/status/{quote}"
    item = {"id": uuid.uuid4().hex[:12], "text": text, "quote_tweet_url": quote,
            "reply_to_tweet_id": reply_to, "not_before": not_before}
    items = load_queue(path)
    items.append(item)
    save_queue(path, items)
    return item


def _due(item: dict, now: datetime) -> bool:
    nb = item.get("not_before")
    if not nb:
        return True
    t = datetime.fromisoformat(nb.replace("Z", "+00:00"))
    if t.tzinfo is None:
        t = t.replace(tzinfo=timezone.utc)
    return t <= now


def post_next(cfg: Config, api: GetXAPI, store: Store, now: datetime | None = None) -> dict | None:
    """Post at most one due item from the queue, if pacing rules allow."""
    now = now or datetime.now(timezone.utc)
    # A dry run paces itself like the real thing but does not block real posts:
    # once TWITTER_DRY_RUN=false, items that were only dry-run get posted for real.
    counted = ("dry_run",) if cfg.dry_run else ("posted",)
    done = {"dry_run", "posted", "failed"} if cfg.dry_run else {"posted", "failed"}
    recent = store.recent_posts((now - timedelta(hours=24)).isoformat(timespec="seconds"), counted)
    if len(recent) >= cfg.max_posts_per_day:
        log.info("daily post cap (%d) reached", cfg.max_posts_per_day)
        return None
    if recent:
        last = datetime.fromisoformat(recent[-1]["ts"])
        if now - last < timedelta(minutes=cfg.post_min_gap_minutes):
            return None

    items = load_queue(cfg.queue_path)
    item = next((i for i in items if store.post_status(i["id"]) not in done and _due(i, now)), None)
    if not item:
        return None

    if len(item["text"]) > MAX_LEN:
        log.warning("queue item %s is %d chars; X may reject it unless the account has Premium",
                    item["id"], len(item["text"]))

    if cfg.dry_run:
        log.info("[DRY RUN] would post: %r quote=%s reply_to=%s",
                 item["text"], item.get("quote_tweet_url"), item.get("reply_to_tweet_id"))
        store.record_post(item, "dry_run")
        return {**item, "status": "dry_run"}

    if not cfg.auth_token:
        raise SystemExit("TWITTER_AUTH_TOKEN is not set; cannot post. Set it or keep TWITTER_DRY_RUN=true.")

    try:
        data = api.create_tweet(
            auth_token=cfg.auth_token, text=item["text"], quote_tweet_url=item.get("quote_tweet_url"),
            reply_to_tweet_id=item.get("reply_to_tweet_id"), ct0=cfg.ct0 or None, proxy=cfg.proxy or None,
        )
    except BudgetExceeded as e:
        log.warning("%s", e)
        return None
    except GetXAPIError as e:
        # 429/503 mean "not posted, try later": leave it queued.
        if e.status in (429, 503):
            log.warning("posting throttled (%s); will retry next cycle", e.status)
            return None
        store.record_post(item, "failed", error=str(e.body)[:500])
        log.error("post %s failed: %s", item["id"], e)
        return {**item, "status": "failed", "error": str(e.body)}

    tweet_id = (data or {}).get("id")
    store.record_post(item, "posted", tweet_id=tweet_id)
    log.info("posted %s -> tweet %s", item["id"], tweet_id)
    return {**item, "status": "posted", "tweet_id": tweet_id}
