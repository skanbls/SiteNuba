-- Tests de la migration 0037 : la base garde le dernier appel de la fonction « caisse » et la réponse de Supabase.
\set ON_ERROR_STOP on
\set boss   '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo   '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Le test de relance a recollé la 0035 (ancienne façon d'appeler) : la 0037 se colle après, comme chez le gérant.
\ir ../migrations/0037_caisse_diagnostic.sql
delete from public.profile_rights where area = 'caisse';
delete from public.cash_sync where true;
update public.cash_auto set function_url = 'https://projet-test.supabase.co/functions/v1/caisse', last_kick = null, last_kick_at = null where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
insert into vault.decrypted_secrets (name, decrypted_secret) values ('zelty_api_key', 'cle-zelty-test');
delete from net.sent where true;
delete from net._http_response where true;

-- 1. Un équipier ne lit pas le diagnostic ; ni une session sans compte
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.cash_auto_check(null); raise exception 'TEST: un équipier a lu le diagnostic';
  exception when insufficient_privilege then null; end;
end $$;
set role anon;
set request.jwt.claims = '';
do $$ begin
  begin perform public.cash_auto_check(null); raise exception 'TEST: une session sans compte a lu le diagnostic';
  exception when insufficient_privilege then null; end;
end $$;

-- 2. « Lire ce jour » : la base appelle la fonction et note le numéro de la demande
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare
  d date := public.service_day() - 1;
  r jsonb;
  c jsonb;
begin
  r := public.cash_sync_request(d, true);
  assert (r ->> 'kicked')::boolean, 'fonction appelée : ' || r::text;
  c := public.cash_auto_check(d);
  assert (c ->> 'net')::boolean and c ->> 'kicked_at' is not null, 'appel noté : ' || c::text;
  assert c -> 'response' = 'null'::jsonb or c -> 'response' is null, 'pas encore de réponse : ' || c::text;
  assert c -> 'sync' ->> 'status' = 'queued', 'le jour attend : ' || c::text;
end $$;
reset role;
do $$ begin
  assert (select last_kick from public.cash_auto) = (select max(id) from net.sent), 'numéro de la demande gardé';
  assert (select url from net.sent order by id desc limit 1) = 'https://projet-test.supabase.co/functions/v1/caisse', 'bonne adresse';
end $$;

-- 3. Supabase a répondu : la base rend le code et le texte, sans rien d'autre
insert into net._http_response (id, status_code, content, timed_out, error_msg)
  select last_kick, 401, '{"code":401,"message":"Missing authorization header"}', false, null from public.cash_auto;
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare c jsonb := public.cash_auto_check(public.service_day() - 1);
begin
  assert (c -> 'response' ->> 'status')::int = 401, 'code : ' || c::text;
  assert c -> 'response' ->> 'body' like '%Missing authorization header%', 'texte : ' || c::text;
  assert c::text not like '%cle-zelty-test%', 'jamais la clé';
  -- Sans jour : la réponse seulement.
  assert public.cash_auto_check(null) -> 'sync' = 'null'::jsonb, 'pas de jour : ' || public.cash_auto_check(null)::text;
end $$;

-- 4. Sans adresse, rien n'est appelé et le dernier appel reste
reset role;
update public.cash_auto set function_url = '' where id;
do $$
declare k bigint := (select last_kick from public.cash_auto);
begin
  assert not public._cash_kick(), 'rien à appeler';
  assert (select last_kick from public.cash_auto) = k, 'dernier appel gardé';
end $$;

-- 5. La 0037 se relance sans rien perdre
\ir ../migrations/0037_caisse_diagnostic.sql
do $$ begin
  assert (select last_kick from public.cash_auto) is not null, 'relance : appel gardé';
end $$;

-- Ménage
reset role;
reset request.jwt.claims;
delete from public.cash_sync where true;
update public.cash_auto set function_url = '', last_kick = null, last_kick_at = null where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
delete from net.sent where true;
delete from net._http_response where true;
