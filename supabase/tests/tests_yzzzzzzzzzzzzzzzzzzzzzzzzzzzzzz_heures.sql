-- Tests de la migration 0045 : compteur d'heures (contrat, absences, récupération, fermetures, ajustements, droits) et
-- caisse lue chaque jour (jour en cours, fermeture prête sans ouvrir l'écran). Personnes, heures et montants inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Le test d'avant a relancé la 0044, et celui de la relance la 0035 : on repasse la 0045, ce qui teste aussi sa relance.
\ir ../migrations/0045_compteur_heures_caisse.sql
update public.profiles set active = true where email = 'theo@nuba.fr';
update public.profiles set role = 'responsable' where email = 'theo@nuba.fr';
update public.profiles set active = true where first_name = 'Hugo';
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.hour_adjustments where true;
delete from public.hours_closed_days where true;

-- Trois semaines finies avant la semaine en cours : A, B, C ; W est le lundi de la semaine en cours.
create temp table t_h as
  select date_trunc('week', public.service_day()::timestamp)::date as w, public.service_day() as today,
         null::uuid as lina, null::uuid as noe, null::text as ticket, null::uuid as adj;
grant select, update on t_h to anon, authenticated, service_role;
update public.hours_bank_settings set start_on = (select w - 21 from t_h) where id;
insert into public.profiles (first_name, last_name, role, job, contract, weekly_hours, work_days, email, created_at)
  values ('Lina', 'Compteur', 'equipier', 'Salle', 'cdi', 35, 5, 'lina.compteur@nuba.fr', now() - interval '90 days');
-- Noé arrive le vendredi de la semaine A.
insert into public.profiles (first_name, last_name, role, job, contract, weekly_hours, work_days, email, created_at)
  values ('Noé', 'Compteur', 'equipier', 'Cuisine', 'cdd', 35, 5, 'noe.compteur@nuba.fr',
          (((select w - 17 from t_h) + time '10:00') at time zone 'Europe/Paris'));
update t_h set lina = (select id from public.profiles where email = 'lina.compteur@nuba.fr'),
               noe = (select id from public.profiles where email = 'noe.compteur@nuba.fr');

-- Un pointage : arrivée à l'heure de Paris, durée en heures, pause en minutes.
create function pg_temp.pt(p uuid, d date, t time, h numeric, pause int default 0) returns void language plpgsql as $$
declare
  v_in timestamptz := (d + t) at time zone 'Europe/Paris';
  v_id uuid;
begin
  insert into public.time_entries (profile_id, clock_in, clock_out, source)
    values (p, v_in, v_in + make_interval(mins => (h * 60)::int), 'manuel') returning id into v_id;
  if pause > 0 then
    insert into public.time_breaks (entry_id, started_at, ended_at) values (v_id, v_in + interval '2 hours', v_in + interval '2 hours' + make_interval(mins => pause));
  end if;
end $$;
create function pg_temp.abs(p uuid, a date, b date, r text, st text default 'approved', part text default 'full') returns void language sql as $$
  insert into public.leave_requests (profile_id, kind, start_date, end_date, status, reason, part) values (p, 'conge', a, b, st, r, part)
$$;

do $$
declare
  w date := (select w from t_h);
  lina uuid := (select lina from t_h);
  noe uuid := (select noe from t_h);
  a date := w - 21;
  b date := w - 14;
  c date := w - 7;
begin
  -- Semaine A : 5 jours de 8 h, dont le samedi de 20 h à 4 h, et une heure la nuit du dimanche au lundi (03 h – 04 h) : 41 h.
  perform pg_temp.pt(lina, a + 1, '11:00', 8);
  perform pg_temp.pt(lina, a + 2, '11:00', 8);
  perform pg_temp.pt(lina, a + 3, '11:00', 8);
  perform pg_temp.pt(lina, a + 4, '11:00', 8);
  perform pg_temp.pt(lina, a + 5, '20:00', 8);
  perform pg_temp.pt(lina, a + 7, '03:00', 1);
  -- Semaine B : congés du lundi au mercredi (le lundi ne compte pas : 2 jours), 3 × 7 h 30 avec 30 min de pause,
  -- une demande pas encore acceptée le dimanche.
  perform pg_temp.abs(lina, b, b + 2, 'conges_payes');
  perform pg_temp.abs(lina, b + 6, b + 6, 'conges_payes', 'pending');
  perform pg_temp.pt(lina, b + 3, '11:00', 7.5, 30);
  perform pg_temp.pt(lina, b + 4, '11:00', 7.5, 30);
  perform pg_temp.pt(lina, b + 5, '11:00', 7.5, 30);
  -- Semaine C : malade le mardi matin (demi-journée), travaille le mardi soir 3 h 30, récupération le mercredi,
  -- 7 h jeudi et vendredi, 5 h samedi, la Nuba fermée le dimanche.
  perform pg_temp.abs(lina, c + 1, c + 1, 'maladie', 'approved', 'am');
  perform pg_temp.pt(lina, c + 1, '18:00', 3.5);
  perform pg_temp.abs(lina, c + 2, c + 2, 'recuperation');
  perform pg_temp.pt(lina, c + 3, '11:00', 7);
  perform pg_temp.pt(lina, c + 4, '11:00', 7);
  perform pg_temp.pt(lina, c + 5, '11:00', 5);
  insert into public.hours_closed_days (day, note) values (c + 6, 'Fermeture test');
  -- Semaine en cours : congés mercredi et jeudi, 6 h mardi.
  perform pg_temp.abs(lina, w + 2, w + 3, 'conges_payes');
  perform pg_temp.pt(lina, w + 1, '11:00', 6);
  -- Noé : un pointage avant son arrivée (pas compté), puis vendredi, samedi et dimanche de la semaine A ;
  -- toute la semaine B en congés (plafonnée au contrat) ; rien en semaine C, sauf la fermeture du dimanche.
  perform pg_temp.pt(noe, a + 2, '11:00', 5);
  perform pg_temp.pt(noe, a + 4, '11:00', 7);
  perform pg_temp.pt(noe, a + 5, '11:00', 7);
  perform pg_temp.pt(noe, a + 6, '11:00', 7);
  perform pg_temp.abs(noe, b, b + 6, 'conges_payes');
end $$;

-- 1. Le calcul, semaine par semaine
do $$
declare
  w date := (select w from t_h);
  r jsonb := public._hours_bank((select lina from t_h));
  n jsonb := public._hours_bank((select noe from t_h));
  wk jsonb;
begin
  assert (r ->> 'tracked')::boolean and (r ->> 'start_on')::date = w - 21 and (r ->> 'started')::boolean, 'Lina suivie depuis A : ' || r::text;
  assert jsonb_array_length(r -> 'weeks') = 3, 'trois semaines finies : ' || (r -> 'weeks')::text;
  wk := r -> 'weeks' -> 2;
  assert (wk ->> 'week')::date = w - 21 and (wk ->> 'worked')::int = 41 * 60 and (wk ->> 'credit')::int = 0 and (wk ->> 'gap')::int = 360,
    'A : 41 h dont la nuit du dimanche : ' || wk::text;
  wk := r -> 'weeks' -> 1;
  assert (wk ->> 'worked')::int = 21 * 60 and (wk ->> 'credit')::int = 2 * 420 and (wk ->> 'gap')::int = 0,
    'B : pauses déduites, deux jours de congés (ni le lundi ni la demande en attente) : ' || wk::text;
  wk := r -> 'weeks' -> 0;
  assert (wk ->> 'worked')::int = 1350 and (wk ->> 'credit')::int = 210 + 420 and (wk ->> 'gap')::int = -120,
    'C : demi-journée de maladie et fermeture comptées, pas la récupération : ' || wk::text;
  assert (r ->> 'weeks_total')::int = 240 and (r ->> 'balance')::int = 240, '+4 h à récupérer : ' || r::text;
  assert (r -> 'current' ->> 'week')::date = w and (r -> 'current' ->> 'credit')::int = 840 and (r -> 'current' ->> 'expected')::int = 2100
     and (r -> 'current' ->> 'worked')::int = case when w + 1 <= (select today from t_h) then 360 else 0 end,
    'semaine en cours : ' || (r -> 'current')::text;
  assert (n ->> 'start_on')::date = w - 17, 'Noé commence à son arrivée : ' || n::text;
  assert (n -> 'weeks' -> 2 ->> 'worked')::int = 21 * 60 and (n -> 'weeks' -> 2 ->> 'credit')::int = 3 * 420 and (n -> 'weeks' -> 2 ->> 'gap')::int = 420,
    'A : avant son arrivée, ses jours comptent (pas le pointage) : ' || (n -> 'weeks' -> 2)::text;
  assert (n -> 'weeks' -> 1 ->> 'credit')::int = 2100 and (n -> 'weeks' -> 1 ->> 'gap')::int = 0, 'B : congés plafonnés au contrat';
  assert (n -> 'weeks' -> 0 ->> 'gap')::int = -2100 + 420 and (n ->> 'balance')::int = 420 - 1680, 'C : 28 h à rattraper (la fermeture compte pour tous)';
  assert not (public._hours_bank((select id from public.profiles where email = 'boss@nuba.fr')) ->> 'tracked')::boolean, 'pas de compteur pour le gérant';
end $$;

-- 2. Théo, responsable sans l'accès « Pointages » : son compteur seulement
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.hours_bank(null);
  assert r ->> 'first_name' = 'Théo' and not (r ->> 'can_edit')::boolean, 'son compteur : ' || (r - 'weeks')::text;
  begin perform public.hours_bank((select lina from t_h)); raise exception 'TEST: Théo a lu le compteur de Lina';
  exception when insufficient_privilege then null; end;
  begin perform public.hours_bank_team(); raise exception 'TEST: Théo a lu les compteurs';
  exception when insufficient_privilege then null; end;
  begin perform public.hours_adjust((select lina from t_h), 60, 'correction', 'x'); raise exception 'TEST: Théo a ajusté';
  exception when insufficient_privilege then null; end;
  begin perform public.hours_bank_start(current_date); raise exception 'TEST: Théo a changé le départ';
  exception when insufficient_privilege then null; end;
  begin perform public.hours_closed_day(current_date, true, ''); raise exception 'TEST: Théo a fermé la Nuba';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.hour_adjustments; raise exception 'TEST: la table des ajustements est lisible';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.hours_closed_days; raise exception 'TEST: la table des fermetures est lisible';
  exception when insufficient_privilege then null; end;
end $$;

-- 3. Avec l'accès « Pointages » : l'équipe, les ajustements
reset role;
insert into public.profile_rights (profile_id, area) select id, 'pointages' from public.profiles where email = 'theo@nuba.fr';
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  lina uuid := (select lina from t_h);
  t jsonb := public.hours_bank_team();
  p jsonb;
  r jsonb;
begin
  select e into p from jsonb_array_elements(t -> 'people') e where (e ->> 'profile_id')::uuid = lina;
  assert (p ->> 'balance')::int = 240 and p -> 'weeks' is null and p -> 'current' is not null, 'Lina dans l''équipe : ' || coalesce(p::text, t::text);
  assert not exists (select 1 from jsonb_array_elements(t -> 'people') e where e ->> 'first_name' = 'Sam'), 'pas le gérant';
  assert (t -> 'untracked') ? 'Hugo', 'Hugo, extra, sans compteur : ' || (t -> 'untracked')::text;
  assert (t ->> 'start_on')::date = (select w - 21 from t_h) and t -> 'closed_days' -> 0 ->> 'note' = 'Fermeture test', 'réglages : ' || (t - 'people')::text;
  r := public.hours_adjust(lina, 600, 'depart', 'Solde au départ');
  assert (r ->> 'balance')::int = 840 and (r ->> 'adjust_total')::int = 600 and r -> 'adjustments' -> 0 ->> 'by_name' = 'Théo', 'solde de départ : ' || (r - 'weeks')::text;
  r := public.hours_adjust(lina, -180, 'paiement', 'Payées en décembre');
  assert (r ->> 'balance')::int = 660, '3 h payées';
  update t_h set adj = (select (e ->> 'id')::uuid from jsonb_array_elements(r -> 'adjustments') e where e ->> 'kind' = 'paiement');
  begin perform public.hours_adjust(lina, 60, 'paiement', ''); raise exception 'TEST: des heures payées en plus';
  exception when invalid_parameter_value then null; end;
  begin perform public.hours_adjust(lina, 60, 'correction', ' '); raise exception 'TEST: une correction sans explication';
  exception when invalid_parameter_value then null; end;
  begin perform public.hours_adjust(lina, 0, 'depart', ''); raise exception 'TEST: zéro heure';
  exception when invalid_parameter_value then null; end;
  r := public.hours_adjust_delete((select adj from t_h));
  assert (r ->> 'balance')::int = 840, 'paiement retiré';
  -- La Nuba rouverte le dimanche de C : 7 h de plus à rattraper ; puis refermée.
  t := public.hours_closed_day((select w - 1 from t_h), false);
  assert (public.hours_bank(lina) ->> 'balance')::int = 840 - 420, 'sans la fermeture';
  t := public.hours_closed_day((select w - 1 from t_h), true, 'Fermeture test');
  -- Départ à la semaine B : la semaine A ne compte plus.
  t := public.hours_bank_start((select w - 14 from t_h));
  assert (public.hours_bank(lina) ->> 'balance')::int = 840 - 360, 'départ en B : ' || (public.hours_bank(lina) - 'weeks')::text;
  begin perform public.hours_bank_start(current_date - 800); raise exception 'TEST: départ trop ancien';
  exception when invalid_parameter_value then null; end;
  t := public.hours_bank_start((select w - 21 from t_h));
end $$;
reset role;

-- 4. Sur l'iPad (code PIN) : Lina voit son compteur, rien d'autre
set role authenticated;
set request.jwt.claims = :boss;
select public.set_member_pin((select lina from t_h), '4711') \gset ignore_
update t_h set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad compteur')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare tok text := (public.claim_kiosk((select ticket from t_h))) ->> 'token';
begin
  update t_h set ticket = (public.kiosk_login(tok, (select lina from t_h), '4711')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_h))::text, false) \gset ignore_
do $$
declare r jsonb := public.hours_bank(null);
begin
  assert r ->> 'first_name' = 'Lina' and (r ->> 'balance')::int = 840 and not (r ->> 'can_edit')::boolean, 'sur l''iPad : ' || (r - 'weeks')::text;
  begin perform public.hours_bank((select noe from t_h)); raise exception 'TEST: l''iPad a lu le compteur de Noé';
  exception when insufficient_privilege then null; end;
  begin perform public.hours_bank_team(); raise exception 'TEST: l''iPad a lu les compteurs';
  exception when insufficient_privilege then null; end;
  begin perform public.hours_adjust((select lina from t_h), 600, 'depart', ''); raise exception 'TEST: l''iPad a ajusté';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
do $$ begin
  begin perform public.hours_bank(null); raise exception 'TEST: un inconnu a lu un compteur';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 5. Un contrat à 0 h, un extra : pas de compteur ; les jours travaillés changent la valeur d'une absence
update public.profiles set work_days = 4 where id = (select lina from t_h);
do $$ begin
  assert (public._hours_bank((select lina from t_h)) -> 'weeks' -> 1 ->> 'credit')::int = 2 * 525, '35 h sur 4 jours : 8 h 45 par jour';
  begin
    update public.profiles set work_days = 7 where id = (select lina from t_h);
    raise exception 'TEST: 7 jours travaillés';
  exception when check_violation then null;
  end;
end $$;
update public.profiles set work_days = 5, weekly_hours = 0 where id = (select lina from t_h);
do $$ begin
  assert not (public._hours_bank((select lina from t_h)) ->> 'tracked')::boolean, 'contrat à 0 h';
end $$;
update public.profiles set weekly_hours = 35 where id = (select lina from t_h);

-- =================================================================================================
-- 6. Caisse : le jour en cours lu toutes les heures, la fermeture prête sans ouvrir l'écran
-- =================================================================================================
delete from public.cash_closings where true;
delete from public.cash_sync where true;
update public.cash_auto set function_url = 'https://projet-test.supabase.co/functions/v1/caisse', usual_float = 150 where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
select vault.create_secret('zelty-cle-inventee', 'zelty_api_key') \gset ignore_
delete from net.sent where true;
do $$
declare d date := (select today from t_h);
begin
  assert public.cash_sync_auto() = 4, 'les trois jours d''avant et le jour en cours';
  assert (select count(*) from net.sent) = 1, 'un appel';
  assert (select array_agg(day order by requested_at) from public.cash_sync) = array[d - 3, d - 2, d - 1, d], 'les plus anciens d''abord';
end $$;
set role service_role;
do $$
declare
  d date := (select today from t_h);
  b jsonb := public.cash_sync_batch(3);
begin
  assert (select array_agg((j ->> 'day')::date order by (j ->> 'day')::date) from jsonb_array_elements(b -> 'jobs') j) = array[d - 3, d - 2, d - 1],
    'le premier appel : ' || (b -> 'jobs')::text;
  perform public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(
    jsonb_build_object('day', d - 3, 'zelty', '{"ok": false, "error": "429"}'::jsonb),
    jsonb_build_object('day', d - 2, 'zelty', '{"ok": true, "ca_ttc": 0, "tickets": 0, "payments": []}'::jsonb),
    jsonb_build_object('day', d - 1, 'zelty', '{"ok": true, "ca_ttc": 812.4, "tickets": 23, "payments": [{"id": "1", "amount": 112.4, "guess": "cash"}, {"id": "2", "amount": 700, "guess": "card"}]}'::jsonb))));
end $$;
reset role;
do $$
declare
  d date := (select today from t_h);
  c public.cash_closings;
begin
  assert (select count(*) from net.sent) = 2, 'le jour en cours attend : la fonction est rappelée';
  assert not exists (select 1 from public.cash_closings where day in (d - 3, d - 2)), 'pas de fermeture sans vente ni lecture';
  select * into c from public.cash_closings where day = d - 1;
  assert c.status = 'draft' and c.z_total = 812.4 and c.z_cash = 112.4 and c.z_tickets = 23 and c.float_start is null and c.cash_counted is null
     and c.updated_by is null, 'la veille prête, espèces à compter : ' || row_to_json(c)::text;
end $$;
set role service_role;
do $$
declare
  d date := (select today from t_h);
  b jsonb := public.cash_sync_batch(3);
begin
  assert jsonb_array_length(b -> 'jobs') = 1 and (b -> 'jobs' -> 0 ->> 'day')::date = d, 'puis le jour en cours : ' || (b -> 'jobs')::text;
  perform public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(
    jsonb_build_object('day', d, 'zelty', '{"ok": true, "ca_ttc": 245, "tickets": 8, "payments": [{"id": "1", "amount": 45, "guess": "cash"}, {"id": "2", "amount": 200, "guess": "card"}]}'::jsonb))));
end $$;
reset role;
do $$
declare d date := (select today from t_h);
begin
  assert (select count(*) from net.sent) = 2, 'plus rien à lire : pas d''autre appel';
  assert (select z_total from public.cash_closings where day = d) = 245, 'le jour en cours a sa fermeture';
  -- La veille lue après sa fin (5 h 10) n'est plus relue.
  update public.cash_sync set finished_at = ((d + time '05:20') at time zone 'Europe/Paris') where day = d - 1;
  assert public.cash_sync_auto() = 0, 'tout est frais';
  update public.cash_sync set finished_at = now() - interval '50 minutes' where day = d;
  assert public.cash_sync_auto() = 1, 'le jour en cours est relu toutes les heures';
  -- Un jour ancien relu à la main : sa fermeture n'est pas créée.
  insert into public.cash_sync (day, status, requested_at, finished_at, zelty) values (d - 30, 'done', now(), now(), '{"ok": true, "ca_ttc": 99, "tickets": 3, "payments": []}');
  perform public._cash_apply(d - 30);
  assert not exists (select 1 from public.cash_closings where day = d - 30), 'pas pour un jour ancien';
end $$;
-- L'équipe trouve la fermeture du jour remplie, le fond de caisse prérempli à l'écran.
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb := public.cash_closing_get(null);
begin
  assert (r -> 'closing' ->> 'z_total')::numeric = 245 and r -> 'closing' ->> 'status' = 'draft' and (r ->> 'previous_float')::numeric = 150,
    'la fermeture du jour : ' || r::text;
  r := public.save_cash_closing(null, '{"cash_counts": {"5000": 3, "1000": 4, "500": 1}}', true);
  assert r -> 'closing' ->> 'status' = 'closed' and (r -> 'closing' ->> 'float_start')::numeric = 150 and (r -> 'closing' ->> 'cash_gap')::numeric = 0
     and (r -> 'closing' ->> 'bank_deposit')::numeric = 45, 'seules les espèces comptées : ' || (r -> 'closing')::text;
end $$;
reset role;

-- Remise en état
delete from public.cash_closings where true;
delete from public.cash_sync where true;
update public.cash_auto set function_url = '', usual_float = null, zelty_error = '', yavin_error = '', zelty_ok_at = null, yavin_ok_at = null where id;
delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key');
delete from public.email_outbox where kind = 'fermeture_caisse';
delete from net.sent where true;
update public.kiosks set revoked_at = now() where revoked_at is null;
delete from public.hour_adjustments where true;
delete from public.hours_closed_days where true;
delete from public.time_entries where profile_id in (select lina from t_h union select noe from t_h);
delete from public.leave_requests where profile_id in (select lina from t_h union select noe from t_h);
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.profiles where id in (select lina from t_h union select noe from t_h);
\ir ../migrations/0045_compteur_heures_caisse.sql
