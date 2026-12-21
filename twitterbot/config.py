"""Settings, read from environment variables (and an optional .env file).

Every variable is prefixed with TWITTER_ so it never collides with keys other
apps use (GETXAPI_KEY belongs to the xvideo app; this bot uses
TWITTER_GETXAPI_KEY).
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


def load_dotenv(path: str | os.PathLike = ".env") -> None:
    """Minimal .env loader: KEY=value lines, '#' comments. Real env wins."""
    p = Path(path)
    if not p.is_file():
        return
    for raw in p.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip().removeprefix("export ").strip()
        value = value.strip().strip('"').strip("'")
        os.environ.setdefault(key, value)


def _list(name: str) -> list[str]:
    raw = os.environ.get(name, "")
    # Separate items with "|" so search queries may contain commas and spaces.
    return [item.strip() for item in raw.split("|") if item.strip()]


def _bool(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _int(name: str, default: int) -> int:
    raw = os.environ.get(name, "").strip()
    return int(raw) if raw else default


@dataclass
class Config:
    api_key: str
    auth_token: str
    ct0: str
    account: str
    watch_queries: list[str] = field(default_factory=list)
    watch_accounts: list[str] = field(default_factory=list)
    dry_run: bool = True
    collect_interval_minutes: int = 30
    report_interval_hours: int = 6
    search_pages: int = 1
    quote_dives: int = 3
    daily_call_budget: int = 1000
    post_min_gap_minutes: int = 90
    max_posts_per_day: int = 8
    proxy: str = ""
    data_dir: Path = Path("data")

    @property
    def db_path(self) -> Path:
        return self.data_dir / "twitterbot.sqlite3"

    @property
    def queue_path(self) -> Path:
        return self.data_dir / "queue.json"

    @property
    def reports_dir(self) -> Path:
        return self.data_dir / "reports"

    @classmethod
    def from_env(cls) -> "Config":
        load_dotenv(os.environ.get("TWITTER_ENV_FILE", ".env"))
        return cls(
            api_key=os.environ.get("TWITTER_GETXAPI_KEY", "").strip(),
            auth_token=os.environ.get("TWITTER_AUTH_TOKEN", "").strip(),
            ct0=os.environ.get("TWITTER_CT0", "").strip(),
            account=os.environ.get("TWITTER_BOT_ACCOUNT", "").strip().lstrip("@"),
            watch_queries=_list("TWITTER_WATCH_QUERIES"),
            watch_accounts=[a.lstrip("@") for a in _list("TWITTER_WATCH_ACCOUNTS")],
            dry_run=_bool("TWITTER_DRY_RUN", True),
            collect_interval_minutes=_int("TWITTER_COLLECT_INTERVAL_MINUTES", 30),
            report_interval_hours=_int("TWITTER_REPORT_INTERVAL_HOURS", 6),
            search_pages=_int("TWITTER_SEARCH_PAGES", 1),
            quote_dives=_int("TWITTER_QUOTE_DIVES", 3),
            daily_call_budget=_int("TWITTER_DAILY_CALL_BUDGET", 1000),
            post_min_gap_minutes=_int("TWITTER_POST_MIN_GAP_MINUTES", 90),
            max_posts_per_day=_int("TWITTER_MAX_POSTS_PER_DAY", 8),
            proxy=os.environ.get("TWITTER_PROXY", "").strip(),
            data_dir=Path(os.environ.get("TWITTER_DATA_DIR", "data")),
        )

    def require_api_key(self) -> None:
        if not self.api_key:
            raise SystemExit(
                "TWITTER_GETXAPI_KEY is not set. Put your GetXAPI key in .env "
                "(see .env.example)."
            )
