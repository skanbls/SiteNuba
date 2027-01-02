-- Tests de la migration 0053 : les jours lus avant la fonction qui rend les articles sont relus une fois. Données inventées.
\set ON_ERROR_STOP on
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
\ir ../migrations/0053_ventes_relues.sql
\ir ../migrations/0053_ventes_relues.sql

update public.profiles set active = true where email = 'theo@nuba.fr';
update public.cash_auto set function_url = 'https://projet-test.supabase.co/functions/v1/caisse' where id;
delete from vault.decrypted_secrets where name = 'zelty_api_key';
select vault.create_secret('zelty-cle-inventee', 'zelty_api_key') \gset ignore_
delete from public.cash_sync where true;
update public.stock_settings set out_from = public.service_day() - 3 where id;

-- Lus par l'ancienne fonction (sans articles), bien après leur fin : d−5 (avant la remise à zéro), d−3 et d−2.
-- La veille et le jour en cours : frais.
do $$
declare d date := public.service_day();
begin
  insert into public.cash_sync (day, status, requested_at, finished_at, zelty) values
    (d - 5, 'done', now() - interval '4 days', (((d - 4) + time '06:00') at time zone 'Europe/Paris'), '{"ok": true}'),
    (d - 3, 'done', now() - interval '2 days', (((d - 2) + time '06:00') at time zone 'Europe/Paris'), '{"ok": true}'),
    (d - 2, 'done', now() - interval '1 day', (((d - 1) + time '06:00') at time zone 'Europe/Paris'), '{"ok": true}'),
    (d - 1, 'done', now(), greatest(now() - interval '5 minutes', ((d + time '05:11') at time zone 'Europe/Paris')), '{"ok": true}'),
    (d, 'done', now(), now() - interval '10 minutes', '{"ok": true}');
  assert public.cash_sync_auto() = 0, 'tant que la fonction ne rend pas les articles : rien à relire';
  -- La nouvelle fonction a lu la veille et le jour en cours, avec leurs articles.
  update public.cash_sync set items = 12 where day in (d - 1, d);
end $$;

set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  d date := public.service_day();
  r jsonb := public.sales_overview(7);
begin
  assert r -> 'unread' = jsonb_build_array(d - 3, d - 2), 'jours à relire : ' || (r -> 'unread')::text;
end $$;
reset role;

do $$
declare d date := public.service_day();
begin
  assert public.cash_sync_auto() = 2, 'relus : les deux jours depuis la remise à zéro';
  assert (select array_agg(day order by requested_at) from public.cash_sync where status = 'queued') = array[d - 3, d - 2], 'le plus ancien d''abord';
  assert (select status from public.cash_sync where day = d - 5) = 'done', 'pas avant la remise à zéro';
  -- Relus avec les articles (même aucun) : plus rien à relire, pas de boucle.
  update public.cash_sync set status = 'done', items = 0, finished_at = now() - interval '2 hours' where day in (d - 3, d - 2);
  assert public.cash_sync_auto() = 0, 'relus une seule fois';
  assert not has_function_privilege('anon', 'public.cash_sync_auto()', 'execute'), 'cash_sync_auto : interne';
  assert has_function_privilege('anon', 'public.sales_overview(integer)', 'execute'), 'ventes lisibles sur l''iPad';
end $$;

-- Nettoyage
delete from public.cash_sync where true;
delete from vault.decrypted_secrets where name = 'zelty_api_key';
