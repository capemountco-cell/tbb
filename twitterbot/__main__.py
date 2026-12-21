"""Command line entry point.

    python -m twitterbot collect          one collection cycle
    python -m twitterbot report           write data/reports/latest.md
    python -m twitterbot queue add "text" --quote URL
    python -m twitterbot queue list
    python -m twitterbot post             post the next due queue item (if pacing allows)
    python -m twitterbot run              do all of the above forever (24/7 mode)
    python -m twitterbot status           API calls used today, queue size
"""
from __future__ import annotations

import argparse
import logging
import signal
import sys
import time
from datetime import datetime, timezone

from .analyze import write_report
from .collector import collect
from .config import Config
from .getxapi import GetXAPI
from .poster import add_to_queue, load_queue, post_next
from .store import Store

log = logging.getLogger("twitterbot")


def make(cfg: Config) -> tuple[GetXAPI, Store]:
    store = Store(cfg.db_path)
    api = GetXAPI(
        cfg.api_key,
        on_call=store.record_call,
        budget_check=lambda: store.calls_today() < cfg.daily_call_budget,
    )
    return api, store


def cmd_run(cfg: Config, api: GetXAPI, store: Store) -> None:
    stopping = False

    def stop(*_):
        nonlocal stopping
        stopping = True
        log.info("stopping after this cycle")

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    log.info("24/7 mode: collect every %d min, report every %d h, dry_run=%s, account=@%s",
             cfg.collect_interval_minutes, cfg.report_interval_hours, cfg.dry_run, cfg.account or "?")
    last_report = 0.0
    while not stopping:
        started = time.monotonic()
        try:
            stats = collect(cfg, api, store)
            log.info("collected %d tweets (%d errors); %d API calls today",
                     stats["tweets"], stats["errors"], store.calls_today())
            if time.time() - last_report >= cfg.report_interval_hours * 3600:
                path = write_report(store, cfg.reports_dir, account=cfg.account)
                log.info("report written: %s", path)
                last_report = time.time()
        except Exception:  # keep the loop alive no matter what
            log.exception("collection cycle failed")

        # Check the posting queue every minute until the next collection.
        next_collect = started + cfg.collect_interval_minutes * 60
        while not stopping and time.monotonic() < next_collect:
            try:
                post_next(cfg, api, store)
            except SystemExit as e:
                log.error("%s", e)
            except Exception:
                log.exception("posting failed")
            for _ in range(60):
                if stopping or time.monotonic() >= next_collect:
                    break
                time.sleep(1)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="twitterbot", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("-v", "--verbose", action="store_true")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("collect")
    rp = sub.add_parser("report")
    rp.add_argument("--days", type=int, default=7)
    rp.add_argument("--print", action="store_true", help="also print the report")
    sub.add_parser("post")
    sub.add_parser("run")
    sub.add_parser("status")
    q = sub.add_parser("queue")
    qsub = q.add_subparsers(dest="qcmd", required=True)
    qa = qsub.add_parser("add")
    qa.add_argument("text")
    qa.add_argument("--quote", help="tweet URL or ID to quote")
    qa.add_argument("--reply-to", help="tweet ID to reply to")
    qa.add_argument("--not-before", help="ISO time, e.g. 2026-12-22T14:00:00Z")
    qsub.add_parser("list")
    args = parser.parse_args(argv)

    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    cfg = Config.from_env()

    if args.cmd == "queue":
        if args.qcmd == "add":
            item = add_to_queue(cfg.queue_path, args.text, quote=args.quote, reply_to=args.reply_to,
                                not_before=args.not_before)
            print(f"queued {item['id']}")
        else:
            store = Store(cfg.db_path)
            for item in load_queue(cfg.queue_path):
                status = store.post_status(item["id"]) or "pending"
                extra = f" quote={item['quote_tweet_url']}" if item.get("quote_tweet_url") else ""
                print(f"{item['id']}  {status:8}  {item['text'][:80]!r}{extra}")
        return 0

    if args.cmd == "report":
        store = Store(cfg.db_path)
        path = write_report(store, cfg.reports_dir, account=cfg.account, days=args.days)
        print(f"wrote {path}")
        if args.print:
            print(path.read_text())
        return 0

    if args.cmd == "status":
        store = Store(cfg.db_path)
        pending = [i for i in load_queue(cfg.queue_path) if store.post_status(i["id"]) is None]
        print(f"API calls today (UTC {datetime.now(timezone.utc):%Y-%m-%d}): "
              f"{store.calls_today()} / {cfg.daily_call_budget}")
        print(f"tweets stored: {len(store.tweets())}; queue pending: {len(pending)}; dry_run: {cfg.dry_run}")
        return 0

    cfg.require_api_key()
    api, store = make(cfg)
    if args.cmd == "collect":
        print(collect(cfg, api, store))
    elif args.cmd == "post":
        print(post_next(cfg, api, store) or "nothing to post right now")
    elif args.cmd == "run":
        cmd_run(cfg, api, store)
    return 0


if __name__ == "__main__":
    sys.exit(main())
