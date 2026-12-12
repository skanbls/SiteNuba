-- Tests de la migration 0035 : fermeture de caisse automatique (Zelty, Yavin). Montants et clés inventés.
\set ON_ERROR_STOP on
\set boss   '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo   '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
update public.profiles set active = true where email in ('theo@nuba.fr', 'ines@nuba.fr');
delete from public.profile_rights where area = 'caisse';
delete from public.cash_closings where true;
delete from public.cash_sync where true;
update public.cash_auto set function_url = '', usual_float = null, tips_in_amount = false, method_kinds = '{}', yavin_serials = '{}',
  zelty_methods = '[]', yavin_terminals = '[]' where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_closing = true where true;
delete from public.email_outbox where kind = 'fermeture_caisse';
delete from net.sent where true;
create temp table t_auto as select public.service_day() as d, null::text as ticket;
grant select, update on t_auto to anon, authenticated, service_role;

-- 0. Les paiements rangés par sorte : le réglage d'abord, sinon ce que le nom laisse deviner
do $$
declare k jsonb := public._cash_kinds('{"payments": [{"id": "1", "amount": 200, "guess": "cash"}, {"id": "2", "amount": 650.5, "guess": "card"},
                                                      {"id": "3", "amount": 50, "guess": "meal_card"}, {"id": "4", "amount": 100, "guess": "meal_paper"},
                                                      {"id": "5", "amount": 20, "guess": "bizarre"}, {"id": "6", "amount": "abc"}]}', '{"4": "cheque"}');
begin
  assert (k ->> 'cash')::numeric = 200 and (k ->> 'card')::numeric = 650.5 and (k ->> 'meal_card')::numeric = 50
     and (k ->> 'meal_paper')::numeric = 0 and (k ->> 'cheque')::numeric = 100 and (k ->> 'other')::numeric = 20, 'sortes : ' || k::text;
  assert (public._cash_kinds(null, null) ->> 'cash')::numeric = 0, 'rien lu';
end $$;

-- 1. Pas encore réglée : la fermeture reste manuelle
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.cash_sync_request(null, false);
  assert not (r ->> 'configured')::boolean and not (r ->> 'queued')::boolean, 'rien à lire : ' || r::text;
  assert not (public.cash_closing_get(null) -> 'auto' ->> 'configured')::boolean, 'l''écran le sait';
  begin perform public.cash_auto_setup('https://projet-test.supabase.co/functions/v1/caisse'); raise exception 'TEST: un équipier a réglé la caisse';
  exception when insufficient_privilege then null; end;
  begin perform public.cash_auto_status(null); raise exception 'TEST: un équipier a lu le réglage';
  exception when insufficient_privilege then null; end;
  begin perform public.cash_auto_save('{"usual_float": 1}'); raise exception 'TEST: un équipier a changé le fond habituel';
  exception when insufficient_privilege then null; end;
  begin perform public.cash_sync_batch(); raise exception 'TEST: un équipier a pris les clés';
  exception when insufficient_privilege then null; end;
  begin perform public.cash_sync_done('{}'); raise exception 'TEST: un équipier a écrit une lecture';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.cash_sync; raise exception 'TEST: un équipier lit les lectures';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.cash_auto; raise exception 'TEST: un équipier lit le réglage';
  exception when insufficient_privilege then null; end;
end $$;

-- 2. Le gérant règle l'adresse de la fonction ; les clés sont mises au coffre (dans Supabase, jamais dans l'appli)
set request.jwt.claims = :boss;
do $$ begin
  begin perform public.cash_auto_setup('https://pirate.example/functions/v1/caisse'); raise exception 'TEST: adresse étrangère acceptée';
  exception when invalid_parameter_value then null; end;
  perform public.cash_auto_setup('https://projet-test.supabase.co/functions/v1/caisse');
  assert not (public.cash_auto_status(null) ->> 'configured')::boolean and not (public.cash_auto_status(null) ->> 'zelty_key')::boolean, 'pas encore de clé';
end $$;
reset role;
select vault.create_secret('zelty-cle-inventee', 'zelty_api_key') \gset ignore_
select vault.create_secret('yavin-cle-inventee', 'yavin_api_key') \gset ignore_
set role authenticated;
do $$
declare s jsonb := public.cash_auto_status(null);
begin
  assert (s ->> 'configured')::boolean and (s ->> 'zelty_key')::boolean and (s ->> 'yavin_key')::boolean, 'prête : ' || s::text;
  assert s::text not like '%cle-inventee%', 'le réglage ne montre jamais les clés';
end $$;

-- 3. Théo ouvre la fermeture : une lecture est demandée, une seule
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.cash_sync_request(null, false);
  assert (r ->> 'queued')::boolean and (r ->> 'kicked')::boolean, 'demandée : ' || r::text;
  assert not (public.cash_sync_request(null, true) ->> 'queued')::boolean, 'pas deux fois de suite';
  assert public.cash_closing_get(null) -> 'auto' ->> 'status' = 'queued' and (public.cash_closing_get(null) -> 'auto' ->> 'pending')::boolean, 'l''écran attend';
  begin perform public.cash_sync_request((select d - 1 from t_auto), false); raise exception 'TEST: un équipier a lu un autre jour';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ begin
  assert (select count(*) from net.sent where url = 'https://projet-test.supabase.co/functions/v1/caisse') = 1, 'la fonction est appelée une fois';
end $$;

-- 4. La fonction prend le travail, avec les clés et la fenêtre du jour de service
set role service_role;
do $$
declare b jsonb := public.cash_sync_batch(3);
begin
  assert jsonb_array_length(b -> 'jobs') = 1 and (b -> 'jobs' -> 0 ->> 'day')::date = (select d from t_auto), 'le jour : ' || b::text;
  assert b -> 'jobs' -> 0 ->> 'from_local' = (select d from t_auto)::text || ' 05:00:00', 'à partir de 5 h';
  assert (b -> 'jobs' -> 0 ->> 'until_local')::timestamp <= ((select d from t_auto) + 1) + time '05:00', 'pas après la fin du jour';
  assert b ->> 'zelty_key' = 'zelty-cle-inventee' and b ->> 'yavin_key' = 'yavin-cle-inventee', 'les clés';
  assert jsonb_array_length(public.cash_sync_batch(3) -> 'jobs') = 0, 'pas deux fois le même travail';
  perform public.cash_sync_done(jsonb_build_object(
    'results', jsonb_build_array(jsonb_build_object('day', (select d from t_auto),
      'zelty', '{"ok": true, "ca_ttc": 1000, "ca_ht": 900, "tickets": 31, "covers": 40, "open_orders": 1, "z_number": "Z-12",
                 "payments": [{"id": "1", "name": "Espèces", "amount": 200, "guess": "cash"}, {"id": "2", "name": "CB", "amount": 650, "guess": "card"},
                              {"id": "3", "name": "Swile", "amount": 50, "guess": "meal_card"}, {"id": "4", "name": "Ticket resto", "amount": 100, "guess": "meal_paper"}],
                 "diag": {"order_keys": ["id", "price", "transactions"]}}'::jsonb,
      'yavin', '{"ok": true, "total": 705, "gifts": 5, "count": 20, "refunds": 0, "card": 655, "meal": 50, "other": 0,
                 "by_scheme": {"CB": 655, "CONECS": 50}, "terminals": ["SN-1"]}'::jsonb)),
    'methods', '[{"id": "1", "name": "Espèces", "guess": "cash"}, {"id": "2", "name": "CB", "guess": "card"}, {"id": "3", "name": "Swile", "guess": "meal_card"},
                 {"id": "4", "name": "Ticket resto", "guess": "meal_paper"}]'::jsonb,
    'terminals', '["SN-1"]'::jsonb));
end $$;
reset role;
do $$ begin
  assert (select status from public.cash_sync where day = (select d from t_auto)) = 'done', 'lue';
  assert (select jsonb_array_length(zelty_methods) from public.cash_auto) = 4 and (select yavin_terminals from public.cash_auto) = '["SN-1"]', 'moyens et terminaux';
  assert (select zelty ? 'diag' from public.cash_sync where day = (select d from t_auto)) is false
     and (select diag -> 'zelty' ->> 'order_keys' from public.cash_sync where day = (select d from t_auto)) is not null, 'la forme à part';
end $$;

-- 5. Théo ne compte que les espèces ; le reste est lu
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  r jsonb := public.cash_closing_get(null);
  c jsonb;
begin
  assert (r -> 'auto' -> 'zelty' -> 'kinds' ->> 'cash')::numeric = 200 and (r -> 'auto' -> 'yavin' ->> 'total')::numeric = 705, 'l''écran voit Zelty et Yavin : ' || r::text;
  assert not (r -> 'auto' ->> 'pending')::boolean and (r -> 'auto' ->> 'age')::numeric < 60, 'lecture finie, toute fraîche';
  assert r -> 'auto' -> 'zelty' -> 'diag' is null, 'sans la forme des réponses';
  r := public.save_cash_closing(null, '{"cash_counts": {"5000": 5, "2000": 5}}', false);
  c := r -> 'closing';
  assert (c ->> 'z_total')::numeric = 1000 and (c ->> 'z_cash')::numeric = 200 and (c ->> 'z_card')::numeric = 650 and (c ->> 'z_meal')::numeric = 150
     and (c ->> 'z_meal_card')::numeric = 50 and (c ->> 'z_tickets')::int = 31 and (c ->> 'z_covers')::int = 40 and c ->> 'z_number' = 'Z-12'
     and (c ->> 'tpe_total')::numeric = 705 and (c ->> 'tips')::numeric = 5 and (c ->> 'card_gap')::numeric = 5
     and (c ->> 'cash_counted')::numeric = 350 and c -> 'z_detail' is not null, 'brouillon rempli par Zelty et Yavin : ' || c::text;
  -- Pas de fond de la veille ni de fond habituel : il faut l'indiquer.
  begin perform public.save_cash_closing(null, c, true); raise exception 'TEST: clôture sans fond de caisse';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
end $$;
-- Le gérant donne le fond habituel ; Théo clôture sans rien d'autre (l'écart du terminal ne bloque pas)
set request.jwt.claims = :boss;
do $$ begin
  assert (public.cash_auto_save('{"usual_float": 150}') ->> 'usual_float')::numeric = 150, 'fond habituel';
end $$;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.cash_closing_get(null);
  assert (r ->> 'previous_float')::numeric = 150 and (r ->> 'usual_float')::numeric = 150, 'le fond se préremplit';
  r := public.save_cash_closing(null, '{"cash_counts": {"5000": 5, "2000": 5}}', true);
  assert r -> 'closing' ->> 'status' = 'closed' and (r -> 'closing' ->> 'float_start')::numeric = 150 and (r -> 'closing' ->> 'float_end')::numeric = 150
     and (r -> 'closing' ->> 'cash_gap')::numeric = 0 and (r -> 'closing' ->> 'bank_deposit')::numeric = 200, 'clôturée : ' || r::text;
end $$;
reset role;
do $$
declare b text := (select body from public.email_outbox where kind = 'fermeture_caisse' order by id desc limit 1);
begin
  assert b like '%Chiffres lus dans Zelty et Yavin.%31 tickets%titres-restaurant 150,00 €%Terminal Yavin : 705,00 € · pourboires CB 5,00 €%Écart espèces : 0,00 € · écart terminal Yavin : +5,00 €%Remise en banque : 200,00 €%',
    'récapitulatif : ' || coalesce(b, 'rien');
  assert (select subject from public.email_outbox where kind = 'fermeture_caisse' order by id desc limit 1) like 'Écart de caisse, %', 'l''écart du terminal est signalé';
end $$;

-- 6. Un écart d'espèces demande toujours une explication
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare
  y date := (select d - 1 from t_auto);
  r jsonb;
begin
  r := public.cash_sync_request(y, false);
  assert (r ->> 'queued')::boolean, 'le gérant lit la veille';
end $$;
reset role;
set role service_role;
do $$
declare b jsonb := public.cash_sync_batch(3);
begin
  assert jsonb_array_length(b -> 'jobs') = 1 and b -> 'jobs' -> 0 ->> 'until_local' = (select d from t_auto)::text || ' 05:00:00', 'la veille entière : ' || b::text;
  perform public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(jsonb_build_object('day', (select d - 1 from t_auto),
      'zelty', '{"ok": true, "ca_ttc": 500, "tickets": 12, "payments": [{"id": "1", "amount": 100, "guess": "cash"}, {"id": "2", "amount": 400, "guess": "card"}]}'::jsonb,
      'yavin', '{"ok": false, "error": "502"}'::jsonb))));
end $$;
reset role;
set role authenticated;
do $$
declare
  y date := (select d - 1 from t_auto);
  r jsonb;
begin
  r := public.cash_closing_get(y);
  assert r -> 'auto' ->> 'status' = 'error' and r -> 'auto' ->> 'error' = 'Yavin : 502' and r -> 'auto' -> 'yavin' = 'null'::jsonb, 'Yavin en erreur : ' || r::text;
  begin perform public.save_cash_closing(y, '{"float_start": 150, "float_end": 150, "cash_counts": {"5000": 4}}', true); raise exception 'TEST: un écart d''espèces sans explication';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  r := public.save_cash_closing(y, '{"float_start": 150, "float_end": 150, "cash_counts": {"5000": 4}, "note": "Erreur de rendu"}', true);
  assert (r -> 'closing' ->> 'cash_gap')::numeric = -50 and r -> 'closing' ->> 'tpe_total' is null and (r -> 'closing' ->> 'card_gap') is null, 'écart noté : ' || r::text;
end $$;
reset role;

-- 7. Une source qui échoue garde sa dernière lecture ; le réglage du gérant s'applique aussi aux jours clôturés
set role service_role;
do $$ begin
  perform public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(jsonb_build_object('day', (select d from t_auto),
      'zelty', '{"ok": false, "error": "429 trop de demandes"}'::jsonb, 'yavin', '{"ok": false, "error": "clé refusée"}'::jsonb))));
end $$;
reset role;
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare
  s jsonb;
  c public.cash_closings;
begin
  s := public.cash_auto_status((select d from t_auto));
  assert s -> 'day' ->> 'status' = 'error' and (s -> 'day' -> 'zelty' ->> 'ca_ttc')::numeric = 1000 and s ->> 'yavin_error' = 'clé refusée', 'dernière lecture gardée : ' || s::text;
  s := public.cash_auto_save('{"tips_in_amount": true, "method_kinds": {"4": "cheque", "bad key!": "cash", "2": "pirate"}, "serials": ["SN-1", "x", "SN-1"]}');
  assert s -> 'method_kinds' = '{"4": "cheque"}'::jsonb and s -> 'serials' = '["SN-1"]'::jsonb, 'réglage nettoyé : ' || s::text;
  select * into c from public.cash_closings where day = (select d from t_auto);
  assert c.status = 'closed' and c.tpe_total = 700 and c.card_gap = 0 and c.z_meal = 50 and c.z_cheque = 100, 'recalculée : ' || row_to_json(c)::text;
end $$;

-- 8. Sur l'iPad, par code PIN : la lecture du jour seulement
set request.jwt.claims = :boss;
update t_auto set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad caisse')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare
  tok text := (public.claim_kiosk((select ticket from t_auto))) ->> 'token';
  hugo uuid := (select (e ->> 'id')::uuid from jsonb_array_elements(public.kiosk_team(tok)) e where e ->> 'first_name' = 'Hugo');
begin
  begin perform public.cash_sync_request(null, false); raise exception 'TEST: un inconnu a demandé une lecture';
  exception when insufficient_privilege then null; end;
  update t_auto set ticket = (public.kiosk_login(tok, hugo, '8642')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_auto))::text, false) \gset ignore_
do $$
declare r jsonb;
begin
  r := public.cash_sync_request(null, true);
  assert (r ->> 'configured')::boolean, 'sur l''iPad aussi : ' || r::text;
  assert (public.cash_closing_get(null) -> 'auto' -> 'zelty' ->> 'ca_ttc')::numeric = 1000, 'l''iPad voit la lecture';
  begin perform public.cash_sync_request((select d - 1 from t_auto), false); raise exception 'TEST: l''iPad a lu un autre jour';
  exception when insufficient_privilege then null; end;
  begin perform public.cash_auto_status(null); raise exception 'TEST: l''iPad a lu le réglage';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
reset role;

-- 9. Toutes les heures : les trois jours précédents (la veille est relue : lue avant 5 h)
update public.cash_sync set status = 'done', finished_at = now() where day = (select d from t_auto);
update public.cash_sync set status = 'done', finished_at = (((select d from t_auto) + time '05:20') at time zone 'Europe/Paris') where day = (select d - 1 from t_auto);
delete from net.sent where true;
do $$ begin
  assert public.cash_sync_auto() = 2, 'avant-veille et jour d''avant : ' || (select string_agg(day || ' ' || status, ', ') from public.cash_sync);
  assert (select count(*) from public.cash_sync where status = 'queued') = 2 and (select count(*) from net.sent) = 1, 'une seule demande à la fonction';
  update public.cash_sync set status = 'done', finished_at = (((day + 1) + time '04:00') at time zone 'Europe/Paris') where day = (select d - 3 from t_auto);
  update public.cash_sync set status = 'error', finished_at = now() where day = (select d - 2 from t_auto);
  assert public.cash_sync_auto() = 1, 'le jour lu avant sa fin est relu, pas celui en erreur depuis peu';
end $$;

-- 10. Chaque jour terminé, pour « Ventes du jour »
update public.merc_sync set key_hash = sha256(convert_to('cle_caisse_auto', 'UTF8')), created_at = now() where id;
update public.cash_sync set status = 'done', zelty = '{"ok": true, "ca_ttc": 321.5, "tickets": 9, "covers": 12,
    "payments": [{"id": "1", "amount": 21.5, "guess": "cash"}, {"id": "2", "amount": 280, "guess": "card"}, {"id": "4", "amount": 20, "guess": "meal_paper"}]}'
  where day = (select d - 3 from t_auto);
set role anon;
do $$
declare
  r jsonb := public.closings_daily('cle_caisse_auto');
  y jsonb;
  z jsonb;
begin
  assert public.closings_daily('mauvaise') ->> 'error' = 'key', 'clé refusée';
  select e into y from jsonb_array_elements(r -> 'days') e where (e ->> 'day')::date = (select d - 1 from t_auto);
  select e into z from jsonb_array_elements(r -> 'days') e where (e ->> 'day')::date = (select d - 3 from t_auto);
  assert (y ->> 'ca_ttc')::numeric = 500 and (y ->> 'cash')::numeric = 100 and (y ->> 'card')::numeric = 400 and y ->> 'source' = 'zelty', 'la veille : ' || coalesce(y::text, r::text);
  assert (z ->> 'ca_ttc')::numeric = 321.5 and (z ->> 'meal_other')::numeric = 20 and (z ->> 'covers')::int = 12 and (z ->> 'tickets')::int = 9,
    'un jour sans fermeture : ' || coalesce(z::text, r::text);
  assert not exists (select 1 from jsonb_array_elements(r -> 'days') e where (e ->> 'day')::date >= (select d from t_auto)), 'pas le jour en cours';
end $$;
reset role;

-- Remise en état
delete from public.cash_closings where true;
delete from public.cash_sync where true;
update public.cash_auto set function_url = '', usual_float = null, tips_in_amount = false, method_kinds = '{}', yavin_serials = '{}',
  zelty_methods = '[]', yavin_terminals = '[]', zelty_error = '', yavin_error = '', zelty_ok_at = null, yavin_ok_at = null where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
delete from public.email_outbox where kind = 'fermeture_caisse';
delete from net.sent where true;
update public.merc_sync set key_hash = null, created_at = null where id;
update public.email_settings set enabled = false, sender_email = '' where true;
update public.kiosks set revoked_at = now() where revoked_at is null;
