-- Reach guard: every hour, compare the views on our recent posts with the day before.
-- If views collapse to near zero (a sign X is limiting the account), slow posting down
-- and log a warning the app shows in Activity. Two warnings in a row pause the bot.
create or replace function public.tbb_reach_guard() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  recent_n int; recent_med numeric; base_n int; base_med numeric;
  s record; already int; out jsonb; followers int;
begin
  -- Posts 2 to 8 hours old have had time to collect views.
  select count(*), percentile_cont(0.5) within group (order by coalesce(t.views, 0))
    into recent_n, recent_med
  from tbb_drafts d join tbb_tweets t on t.id = d.posted_tweet_id
  where d.status = 'posted' and d.posted_at between now() - interval '8 hours' and now() - interval '2 hours';

  select count(*), percentile_cont(0.5) within group (order by coalesce(t.views, 0))
    into base_n, base_med
  from tbb_drafts d join tbb_tweets t on t.id = d.posted_tweet_id
  where d.status = 'posted' and d.posted_at between now() - interval '32 hours' and now() - interval '8 hours';

  select author_followers into followers from tbb_tweets where source = 'own' order by last_seen desc limit 1;
  out := jsonb_build_object('followers', followers, 'recent_posts', recent_n, 'recent_median_views', recent_med,
                            'baseline_posts', base_n, 'baseline_median_views', base_med);

  if recent_n >= 6 and base_n >= 6 and base_med >= 4 and recent_med <= greatest(1, base_med * 0.2) then
    select * into s from tbb_settings where id = 1;
    select count(*) into already from tbb_runs
      where kind = 'error' and summary->>'stage' = 'reach' and ts > now() - interval '6 hours';
    if already >= 1 then
      update tbb_settings set paused = true, updated_at = now() where id = 1;
      out := out || jsonb_build_object('action', 'paused');
    else
      update tbb_settings set min_gap_minutes = least(greatest(s.min_gap_minutes * 2, 30), 240), updated_at = now() where id = 1;
      out := out || jsonb_build_object('action', 'slowed', 'min_gap_minutes', least(greatest(s.min_gap_minutes * 2, 30), 240));
    end if;
    insert into tbb_runs (kind, summary) values ('error', jsonb_build_object('stage', 'reach',
      'error', format('Views on recent posts dropped to %s (was %s). X may be limiting the account, so the bot %s.',
        recent_med, base_med, case when already >= 1 then 'paused itself' else 'slowed down' end)) || out);
  end if;
  insert into tbb_runs (kind, summary) values ('reach', out);
  return out;
end $$;

select cron.unschedule('tbb-reach-guard') where exists (select 1 from cron.job where jobname = 'tbb-reach-guard');
select cron.schedule('tbb-reach-guard', '17 * * * *', 'select public.tbb_reach_guard()');
