# Twitter bot (tbb)

A bot that watches Twitter/X around the clock, works out which posts do well (with a focus on
**quote tweets**), and posts for you from a queue under your own account. It talks to X
through [GetXAPI](https://getxapi.com). It is plain Python 3.11+ and needs no packages.

## What it does

Every 30 minutes (you can change this) the bot:

1. **Collects** posts:
   - It searches each of your watch topics twice: once for quote tweets (`filter:quote`) and once for original posts.
   - It reads the timelines of accounts you want to learn from, and your own timeline.
   - **Quote dives:** it takes the originals that are drawing the most quotes and pulls their top quote tweets, to see which angles win.
2. **Stores** every post in SQLite, with a new engagement snapshot each time it sees the post again. Over time this shows how fast each post grows.
3. **Reports** every 6 hours to `data/reports/latest.md`:
   - Quote tweets compared with original posts.
   - The top quote tweets, scored by engagement relative to the author's follower count, so small accounts that do well show up too.
   - Quote tweets that got **more engagement than the post they quoted**, and by how much.
   - What winning quote tweets have in common: length, questions, media, line breaks, hour of day, weekday.
   - **Quote candidates right now:** originals under 12 hours old that are still climbing. Quote these early.
   - How your own account's posts did.
4. **Posts** the next item in your queue, at least 90 minutes after the last post and no more than 8 posts a day.
   **Dry run is on by default.** Nothing is sent to X until you set `TWITTER_DRY_RUN=false`.

## Setup

```sh
cp .env.example .env    # then fill it in
```

| Variable | What it is |
|---|---|
| `TWITTER_GETXAPI_KEY` | Your GetXAPI key. It has its own name so it doesn't clash with `GETXAPI_KEY`, which the xvideo app uses. |
| `TWITTER_BOT_ACCOUNT` | The account to post as, without `@`. |
| `TWITTER_AUTH_TOKEN` | That account's `auth_token` cookie. Only needed for posting. |
| `TWITTER_WATCH_QUERIES` | Search queries separated by `\|`. Search operators work, for example `AI agents min_faves:200 lang:en`. |
| `TWITTER_WATCH_ACCOUNTS` | Accounts to learn from, separated by `\|`. |
| `TWITTER_DRY_RUN` | `true` (the default) logs what would be posted. Set it to `false` to post for real. |
| `TWITTER_DAILY_CALL_BUDGET` | The most API calls per day (default 1000, about $1). The bot stops reading when it reaches this. |

All the settings are listed in `.env.example`.

## Usage

```sh
python -m twitterbot collect                 # run one collection cycle now
python -m twitterbot report --print          # write and show the report
python -m twitterbot queue add "My take: …" --quote https://x.com/user/status/123
python -m twitterbot queue add "Agreed!" --reply-to 123 --not-before 2026-12-22T15:00:00Z
python -m twitterbot queue list
python -m twitterbot post                    # post the next due item (if pacing allows)
python -m twitterbot status                  # API calls used today, queue size
python -m twitterbot run                     # 24/7 mode: all of the above, forever
```

## Running it 24/7

The bot has to run on a machine that stays on. Use any always-on host: a small VPS, Railway,
Fly.io or a home server. Keep `data/` on persistent storage, because it holds the database,
the queue and the reports.

```sh
docker build -t twitterbot .
docker run -d --restart unless-stopped --env-file .env -v twitterbot-data:/data --name twitterbot twitterbot
docker logs -f twitterbot
```

## Costs

GetXAPI charges about $0.001 per read call and $0.002 per post. The defaults are 2 topics,
3 quote dives, your own timeline, and a cycle every 30 minutes. That comes to roughly
8 calls a cycle, or about 400 calls a day: around **$0.40 a day**.

## Tests

```sh
python -m unittest -v
```

## Caveats

- **Posting risk.** Posting with an `auth_token` cookie through a third-party API is not X's
  official API. X can rate-limit, lock or suspend accounts that post automatically.
  - Keep the pacing conservative.
  - Consider a dedicated sticky residential proxy (`TWITTER_PROXY`).
  - Mark the account as automated in X's settings.
- **The cookie is a full login.** Treat `TWITTER_AUTH_TOKEN` like a password, and never commit
  `.env`. Logging out of X in that browser makes the token invalid.
