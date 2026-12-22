-- Keyword campaigns: find posts that mention a keyword and join in with a quote tweet or a
-- reply about the owner's link. Replies are never posted without the owner's tap.
create table if not exists public.tbb_campaigns (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  keyword text not null check (length(keyword) between 1 and 100),
  url text not null check (url ~ '^https?://'),
  mode text not null default 'quote' check (mode in ('quote', 'reply')),
  per_day int not null default 5 check (per_day between 1 and 10),
  pitch text not null default '',
  enabled boolean not null default true,
  last_run_at timestamptz
);
alter table public.tbb_campaigns enable row level security;

alter table public.tbb_drafts drop constraint if exists tbb_drafts_kind_check;
alter table public.tbb_drafts add constraint tbb_drafts_kind_check check (kind in ('quote', 'manual', 'reply'));
alter table public.tbb_drafts add column if not exists campaign_id uuid references public.tbb_campaigns (id) on delete set null;
alter table public.tbb_drafts add column if not exists topic text;
create index if not exists tbb_drafts_campaign on public.tbb_drafts (campaign_id, posted_at) where campaign_id is not null;

alter table public.tbb_settings alter column dry_run set default false;
