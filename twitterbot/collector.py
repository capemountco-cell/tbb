"""One collection cycle: search watched topics, read watched accounts, dive
into the quote tweets of the hottest originals, and track our own account."""
from __future__ import annotations

import logging
from datetime import datetime, timedelta, timezone

from .analyze import weighted_engagement
from .config import Config
from .getxapi import BudgetExceeded, GetXAPI, GetXAPIError
from .store import Store

log = logging.getLogger(__name__)


def collect(cfg: Config, api: GetXAPI, store: Store) -> dict:
    stats = {"tweets": 0, "errors": 0, "budget_stopped": False}

    def ingest(tweets, source):
        for t in tweets:
            if t.get("retweeted_tweet"):
                continue  # plain reposts say nothing about what content works
            store.upsert_tweet(t, source)
            stats["tweets"] += 1

    def safe(label, fn):
        try:
            fn()
        except BudgetExceeded as e:
            log.warning("%s", e)
            stats["budget_stopped"] = True
        except GetXAPIError as e:
            log.error("%s failed: %s", label, e)
            stats["errors"] += 1

    # 1. Topics: quote tweets and everything else, by "Top" ranking.
    for q in cfg.watch_queries:
        if stats["budget_stopped"]:
            break
        safe(f"search {q!r} quotes",
             lambda q=q: ingest(api.search(f"{q} filter:quote", max_pages=cfg.search_pages), f"query:{q}"))
        safe(f"search {q!r}",
             lambda q=q: ingest(api.search(f"{q} -filter:quote -filter:replies", max_pages=cfg.search_pages),
                                f"query:{q}"))

    # 2. Accounts you want to learn from.
    for acct in cfg.watch_accounts:
        if stats["budget_stopped"]:
            break
        safe(f"timeline @{acct}", lambda a=acct: ingest(api.user_tweets(a), f"account:{a}"))

    # 3. Your own account, so you can see how your posts do.
    if cfg.account and not stats["budget_stopped"]:
        safe("own timeline", lambda: ingest(api.user_tweets(cfg.account), "own"))

    # 4. Quote dives: for the originals drawing the most quotes in the last
    #    48h, pull their top quote tweets to see which angles win.
    if cfg.quote_dives > 0 and not stats["budget_stopped"]:
        for tweet_id in hottest_originals(store, cfg.quote_dives):
            if stats["budget_stopped"]:
                break
            safe(f"quotes of {tweet_id}", lambda i=tweet_id: ingest(api.quotes(i), f"quotes:{i}"))

    return stats


def hottest_originals(store: Store, limit: int, hours: int = 48) -> list[str]:
    since = (datetime.now(timezone.utc) - timedelta(hours=hours)).isoformat(timespec="seconds")
    rows = store.tweets("is_quote = 0 AND is_retweet = 0 AND created_at >= ? AND COALESCE(quotes, 0) > 0", (since,))
    rows = sorted(rows, key=lambda r: ((r["quotes"] or 0), weighted_engagement(r)), reverse=True)
    return [r["id"] for r in rows[:limit]]
