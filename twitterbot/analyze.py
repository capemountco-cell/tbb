"""Score collected tweets and write a report on what works, focused on quote tweets."""
from __future__ import annotations

import math
import statistics
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterable, Mapping

# Quotes and reposts spread a post; bookmarks and replies show depth.
WEIGHTS = {"likes": 1.0, "retweets": 2.0, "quotes": 3.0, "replies": 1.5, "bookmarks": 1.5}


def weighted_engagement(row: Mapping) -> float:
    return sum((row[k] or 0) * w for k, w in WEIGHTS.items())


def score(row: Mapping) -> float:
    """Engagement relative to audience size, so small accounts that punch
    above their weight rank alongside big ones. sqrt dampens follower count."""
    followers = max(row["author_followers"] or 0, 100)
    return weighted_engagement(row) / math.sqrt(followers)


def engagement_rate(row: Mapping) -> float | None:
    views = row["views"] or 0
    return weighted_engagement(row) / views if views else None


def hours_old(row: Mapping, now: datetime | None = None) -> float | None:
    if not row["created_at"]:
        return None
    now = now or datetime.now(timezone.utc)
    created = datetime.fromisoformat(row["created_at"])
    return max((now - created).total_seconds() / 3600, 0.25)


def velocity(row: Mapping, now: datetime | None = None) -> float | None:
    h = hours_old(row, now)
    return weighted_engagement(row) / h if h else None


# -- features ---------------------------------------------------------------
def length_bucket(text: str | None) -> str:
    n = len(text or "")
    if n <= 50:
        return "0-50 chars"
    if n <= 100:
        return "51-100 chars"
    if n <= 180:
        return "101-180 chars"
    return "181+ chars"


def features(row: Mapping) -> dict[str, str]:
    text = row["text"] or ""
    created = datetime.fromisoformat(row["created_at"]) if row["created_at"] else None
    lines = [l for l in text.splitlines() if l.strip()]
    return {
        "length": length_bucket(text),
        "has question": "yes" if "?" in text else "no",
        "has media": "yes" if row["has_media"] else "no",
        "multi-line": "yes" if len(lines) > 1 else "no",
        "has link": "yes" if "http" in text else "no",
        "hour (UTC)": f"{created.hour:02d}:00" if created else "unknown",
        "weekday": created.strftime("%a") if created else "unknown",
    }


def _median(values: Iterable[float]) -> float:
    vals = list(values)
    return statistics.median(vals) if vals else 0.0


def feature_table(rows: list[Mapping], min_count: int = 5) -> dict[str, list[tuple[str, int, float]]]:
    """For each feature, the median score of tweets with each value."""
    buckets: dict[str, dict[str, list[float]]] = defaultdict(lambda: defaultdict(list))
    for r in rows:
        s = score(r)
        for name, value in features(r).items():
            buckets[name][value].append(s)
    out = {}
    for name, values in buckets.items():
        table = [(v, len(scores), _median(scores)) for v, scores in values.items() if len(scores) >= min_count]
        out[name] = sorted(table, key=lambda t: t[2], reverse=True)
    return out


# -- report -----------------------------------------------------------------
def _clip(text: str | None, n: int = 140) -> str:
    t = " ".join((text or "").split())
    return t if len(t) <= n else t[: n - 1] + "…"


def _fmt(x: float | None, digits: int = 1) -> str:
    return "-" if x is None else f"{x:,.{digits}f}"


def build_report(store, *, account: str = "", days: int = 7, top: int = 15) -> str:
    now = datetime.now(timezone.utc)
    since = (now - timedelta(days=days)).isoformat(timespec="seconds")
    rows = store.tweets("created_at >= ? AND is_retweet = 0", (since,))
    others = [r for r in rows if r["source"] != "own" and (r["author"] or "").lower() != account.lower()]
    quotes = [r for r in others if r["is_quote"]]
    originals = [r for r in others if not r["is_quote"] and not r["is_reply"]]
    by_id = {r["id"]: r for r in rows}

    out = [f"# Twitter bot report — {now:%Y-%m-%d %H:%M} UTC", ""]
    out.append(f"Window: last {days} days. Tweets analysed: {len(others)} "
               f"({len(quotes)} quote tweets, {len(originals)} originals).")
    out.append("")
    out.append("Score = weighted engagement (likes×1, reposts×2, quotes×3, replies×1.5, "
               "bookmarks×1.5) ÷ √followers. It rewards posts that beat their account's size.")
    out.append("")

    # Quote tweets vs originals
    out += ["## Quote tweets vs. original posts", "",
            "| Type | Count | Median score | Median engagement rate |", "|---|---|---|---|"]
    for label, group in (("Quote tweets", quotes), ("Originals", originals)):
        rates = [e for e in (engagement_rate(r) for r in group) if e is not None]
        out.append(f"| {label} | {len(group)} | {_fmt(_median(score(r) for r in group), 2)} | "
                   f"{_fmt(_median(rates) * 100 if rates else None, 2)}% |")
    out.append("")

    # Top quote tweets
    out += ["## Top quote tweets", "",
            "| Score | Likes | Quotes | Views | Author | Quote text | Quoting |", "|---|---|---|---|---|---|---|"]
    for r in sorted(quotes, key=score, reverse=True)[:top]:
        out.append(
            f"| {_fmt(score(r))} | {r['likes'] or 0:,} | {r['quotes'] or 0:,} | {r['views'] or 0:,} | "
            f"[@{r['author']}]({r['url']}) | {_clip(r['text']).replace('|', '/')} | "
            f"@{r['quoted_author'] or '?'}: {_clip(r['quoted_text'], 70).replace('|', '/')} |"
        )
    out.append("")

    # Did the quote outperform what it quoted?
    pairs = [(q, by_id[q["quoted_id"]]) for q in quotes if q["quoted_id"] in by_id]
    if pairs:
        wins = [(q, o) for q, o in pairs if weighted_engagement(q) > weighted_engagement(o)]
        out += ["## Quotes that beat the post they quoted", "",
                f"{len(wins)} of {len(pairs)} quote tweets (where we have the original) "
                "got more engagement than the original."
                + (" These are the angles to study:" if wins else ""), ""]
        for q, o in sorted(wins, key=lambda p: weighted_engagement(p[0]) / max(weighted_engagement(p[1]), 1),
                           reverse=True)[:top]:
            ratio = weighted_engagement(q) / max(weighted_engagement(o), 1)
            out.append(f"- **{ratio:.1f}×** [@{q['author']}]({q['url']}): “{_clip(q['text'])}” "
                       f"— quoting @{o['author']}: “{_clip(o['text'], 80)}”")
        out.append("")

    # Patterns
    if quotes:
        out += ["## What winning quote tweets have in common", "",
                "Median score by feature (values with at least 5 tweets).", ""]
        for name, table in feature_table(quotes).items():
            if len(table) < 2:
                continue
            cells = ", ".join(f"{v}: {_fmt(m, 2)} (n={n})" for v, n, m in table)
            out.append(f"- **{name}** — {cells}")
        out.append("")

    # Candidates to quote right now
    fresh = [r for r in originals if (hours_old(r, now) or 99) <= 12]
    if fresh:
        out += ["## Quote candidates right now", "",
                "Originals under 12 hours old, ranked by engagement per hour. Quoting early "
                "while a post is still climbing gives your quote the most reach.", "",
                "| Per hour | Age (h) | Quotes | Author | Text |", "|---|---|---|---|---|"]
        for r in sorted(fresh, key=lambda r: velocity(r, now) or 0, reverse=True)[:10]:
            out.append(f"| {_fmt(velocity(r, now), 0)} | {_fmt(hours_old(r, now))} | {r['quotes'] or 0:,} | "
                       f"[@{r['author']}]({r['url']}) | {_clip(r['text']).replace('|', '/')} |")
        out.append("")

    # Own account
    own = [r for r in rows if r["source"] == "own" or (account and (r["author"] or "").lower() == account.lower())]
    if own:
        out += [f"## Your account (@{account})", "",
                "| Score | Likes | Quotes | Views | Type | Text |", "|---|---|---|---|---|---|"]
        for r in sorted(own, key=score, reverse=True)[:top]:
            kind = "quote" if r["is_quote"] else ("reply" if r["is_reply"] else "post")
            out.append(f"| {_fmt(score(r))} | {r['likes'] or 0:,} | {r['quotes'] or 0:,} | {r['views'] or 0:,} | "
                       f"{kind} | [{_clip(r['text'], 100).replace('|', '/')}]({r['url']}) |")
        out.append("")

    return "\n".join(out)


def write_report(store, reports_dir: Path, **kwargs) -> Path:
    reports_dir.mkdir(parents=True, exist_ok=True)
    text = build_report(store, **kwargs)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M")
    path = reports_dir / f"report-{stamp}.md"
    path.write_text(text)
    (reports_dir / "latest.md").write_text(text)
    return path
