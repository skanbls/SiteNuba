-- Tests de la migration 0048 : le compteur d'heures depuis le départ (1er décembre), les jours où personne n'a pointé
-- comptés d'après le planning, les pauses du planning déduites. Personnes et heures inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;

-- 1. Le départ passe au 1er décembre 2026, jamais plus tard qu'un départ réglé plus tôt (et la migration se relance).
update public.hours_bank_settings set start_on = date '2027-01-04' where id;
\ir ../migrations/0048_compteur_depuis_le_debut.sql
do $$ begin
  assert (select start_on from public.hours_bank_settings where id) = date '2026-12-01', 'départ au 1er décembre';
end $$;
update public.hours_bank_settings set start_on = date '2026-11-23' where id;
\ir ../migrations/0048_compteur_depuis_le_debut.sql
do $$ begin
  assert (select start_on from public.hours_bank_settings where id) = date '2026-11-23', 'un départ plus tôt est gardé';
  assert to_regprocedure('public._hours_weeks(uuid, date, date)') is null and to_regprocedure('public._hours_days(uuid, date, date, date)') is null,
    'les anciens calculs sont remplacés';
end $$;

update public.profiles set active = true where email = 'theo@nuba.fr';
update public.profiles set role = 'responsable' where email = 'theo@nuba.fr';
update public.profiles set active = true where first_name = 'Hugo';
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.hour_adjustments where true;
delete from public.hours_closed_days where true;

-- A et B : deux semaines finies ; W : la semaine en cours ; N : la suivante. Personne d'autre n'a pointé ces semaines-là.
create temp table t_c as
  select date_trunc('week', public.service_day()::timestamp)::date as w, null::uuid as mae;
grant select on t_c to anon, authenticated;
update public.hours_bank_settings set start_on = (select w - 14 from t_c) where id;
delete from public.time_entries
  where clock_in >= (((select w - 15 from t_c))::timestamp at time zone 'Europe/Paris')
    and clock_in < (((select w + 16 from t_c))::timestamp at time zone 'Europe/Paris');
insert into public.profiles (first_name, last_name, role, job, contract, weekly_hours, work_days, email, created_at)
  values ('Maé', 'Cumul', 'equipier', 'Salle', 'cdi', 35, 5, 'mae.cumul@nuba.fr', now() - interval '90 days');
update t_c set mae = (select id from public.profiles where email = 'mae.cumul@nuba.fr');

create function pg_temp.svc(p uuid, d date, t0 time, t1 time, note text default '') returns void language sql as $$
  insert into public.shifts (profile_id, starts_at, ends_at, area, note)
    values (p, (d + t0) at time zone 'Europe/Paris', (d + t1) at time zone 'Europe/Paris', 'Salle', note)
$$;
create function pg_temp.pt(p uuid, d date, t0 time, t1 time, pause int default 0) returns void language plpgsql as $$
declare v_id uuid;
begin
  insert into public.time_entries (profile_id, clock_in, clock_out, source)
    values (p, (d + t0) at time zone 'Europe/Paris', (d + t1) at time zone 'Europe/Paris', 'manuel') returning id into v_id;
  if pause > 0 then
    insert into public.time_breaks (entry_id, started_at, ended_at)
      values (v_id, (d + t0 + interval '3 hours') at time zone 'Europe/Paris', (d + t0 + interval '3 hours') at time zone 'Europe/Paris' + make_interval(mins => pause));
  end if;
end $$;

do $$
declare
  w date := (select w from t_c);
  mae uuid := (select mae from t_c);
  hugo uuid := (select id from public.profiles where first_name = 'Hugo' limit 1);
  boss uuid := (select id from public.profiles where email = 'boss@nuba.fr');
  a date := w - 14;
  b date := w - 7;
  n date := w + 7;
  i int;
begin
  -- A : mardi 11 h – 19 h avec une pause de 30 min, pointé pareil (7 h 30) ;
  --     mercredi 7 h prévues, personne n'a pointé ce jour-là : le planning compte ;
  --     jeudi 7 h prévues, Hugo a pointé mais pas Maé : oublié, 0 ;
  --     vendredi 7 h prévues, seul le gérant a pointé : le planning compte ;
  --     samedi 7 h prévues, en congés : le congé compte, pas le service.
  perform pg_temp.svc(mae, a + 1, '11:00', '19:00', 'pause 30 min');
  perform pg_temp.pt(mae, a + 1, '11:00', '19:00', 30);
  perform pg_temp.svc(mae, a + 2, '11:00', '18:00');
  perform pg_temp.svc(mae, a + 3, '11:00', '18:00');
  perform pg_temp.pt(hugo, a + 3, '11:00', '15:00');
  perform pg_temp.svc(mae, a + 4, '11:00', '18:00');
  perform pg_temp.pt(boss, a + 4, '09:00', '12:00');
  perform pg_temp.svc(mae, a + 5, '11:00', '18:00');
  insert into public.leave_requests (profile_id, kind, start_date, end_date, status, reason, part)
    values (mae, 'conge', a + 5, a + 5, 'approved', 'conges_payes', 'full');
  -- B : cinq jours de 7 h pointés, sans service.
  for i in 1..5 loop perform pg_temp.pt(mae, b + i, '11:00', '18:00'); end loop;
  -- W : rien. N : 5 × 7 h prévues, dont un service de 11 h à 18 h 30 avec une pause de 30 min.
  perform pg_temp.svc(mae, n + 1, '11:00', '18:30', 'pause 30 min · salle');
  for i in 2..5 loop perform pg_temp.svc(mae, n + i, '11:00', '18:00'); end loop;
end $$;

-- 2. Pointeuse : le compteur cumule depuis le départ, avec la part comptée d'après le planning
do $$
declare
  w date := (select w from t_c);
  r jsonb := public._hours_bank((select mae from t_c));
  wk jsonb;
begin
  assert (r ->> 'start_on')::date = w - 14 and jsonb_array_length(r -> 'weeks') = 2, 'deux semaines finies : ' || r::text;
  wk := r -> 'weeks' -> 1;
  assert (wk ->> 'week')::date = w - 14 and (wk ->> 'worked')::int = 450 and (wk ->> 'planned')::int = 840
     and (wk ->> 'credit')::int = 420 and (wk ->> 'gap')::int = -390,
    'A : 7 h 30 pointées, 14 h au planning (mercredi, vendredi), un jour de congés, le jeudi oublié : ' || wk::text;
  wk := r -> 'weeks' -> 0;
  assert (wk ->> 'worked')::int = 2100 and (wk ->> 'planned')::int = 0 and (wk ->> 'gap')::int = 0, 'B : ' || wk::text;
  assert (r ->> 'balance')::int = -390, '6 h 30 à rattraper : ' || r::text;
  assert (r -> 'current' ->> 'week')::date = w and (r -> 'current' ->> 'planned')::int = 0 and (r -> 'current' ->> 'left')::int = 2100,
    'semaine en cours : ' || (r -> 'current')::text;
end $$;

-- 3. Planning : le même compteur, semaine après semaine, et les pauses déduites de ce qui est prévu
do $$
declare
  w date := (select w from t_c);
  mae uuid := (select mae from t_c);
  r jsonb;
begin
  r := public._hours_week(mae, w - 14);
  assert (r ->> 'planned')::int = 450 + 4 * 420 and (r ->> 'worked')::int = 450 and (r ->> 'from_plan')::int = 840
     and (r ->> 'credit')::int = 420 and (r ->> 'gap')::int = -390 and (r ->> 'balance_start')::int = 0 and (r ->> 'balance_end')::int = -390,
    'A : ' || (r - 'days')::text;
  assert (r -> 'days' -> 1 ->> 'clocked')::boolean and not (r -> 'days' -> 2 ->> 'clocked')::boolean
     and (r -> 'days' -> 3 ->> 'clocked')::boolean and not (r -> 'days' -> 4 ->> 'clocked')::boolean
     and (r -> 'days' -> 1 ->> 'planned')::int = 450, 'A, jour par jour : ' || (r -> 'days')::text;
  r := public._hours_week(mae, w);
  assert (r ->> 'balance_start')::int = -390 and (r ->> 'balance_start')::int = (public._hours_bank(mae) ->> 'balance')::int
     and (r ->> 'gap')::int = -2100, 'W : le même compteur que Pointeuse, puis rien de prévu : ' || (r - 'days')::text;
  r := public._hours_week(mae, w + 7);
  assert (r ->> 'planned')::int = 2100 and (r ->> 'gap')::int = 0 and (r ->> 'balance_start')::int = -2490 and (r ->> 'balance_end')::int = -2490,
    'N : 35 h prévues, pause déduite : ' || (r - 'days')::text;
end $$;

-- 4. Les droits : l'écran reçoit le départ du compteur ; le calcul interne reste fermé
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare r jsonb := public.planning_hours((select w from t_c));
begin
  assert (r ->> 'start_on')::date = (select w - 14 from t_c) and (r ->> 'all')::boolean, 'départ du compteur : ' || (r - 'people')::text;
  assert exists (select 1 from jsonb_array_elements(public.hours_bank_team() -> 'people') e
                 where e ->> 'first_name' = 'Maé' and (e ->> 'balance')::int = -390), 'compteur de l''équipe';
end $$;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public._hours_daily((select mae from t_c), current_date, current_date, current_date); raise exception 'TEST: Théo a lu le calcul interne';
  exception when insufficient_privilege then null; end;
  begin perform public._hours_bank((select mae from t_c)); raise exception 'TEST: Théo a lu le compteur interne';
  exception when insufficient_privilege then null; end;
  assert jsonb_array_length(public.planning_hours((select w from t_c)) -> 'people') = 1, 'Théo : sa ligne';
end $$;
reset role;

-- Ménage
delete from public.leave_requests where profile_id = (select mae from t_c);
delete from public.time_entries where profile_id = (select mae from t_c);
delete from public.shifts where profile_id = (select mae from t_c);
update public.profiles set active = false where id = (select mae from t_c);
