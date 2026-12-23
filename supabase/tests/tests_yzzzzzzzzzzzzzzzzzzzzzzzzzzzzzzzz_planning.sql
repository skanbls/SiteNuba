-- Tests de la migration 0047 : le planning comparé aux pointages, le compteur d'heures au bout de chaque ligne
-- (avant la semaine, en fin de semaine si le planning est suivi), les droits. Personnes et heures inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- On repasse la 0047, ce qui teste aussi sa relance.
\ir ../migrations/0047_planning_pointages.sql
update public.profiles set active = true where email = 'theo@nuba.fr';
update public.profiles set role = 'responsable' where email = 'theo@nuba.fr';
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.hour_adjustments where true;
delete from public.hours_closed_days where true;

-- A et B : deux semaines finies ; W : la semaine en cours ; N : la suivante, pas encore commencée.
create temp table t_p as
  select date_trunc('week', public.service_day()::timestamp)::date as w, public.service_day() as today,
         null::uuid as lina, null::text as ticket;
grant select, update on t_p to anon, authenticated, service_role;
update public.hours_bank_settings set start_on = (select w - 14 from t_p) where id;
insert into public.profiles (first_name, last_name, role, job, contract, weekly_hours, work_days, email, created_at)
  values ('Lina', 'Planning', 'equipier', 'Salle', 'cdi', 35, 5, 'lina.planning@nuba.fr', now() - interval '90 days');
update t_p set lina = (select id from public.profiles where email = 'lina.planning@nuba.fr');

-- Un service et un pointage, à l'heure de Paris, durée en heures.
create function pg_temp.svc(p uuid, d date, t time, h numeric) returns void language sql as $$
  insert into public.shifts (profile_id, starts_at, ends_at, area)
    values (p, (d + t) at time zone 'Europe/Paris', ((d + t) at time zone 'Europe/Paris') + make_interval(mins => (h * 60)::int), 'Salle')
$$;
create function pg_temp.pt(p uuid, d date, t time, h numeric, pause int default 0) returns uuid language plpgsql as $$
declare
  v_in timestamptz := (d + t) at time zone 'Europe/Paris';
  v_id uuid;
begin
  insert into public.time_entries (profile_id, clock_in, clock_out, source)
    values (p, v_in, v_in + make_interval(mins => (h * 60)::int), 'manuel') returning id into v_id;
  if pause > 0 then
    insert into public.time_breaks (entry_id, started_at, ended_at) values (v_id, v_in + interval '2 hours', v_in + interval '2 hours' + make_interval(mins => pause));
  end if;
  return v_id;
end $$;

do $$
declare
  w date := (select w from t_p);
  today date := (select today from t_p);
  lina uuid := (select lina from t_p);
  a date := w - 14;
  b date := w - 7;
  n date := w + 7;
  i int;
begin
  -- A : 5 × 7 h pointées, comme prévu.
  for i in 1..5 loop
    perform pg_temp.svc(lina, a + i, '11:00', 7);
    perform pg_temp.pt(lina, a + i, '11:00', 7);
  end loop;
  -- B : 5 × 7 h prévues, 4 jours pointés (le vendredi oublié), dont un avec 30 min de pause : 27 h 30.
  for i in 1..5 loop
    perform pg_temp.svc(lina, b + i, '11:00', 7);
  end loop;
  perform pg_temp.pt(lina, b + 1, '11:07', 7);
  perform pg_temp.pt(lina, b + 2, '11:00', 7, 30);
  perform pg_temp.pt(lina, b + 3, '11:00', 7);
  perform pg_temp.pt(lina, b + 5, '11:00', 7);
  insert into public.hour_adjustments (profile_id, day, minutes, kind, note) values (lina, b + 2, 60, 'correction', 'Inventaire du soir');
  -- W : 5 × 7 h prévues ; les jours déjà passés, pointés pareil.
  for i in 1..5 loop
    perform pg_temp.svc(lina, w + i, '11:00', 7);
    if w + i < today then perform pg_temp.pt(lina, w + i, '11:00', 7); end if;
  end loop;
  -- N : mardi 7 h, mercredi 7 h et une coupure de 2 h, la nuit du jeudi (20 h – 3 h), vendredi 7 h ;
  -- samedi en congés (son service ne compte pas, le congé si).
  perform pg_temp.svc(lina, n + 1, '11:00', 7);
  perform pg_temp.svc(lina, n + 2, '11:00', 7);
  perform pg_temp.svc(lina, n + 2, '19:00', 2);
  perform pg_temp.svc(lina, n + 3, '20:00', 7);
  perform pg_temp.svc(lina, n + 4, '11:00', 7);
  perform pg_temp.svc(lina, n + 5, '11:00', 7);
  insert into public.leave_requests (profile_id, kind, start_date, end_date, status, reason, part)
    values (lina, 'conge', n + 5, n + 5, 'approved', 'conges_payes', 'full');
end $$;

-- 1. Le calcul, semaine par semaine
do $$
declare
  w date := (select w from t_p);
  lina uuid := (select lina from t_p);
  r jsonb;
begin
  r := public._hours_week(lina, w - 21);
  assert (r ->> 'tracked')::boolean and not (r ->> 'started')::boolean and r -> 'balance_start' is null, 'avant le départ : ' || r::text;
  r := public._hours_week(lina, w - 14);
  assert (r ->> 'planned')::int = 2100 and (r ->> 'worked')::int = 2100 and (r ->> 'gap')::int = 0
     and (r ->> 'balance_start')::int = 0 and (r ->> 'balance_end')::int = 0, 'A : ' || (r - 'days')::text;
  r := public._hours_week(lina, w - 7 + 3);   -- n'importe quel jour de la semaine
  assert (r ->> 'planned')::int = 2100 and (r ->> 'worked')::int = 1650 and (r ->> 'gap')::int = -450
     and (r ->> 'balance_start')::int = 0 and (r ->> 'adjust_in')::int = 60 and (r ->> 'balance_end')::int = -390,
    'B : 7 h 30 à rattraper, une heure ajustée : ' || (r - 'days')::text;
  assert jsonb_array_length(r -> 'days') = 7 and (r -> 'days' -> 2 ->> 'worked')::int = 390 and (r -> 'days' -> 2 ->> 'planned')::int = 420,
    'B, mercredi : ' || (r -> 'days' -> 2)::text;
  r := public._hours_week(lina, w);
  assert (r ->> 'planned')::int = 2100 and (r ->> 'gap')::int = 0 and (r ->> 'balance_start')::int = -390 and (r ->> 'balance_end')::int = -390,
    'W : suivie comme prévu : ' || (r - 'days')::text;
  assert (r ->> 'balance_start')::int = (public._hours_bank(lina) ->> 'balance')::int, 'le même compteur que Pointeuse';
  r := public._hours_week(lina, w + 7);
  assert (r ->> 'planned')::int = 37 * 60 and (r ->> 'worked')::int = 0 and (r ->> 'credit')::int = 420 and (r ->> 'gap')::int = 120
     and (r ->> 'balance_start')::int = -390 and (r ->> 'balance_end')::int = -270,
    'N : 30 h comptées et un jour de congés, la nuit du jeudi comptée le jeudi : ' || (r - 'days')::text;
  assert (r -> 'days' -> 3 ->> 'planned')::int = 420 and (r -> 'days' -> 4 ->> 'planned')::int = 420, 'jeudi et vendredi : ' || (r -> 'days')::text;
  -- Une semaine plus loin, rien de prévu : tout le contrat manque.
  r := public._hours_week(lina, w + 14);
  assert (r ->> 'gap')::int = -2100 and (r ->> 'balance_start')::int = -270, 'N + 1 : ' || (r - 'days')::text;
  assert not (public._hours_week((select id from public.profiles where email = 'boss@nuba.fr'), w) ->> 'tracked')::boolean, 'pas de compteur pour le gérant';
end $$;

-- 2. Les pointages de la semaine, pour les mettre en face des services
do $$
declare
  w date := (select w from t_p);
  e jsonb := public._week_entries((select lina from t_p), w - 7);
begin
  assert jsonb_array_length(e) = 4 and (e -> 1 ->> 'pause')::int = 30 and (e -> 0 ->> 'pause')::int = 0
     and (e -> 0 ->> 'clock_in')::timestamptz = ((w - 6) + time '11:07') at time zone 'Europe/Paris', 'B : ' || e::text;
  assert jsonb_array_length(public._week_entries((select lina from t_p), w - 14)) = 5, 'A';
end $$;

-- 3. Théo, responsable sans accès : sa ligne seulement ; avec l'accès « Planning » : toute l'équipe
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb := public.planning_hours((select w from t_p));
begin
  assert not (r ->> 'all')::boolean and jsonb_array_length(r -> 'people') = 1
     and (r -> 'people' -> 0 ->> 'profile_id')::uuid = (select id from public.profiles where email = 'theo@nuba.fr'), 'Théo seul : ' || r::text;
  begin perform public._hours_week((select lina from t_p), (select w from t_p)); raise exception 'TEST: Théo a lu le calcul interne';
  exception when insufficient_privilege then null; end;
  begin perform public._week_entries((select lina from t_p), (select w from t_p)); raise exception 'TEST: Théo a lu les pointages internes';
  exception when insufficient_privilege then null; end;
  begin perform public.planning_hours(current_date + 400); raise exception 'TEST: une semaine trop lointaine';
  exception when invalid_parameter_value then null; end;
end $$;
reset role;
insert into public.profile_rights (profile_id, area) select id, 'planning' from public.profiles where email = 'theo@nuba.fr';
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  r jsonb := public.planning_hours((select w + 7 from t_p));
  p jsonb;
begin
  select e into p from jsonb_array_elements(r -> 'people') e where (e ->> 'profile_id')::uuid = (select lina from t_p);
  assert (r ->> 'all')::boolean and (r ->> 'week')::date = (select w + 7 from t_p) and (p ->> 'balance_end')::int = -270
     and jsonb_typeof(p -> 'entries') = 'array', 'avec l''accès Planning : ' || coalesce(p::text, r::text);
  assert exists (select 1 from jsonb_array_elements(r -> 'people') e where e ->> 'tracked' = 'false'), 'le gérant, sans compteur, a sa ligne';
end $$;
reset role;
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
insert into public.profile_rights (profile_id, area) select id, 'pointages' from public.profiles where email = 'theo@nuba.fr';
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  assert (public.planning_hours((select w from t_p)) ->> 'all')::boolean, 'l''accès Pointages suffit';
end $$;
reset role;
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');

-- 4. Sur l'iPad (code PIN) : Lina voit sa ligne, ses pointages et son compteur, rien d'autre
set role authenticated;
set request.jwt.claims = :boss;
do $$ begin
  assert (public.planning_hours((select w from t_p)) ->> 'all')::boolean, 'le gérant voit tout';
end $$;
select public.set_member_pin((select lina from t_p), '4712') \gset ignore_
update t_p set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad planning')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare tok text := (public.claim_kiosk((select ticket from t_p))) ->> 'token';
begin
  update t_p set ticket = (public.kiosk_login(tok, (select lina from t_p), '4712')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_p))::text, false) \gset ignore_
do $$
declare r jsonb := public.planning_hours((select w - 7 from t_p));
begin
  assert not (r ->> 'all')::boolean and jsonb_array_length(r -> 'people') = 1 and (r -> 'people' -> 0 ->> 'balance_end')::int = -390
     and jsonb_array_length(r -> 'people' -> 0 -> 'entries') = 4, 'sur l''iPad : ' || r::text;
end $$;
reset request.headers;
do $$ begin
  begin perform public.planning_hours(current_date); raise exception 'TEST: un inconnu a lu le planning des heures';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- Ménage
delete from public.leave_requests where profile_id = (select lina from t_p);
delete from public.hour_adjustments where profile_id = (select lina from t_p);
delete from public.time_entries where profile_id = (select lina from t_p);
delete from public.shifts where profile_id = (select lina from t_p);
update public.profiles set active = false where id = (select lina from t_p);
