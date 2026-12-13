-- Tests de la migration 0038 : la dernière demande est lue d'abord, et la fonction est rappelée tant que des jours attendent.
\set ON_ERROR_STOP on
reset role;
reset request.headers;
reset request.jwt.claims;
-- Le test de relance a recollé la 0035 : la 0037 puis la 0038 se collent après, comme chez le gérant.
\ir ../migrations/0037_caisse_diagnostic.sql
\ir ../migrations/0038_caisse_file.sql
delete from public.cash_sync where true;
update public.cash_auto set function_url = 'https://projet-test.supabase.co/functions/v1/caisse', last_kick = null, last_kick_at = null where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
insert into vault.decrypted_secrets (name, decrypted_secret) values ('zelty_api_key', 'cle-zelty-test');
delete from net.sent where true;

-- Trois jours mis en attente par la relecture de chaque heure, puis « Lire ce jour » sur un quatrième
insert into public.cash_sync (day, status, requested_at, tries) values
  (public.service_day() - 4, 'queued', now() - interval '5 minutes', 0),
  (public.service_day() - 3, 'queued', now() - interval '5 minutes', 0),
  (public.service_day() - 2, 'queued', now() - interval '5 minutes', 0),
  (public.service_day() - 10, 'queued', now(), 0);

-- (Comme la fonction Edge ; les droits de la clé de service sont vérifiés par le test de la caisse.)
create temp table t_jobs (n int, days date[]);
do $$
declare
  b jsonb := public.cash_sync_batch(3);
  d date[] := array(select (j ->> 'day')::date from jsonb_array_elements(b -> 'jobs') j);
begin
  assert array_length(d, 1) = 3, 'trois jours : ' || b::text;
  assert public.service_day() - 10 = any(d), 'la dernière demande passe d''abord : ' || d::text;
  insert into t_jobs values (1, d);
end $$;

-- La fonction rend compte : un jour attend encore, elle est rappelée
do $$
declare
  d date[] := (select days from t_jobs where n = 1);
  k bigint := (select count(*) from net.sent);
begin
  perform public.cash_sync_done(jsonb_build_object('results', (
    select jsonb_agg(jsonb_build_object('day', x, 'zelty', '{"ok": true, "ca_ttc": 10, "payments": []}'::jsonb, 'yavin', '{"ok": false, "skipped": true}'::jsonb))
    from unnest(d) x)));
  assert (select count(*) from public.cash_sync where status = 'done') = 3, 'trois jours lus';
  assert (select count(*) from net.sent) = k + 1, 'fonction rappelée pour le dernier jour';
  assert (select url from net.sent order by id desc limit 1) = 'https://projet-test.supabase.co/functions/v1/caisse', 'bonne adresse';
end $$;

-- Le dernier jour est pris ; ensuite plus rien n'attend : pas de nouvel appel
do $$
declare
  b jsonb := public.cash_sync_batch(3);
  k bigint := (select count(*) from net.sent);
begin
  assert jsonb_array_length(b -> 'jobs') = 1 and (b -> 'jobs' -> 0 ->> 'day')::date = public.service_day() - 4, 'le jour restant : ' || b::text;
  perform public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(jsonb_build_object(
    'day', public.service_day() - 4, 'zelty', '{"ok": false, "error": "clé refusée (401)"}'::jsonb, 'yavin', '{"ok": false, "skipped": true}'::jsonb))));
  assert (select status from public.cash_sync where day = public.service_day() - 4) = 'error', 'jour en erreur noté';
  assert (select count(*) from net.sent) = k, 'rien n''attend : pas de rappel';
end $$;

-- Un jour qui a déjà échoué 5 fois ne relance pas la fonction
reset role;
insert into public.cash_sync (day, status, requested_at, tries) values (public.service_day() - 20, 'queued', now(), 5);
do $$
declare k bigint := (select count(*) from net.sent);
begin
  perform public.cash_sync_done('{"results": []}');
  assert (select count(*) from net.sent) = k, 'pas de rappel sans fin';
end $$;

-- La 0038 se relance sans erreur
reset role;
\ir ../migrations/0038_caisse_file.sql

-- Ménage
reset role;
delete from public.cash_sync where true;
delete from public.cash_closings where day in (public.service_day() - 2, public.service_day() - 3, public.service_day() - 4, public.service_day() - 10);
update public.cash_auto set function_url = '', last_kick = null, last_kick_at = null, zelty_ok_at = null, zelty_error = '' where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
delete from net.sent where true;
