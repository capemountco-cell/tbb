-- tbb: Twitter bot (quote-tweet analysis, OpenAI drafting, auto-posting) for the TBB iOS app.
-- Every table is service role only, reached through the tbb-api edge function; no client policies.

create table if not exists public.tbb_settings (
  id int primary key default 1 check (id = 1),
  account text not null default '',
  watch_queries text[] not null default array['AI min_faves:300 lang:en'],
  watch_accounts text[] not null default '{}',
  paused boolean not null default false,
  dry_run boolean not null default false,
  auto_post boolean not null default true,
  approval_window_minutes int not null default 30 check (approval_window_minutes between 0 and 1440),
  max_posts_per_day int not null default 24 check (max_posts_per_day between 0 and 200),
  min_gap_minutes int not null default 30 check (min_gap_minutes between 1 and 1440),
  collect_interval_minutes int not null default 30 check (collect_interval_minutes between 10 and 1440),
  drafts_per_cycle int not null default 3 check (drafts_per_cycle between 0 and 10),
  quote_dives int not null default 3 check (quote_dives between 0 and 10),
  daily_call_budget int not null default 1500 check (daily_call_budget between 0 and 100000),
  voice text not null default '',
  openai_model text not null default 'gpt-5-mini',
  last_collect_at timestamptz,
  last_report_at timestamptz,
  updated_at timestamptz not null default now()
);
insert into public.tbb_settings (id) values (1) on conflict do nothing;

-- SHA-256 hashes of the cron secret and of the paired app's device token.
create table if not exists public.tbb_auth (
  kind text primary key check (kind in ('cron', 'app')),
  token_hash text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.tbb_tweets (
  id text primary key,
  url text,
  author text,
  author_followers int,
  text text,
  lang text,
  created_at timestamptz,
  is_quote boolean not null default false,
  is_reply boolean not null default false,
  has_media boolean not null default false,
  quoted_id text,
  quoted_author text,
  quoted_text text,
  source text,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  likes int, retweets int, replies int, quotes int, views bigint, bookmarks int
);
create index if not exists tbb_tweets_created on public.tbb_tweets (created_at desc);
create index if not exists tbb_tweets_quoted on public.tbb_tweets (quoted_id);
create index if not exists tbb_tweets_author on public.tbb_tweets (lower(author));

create table if not exists public.tbb_snapshots (
  tweet_id text not null,
  ts timestamptz not null default now(),
  likes int, retweets int, replies int, quotes int, views bigint, bookmarks int
);
create index if not exists tbb_snapshots_tweet on public.tbb_snapshots (tweet_id, ts);

create table if not exists public.tbb_api_calls (
  id bigint generated always as identity primary key,
  ts timestamptz not null default now(),
  service text not null,          -- getxapi | openai
  path text not null,
  status int,
  tokens int
);
create index if not exists tbb_api_calls_ts on public.tbb_api_calls (ts);

create table if not exists public.tbb_drafts (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  kind text not null default 'quote' check (kind in ('quote', 'manual')),
  source_tweet_id text,
  source_url text,
  source_author text,
  source_text text,
  source_metrics jsonb not null default '{}',
  options jsonb not null default '[]',  -- [{text, angle}], best first
  chosen_index int not null default 0,
  final_text text,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'posting', 'posted', 'dry_run', 'skipped', 'failed', 'expired')),
  auto_post_at timestamptz,
  decided_by text check (decided_by in ('you', 'auto')),
  posting_at timestamptz,
  posted_at timestamptz,
  posted_tweet_id text,
  error text
);
create index if not exists tbb_drafts_status on public.tbb_drafts (status, created_at);
create unique index if not exists tbb_drafts_source_once on public.tbb_drafts (source_tweet_id) where source_tweet_id is not null;

create table if not exists public.tbb_reports (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  data jsonb not null
);

create table if not exists public.tbb_runs (
  id bigint generated always as identity primary key,
  ts timestamptz not null default now(),
  kind text not null,             -- collect | draft | post | report | error
  summary jsonb not null default '{}'
);
create index if not exists tbb_runs_ts on public.tbb_runs (ts desc);

do $$
declare t text;
begin
  foreach t in array array['tbb_settings','tbb_auth','tbb_tweets','tbb_snapshots','tbb_api_calls','tbb_drafts','tbb_reports','tbb_runs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format($c$comment on table public.%I is 'tbb: Twitter bot for the TBB iOS app. Service role only, via the tbb-api edge function; no client policies.'$c$, t);
  end loop;
end $$;

-- Keep the database small: drop old snapshots, calls and runs.
create or replace function public.tbb_prune() returns void language sql security definer set search_path = public as $$
  delete from public.tbb_snapshots where ts < now() - interval '14 days';
  delete from public.tbb_api_calls where ts < now() - interval '30 days';
  delete from public.tbb_runs where ts < now() - interval '14 days';
  delete from public.tbb_reports where created_at < now() - interval '30 days';
  delete from public.tbb_tweets where last_seen < now() - interval '60 days';
$$;
revoke all on function public.tbb_prune() from public, anon, authenticated;
