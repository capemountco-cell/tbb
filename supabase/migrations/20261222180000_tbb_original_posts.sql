-- The bot's own posts: "海外で話題" style explainers of English posts that are taking off,
-- written for Japanese fans. Spread evenly over the day.
alter table public.tbb_settings
  add column if not exists originals_per_day int not null default 4 check (originals_per_day between 0 and 24);

alter table public.tbb_drafts drop constraint if exists tbb_drafts_kind_check;
alter table public.tbb_drafts add constraint tbb_drafts_kind_check check (kind in ('quote', 'manual', 'reply', 'original'));
