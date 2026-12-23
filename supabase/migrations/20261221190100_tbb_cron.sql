-- tbb: cron secret (generated here, kept in Vault; tbb_auth keeps only its SHA-256) and schedules.
do $$
declare s text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if not exists (select 1 from vault.secrets where name = 'tbb_cron_secret') then
    perform vault.create_secret(s, 'tbb_cron_secret', 'tbb: x-cron-secret for tbb-api cron calls');
    insert into public.tbb_auth (kind, token_hash)
    values ('cron', encode(extensions.digest(s, 'sha256'), 'hex'))
    on conflict (kind) do update set token_hash = excluded.token_hash;
  end if;
end $$;

-- Every 5 minutes: post anything due; collect/report/draft when the collect interval has passed.
select cron.schedule('tbb-cycle', '*/5 * * * *', $cron$
  select net.http_post(
    url := 'https://qxicmbqqyedtggaowvrr.supabase.co/functions/v1/tbb-api/cron',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret',
      (select decrypted_secret from vault.decrypted_secrets where name = 'tbb_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 150000);
$cron$);

select cron.schedule('tbb-prune', '41 4 * * *', 'select public.tbb_prune()');
