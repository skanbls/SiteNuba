-- Tests de la migration 0049 : le cumul part du début du contrat (et s'arrête à sa fin), la semaine en heures à faire,
-- plus rien d'après le planning, et les semaines d'école du calendrier du fichier en absences « Formation ».
-- Personnes et heures inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;

-- 1. La migration se relance ; l'équipe déjà dans l'appli a son contrat au 1er décembre 2026
insert into public.profiles (first_name, last_name, role, job, contract, weekly_hours, email, created_at)
  values ('Noé', 'Ancien', 'equipier', 'Salle', 'cdi', 35, 'noe.ancien@nuba.fr', timestamptz '2026-12-10 10:00+01'),
         ('Ilan', 'Extra', 'equipier', 'Bar', 'extra', 0, 'ilan.extra@nuba.fr', timestamptz '2026-12-10 10:00+01'),
         ('Rose', 'Fixée', 'equipier', 'Salle', 'cdd', 20, 'rose.fixee@nuba.fr', timestamptz '2026-12-10 10:00+01');
update public.profiles set contract_start = date '2027-02-01' where email = 'rose.fixee@nuba.fr';
\ir ../migrations/0049_cumul_contrat_formation.sql
\ir ../migrations/0049_cumul_contrat_formation.sql
do $$ begin
  assert (select contract_start from public.profiles where email = 'noe.ancien@nuba.fr') = date '2026-12-01', 'contrat au 1er décembre';
  assert (select contract_start from public.profiles where email = 'ilan.extra@nuba.fr') is null, 'pas pour un extra';
  assert (select contract_start from public.profiles where email = 'rose.fixee@nuba.fr') = date '2027-02-01', 'une date déjà saisie reste';
  assert to_regprocedure('public._hours_days(uuid, date, date, date)') is null, 'pas de retour des anciens calculs';
  begin
    update public.profiles set contract_end = date '2027-01-01' where email = 'rose.fixee@nuba.fr';
    raise exception 'TEST: fin avant le début acceptée';
  exception when check_violation then null; end;
end $$;
update public.profiles set active = false where email in ('noe.ancien@nuba.fr', 'ilan.extra@nuba.fr', 'rose.fixee@nuba.fr');

update public.profiles set active = true where email = 'theo@nuba.fr';
update public.profiles set role = 'responsable' where email = 'theo@nuba.fr';
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.hour_adjustments where true;
delete from public.hours_closed_days where true;
update public.merc_sync set key_hash = sha256(convert_to('cle_contrat', 'UTF8')), created_at = now() where id;

-- A et B : deux semaines finies ; W : la semaine en cours ; N : la suivante.
create temp table t_k as
  select date_trunc('week', public.service_day()::timestamp)::date as w, null::uuid as lou;
grant select on t_k to anon, authenticated;
update public.hours_bank_settings set start_on = (select w - 28 from t_k) where id;
delete from public.time_entries
  where clock_in >= (((select w - 29 from t_k))::timestamp at time zone 'Europe/Paris')
    and clock_in < (((select w + 16 from t_k))::timestamp at time zone 'Europe/Paris');
-- Lou : 35 h sur 5 jours, contrat à partir du mercredi de la semaine A.
insert into public.profiles (first_name, last_name, role, job, contract, weekly_hours, work_days, email, created_at, contract_start)
  values ('Lou', 'Contrat', 'equipier', 'Cuisine', 'cdi', 35, 5, 'lou.contrat@nuba.fr', now() - interval '90 days',
          (select w - 14 + 2 from t_k));
update t_k set lou = (select id from public.profiles where email = 'lou.contrat@nuba.fr');

create function pg_temp.svc(p uuid, d date, t0 time, t1 time, note text default '') returns void language sql as $$
  insert into public.shifts (profile_id, starts_at, ends_at, area, note)
    values (p, (d + t0) at time zone 'Europe/Paris', (d + t1) at time zone 'Europe/Paris', 'Cuisine', note)
$$;
create function pg_temp.pt(p uuid, d date, t0 time, t1 time) returns void language sql as $$
  insert into public.time_entries (profile_id, clock_in, clock_out, source)
    values (p, (d + t0) at time zone 'Europe/Paris', (d + t1) at time zone 'Europe/Paris', 'manuel')
$$;

do $$
declare
  w date := (select w from t_k);
  lou uuid := (select lou from t_k);
  a date := w - 14;
  n date := w + 7;
  i int;
begin
  -- A : mardi, pointé avant le contrat (ne compte pas) ; mercredi prévu et pointé (7 h) ; jeudi prévu, personne n'a
  --     pointé : il manque (plus de « compté au planning ») ; vendredi pointé sans service (7 h) ; samedi en congés.
  perform pg_temp.pt(lou, a + 1, '09:00', '12:00');
  perform pg_temp.svc(lou, a + 2, '11:00', '18:00');
  perform pg_temp.pt(lou, a + 2, '11:00', '18:00');
  perform pg_temp.svc(lou, a + 3, '11:00', '18:00');
  perform pg_temp.pt(lou, a + 4, '11:00', '18:00');
  insert into public.leave_requests (profile_id, kind, start_date, end_date, status, reason, part)
    values (lou, 'conge', a + 5, a + 5, 'approved', 'conges_payes', 'full');
  -- N : mardi 11 h – 18 h 30 (pause 30 min), mercredi 11 h – 18 h, jeudi 11 h – 18 h (après la fin du contrat, posée plus bas).
  perform pg_temp.svc(lou, n + 1, '11:00', '18:30', 'pause 30 min');
  perform pg_temp.svc(lou, n + 2, '11:00', '18:00');
  perform pg_temp.svc(lou, n + 3, '11:00', '18:00');
end $$;

-- 2. Le calendrier du fichier : « X école » la semaine B devient une absence « Formation » acceptée
set role anon;
do $$
declare
  w date := (select w from t_k);
  r jsonb;
  cal jsonb := jsonb_build_array(jsonb_build_object('name', 'Lou', 'from', w - 7, 'to', w - 1, 'reason', 'formation', 'note', 'école'),
                                 jsonb_build_object('name', 'Personne Inconnue', 'from', w + 7, 'to', w + 13, 'reason', 'formation', 'note', 'école'));
begin
  r := public.sync_planning('cle_contrat', jsonb_build_object('brand', 'planning', 'from', public.service_day(), 'to', public.service_day() + 6,
                            'shifts', '[]'::jsonb, 'calendar_from', w - 28, 'absences', cal));
  assert (r ->> 'ok')::boolean and (r -> 'counts' ->> 'absences_added')::int = 1, 'une absence ajoutée : ' || r::text;
  r := public.sync_planning('cle_contrat', jsonb_build_object('brand', 'planning', 'from', public.service_day(), 'to', public.service_day() + 6,
                            'shifts', '[]'::jsonb, 'calendar_from', w - 28, 'absences', cal));
  assert (r -> 'counts' ->> 'absences_added')::int = 0 and (r -> 'counts' ->> 'absences_removed')::int = 0, 'rien de neuf : ' || r::text;
  assert public.sync_planning('cle_contrat', jsonb_build_object('brand', 'planning', 'from', public.service_day(), 'to', public.service_day() + 6,
                              'shifts', '[]'::jsonb, 'absences', '{}'::jsonb)) ->> 'error' = 'payload', 'absences illisibles';
end $$;
reset role;
do $$
declare
  w date := (select w from t_k);
  l public.leave_requests;
begin
  select * into l from public.leave_requests where profile_id = (select lou from t_k) and sheet_key is not null;
  assert l.status = 'approved' and l.reason = 'formation' and l.part = 'full' and l.start_date = w - 7 and l.end_date = w - 1 and l.note = 'école',
    'absence du fichier : ' || row_to_json(l)::text;
  assert (select problems from public.planning_sync where id)::text like '%Personne Inconnue%', 'nom inconnu signalé';
end $$;

-- 3. Pointeuse : le cumul depuis le début du contrat, sans rien d'après le planning
do $$
declare
  w date := (select w from t_k);
  r jsonb := public._hours_bank((select lou from t_k));
  wk jsonb;
begin
  assert (r ->> 'start_on')::date = w - 12 and jsonb_array_length(r -> 'weeks') = 2, 'départ au début du contrat : ' || r::text;
  wk := r -> 'weeks' -> 1;
  assert (wk ->> 'week')::date = w - 14 and (wk ->> 'worked')::int = 840 and (wk ->> 'credit')::int = 420 and (wk ->> 'gap')::int = -840
     and not (wk ? 'planned'), 'A : 14 h pointées dans le contrat, un jour de congés, le jeudi manque : ' || wk::text;
  wk := r -> 'weeks' -> 0;
  assert (wk ->> 'credit')::int = 2100 and (wk ->> 'gap')::int = 0, 'B : l''école comptée comme faite : ' || wk::text;
  assert (r ->> 'balance')::int = -840, '14 h à rattraper : ' || r::text;
end $$;

-- 4. Planning : la semaine en heures à faire, le même cumul ; la fin du contrat arrête tout
update public.profiles set contract_end = (select w + 7 + 2 from t_k) where id = (select lou from t_k);
do $$
declare
  w date := (select w from t_k);
  lou uuid := (select lou from t_k);
  r jsonb;
begin
  r := public._hours_week(lou, w - 14);
  assert (r ->> 'planned')::int = 840 and (r ->> 'worked')::int = 1020 and (r ->> 'credit')::int = 420 and (r ->> 'todo')::int = 1680
     and (r ->> 'gap')::int = -840 and (r ->> 'balance_start')::int = 0 and (r ->> 'balance_end')::int = -840 and not (r ? 'from_plan'),
    'A : ' || (r - 'days')::text;
  r := public._hours_week(lou, w - 7);
  assert (r ->> 'todo')::int = 0 and (r ->> 'gap')::int = 0 and (r ->> 'balance_end')::int = -840, 'B : rien à faire, école : ' || (r - 'days')::text;
  r := public._hours_week(lou, w);
  assert (r ->> 'balance_start')::int = (public._hours_bank(lou) ->> 'balance')::int and (r ->> 'todo')::int = 2100 and (r ->> 'gap')::int = -2100,
    'W : le même cumul que Pointeuse : ' || (r - 'days')::text;
  r := public._hours_week(lou, w + 7);
  assert (r ->> 'planned')::int = 1260 and (r ->> 'todo')::int = 840 and (r ->> 'gap')::int = 0 and (r ->> 'balance_end')::int = -2940
     and (r ->> 'contract_end')::date = w + 9, 'N : contrat fini le mercredi, deux jours à faire : ' || (r - 'days')::text;
  r := public._hours_week(lou, w + 14);
  assert not (r ->> 'started')::boolean and (r ->> 'ended')::boolean, 'après le contrat : ' || (r - 'days')::text;
end $$;
update public.profiles set contract_end = null where id = (select lou from t_k);

-- 5. Le fichier fait foi pour ses absences ; supprimée dans l'appli, elle ne revient pas ; déjà saisie, pas de doublon
do $$
declare
  w date := (select w from t_k);
  lou uuid := (select lou from t_k);
  base jsonb := jsonb_build_object('brand', 'planning', 'from', public.service_day(), 'to', public.service_day() + 6,
                                   'shifts', '[]'::jsonb, 'calendar_from', w - 28);
  r jsonb;
begin
  r := public.sync_planning('cle_contrat', base || jsonb_build_object('absences', '[]'::jsonb));
  assert (r -> 'counts' ->> 'absences_removed')::int = 1
     and not exists (select 1 from public.leave_requests where profile_id = lou and sheet_key is not null), 'retirée du fichier : ' || r::text;
  r := public.sync_planning('cle_contrat', base || jsonb_build_object('absences', jsonb_build_array(
         jsonb_build_object('name', 'Lou', 'from', w + 14, 'to', w + 20, 'reason', 'formation', 'note', 'examens'))));
  assert (r -> 'counts' ->> 'absences_added')::int = 1, 'examens : ' || r::text;
  delete from public.leave_requests where profile_id = lou and sheet_key is not null;
  r := public.sync_planning('cle_contrat', base || jsonb_build_object('absences', jsonb_build_array(
         jsonb_build_object('name', 'Lou', 'from', w + 14, 'to', w + 20, 'reason', 'formation', 'note', 'examens'))));
  assert (r -> 'counts' ->> 'absences_added')::int = 0
     and not exists (select 1 from public.leave_requests where profile_id = lou and sheet_key is not null), 'supprimée dans l''appli : ' || r::text;
  insert into public.leave_requests (profile_id, kind, start_date, end_date, status, reason, part)
    values (lou, 'conge', w + 28, w + 34, 'approved', 'formation', 'full');
  r := public.sync_planning('cle_contrat', base || jsonb_build_object('absences', jsonb_build_array(
         jsonb_build_object('name', 'Lou', 'from', w + 28, 'to', w + 34, 'reason', 'formation', 'note', 'école'))));
  assert (r -> 'counts' ->> 'absences_added')::int = 0
     and (select count(*) from public.leave_requests where profile_id = lou and start_date = w + 28) = 1, 'déjà saisie : ' || r::text;
  -- Sans calendrier, les absences ne bougent pas.
  r := public.sync_planning('cle_contrat', jsonb_build_object('brand', 'planning', 'from', public.service_day(), 'to', public.service_day() + 6, 'shifts', '[]'::jsonb));
  assert (r ->> 'ok')::boolean and (select count(*) from public.leave_requests where profile_id = lou) = 2, 'sans calendrier : ' || r::text;
end $$;

-- 6. Les droits : l'équipe du gérant voit le départ de chacun ; les calculs internes restent fermés
set role authenticated;
set request.jwt.claims = :boss;
do $$ begin
  assert exists (select 1 from jsonb_array_elements(public.hours_bank_team() -> 'people') e
                 where e ->> 'first_name' = 'Lou' and (e ->> 'start_on')::date = (select w - 12 from t_k)), 'compteur de l''équipe';
  assert exists (select 1 from jsonb_array_elements(public.planning_hours((select w - 14 from t_k)) -> 'people') e
                 where e ->> 'profile_id' = (select lou::text from t_k) and (e ->> 'todo')::int = 1680), 'planning : heures à faire';
end $$;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public._hours_start(p) from public.profiles p limit 1; raise exception 'TEST: Théo a lu le départ interne';
  exception when insufficient_privilege then null; end;
  begin perform public._hours_week((select lou from t_k), current_date); raise exception 'TEST: Théo a lu le calcul interne';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- Ménage
update public.merc_sync set key_hash = null, created_at = null where id;
delete from public.planning_skips where sheet_key like 'absence|%';
delete from public.leave_requests where profile_id = (select lou from t_k);
delete from public.time_entries where profile_id = (select lou from t_k);
delete from public.shifts where profile_id = (select lou from t_k);
update public.profiles set active = false where id = (select lou from t_k);
