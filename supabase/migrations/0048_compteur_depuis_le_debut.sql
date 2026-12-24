-- Nuba Gestion · 0048 : le compteur d'heures du planning compte depuis le 1er décembre, pas semaine par semaine.
-- À exécuter après la 0047. Se relance sans risque.
--
-- Demande du gérant : « dans le comptage des heures sur le planning, le comptage des heures depuis le 1er décembre et
-- non pour chaque semaine ».
--
-- - Le compteur (Pointeuse et bout de ligne du Planning) part du 1er décembre 2026, jour des contrats, au lieu du lundi
--   qui a suivi la 0045. Un départ réglé plus tôt dans Pointeuse est gardé ; le réglage reste modifiable.
-- - Un jour passé où personne de l'équipe n'a pointé (pointeuse pas encore utilisée, oubli de tous), ce sont les heures
--   du planning qui comptent, pas zéro. Un jour où d'autres ont pointé, un service sans pointage reste « pas pointé ».
--   Les pointages du gérant ne comptent pas pour savoir si la pointeuse a servi.
-- - Les heures prévues déduisent la pause écrite dans la note du service (« pause 30 min », comme dans le fichier).
-- Pointeuse montre la part comptée d'après le planning (« au planning »). Mêmes droits qu'avant.

begin;

do $$
begin
  if to_regprocedure('public.planning_hours(date)') is null then
    raise exception 'Il manque la mise à jour 0047 (planning et pointages). Exécute-la d''abord, puis relance celle-ci (0048).';
  end if;
end $$;

-- Départ du compteur : le 1er décembre 2026 (jamais plus tard qu'un départ déjà réglé plus tôt).
update public.hours_bank_settings set start_on = date '2026-12-01', updated_at = now()
  where id and start_on > date '2026-12-01';

-- Jour par jour : minutes pointées (pauses déduites, présences terminées ; 0 avant le départ), minutes prévues au planning
-- (pause de la note déduite), part du jour comptée comme absence (0 à 1 : absences acceptées sauf récupération,
-- fermetures, jours d'avant le départ ; jamais un lundi), et si quelqu'un de l'équipe (hors gérant) a pointé ce jour-là.
create or replace function public._hours_daily(p_profile uuid, p_from date, p_to date, p_start date)
returns table (day date, worked numeric, planned numeric, credit numeric, clocked boolean)
language sql stable security definer set search_path = '' as $$
  with days as (
    select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g
  ), work as (
    select ((e.clock_in at time zone 'Europe/Paris') - interval '5 hours')::date as day,
           sum(greatest(0, extract(epoch from e.clock_out - e.clock_in)
             - coalesce((select sum(greatest(0, extract(epoch from least(coalesce(b.ended_at, e.clock_out), e.clock_out) - b.started_at)))
                         from public.time_breaks b where b.entry_id = e.id), 0)) / 60) as mins
    from public.time_entries e
    where e.profile_id = p_profile and e.clock_out is not null
      and e.clock_in >= (p_from::timestamp at time zone 'Europe/Paris') - interval '1 day'
      and e.clock_in < ((p_to + 2)::timestamp at time zone 'Europe/Paris')
    group by 1
  ), plan as (
    select ((s.starts_at at time zone 'Europe/Paris') - interval '5 hours')::date as day,
           sum(greatest(0, extract(epoch from s.ends_at - s.starts_at) / 60
             - coalesce((regexp_match(s.note, 'pause\s*(\d{1,3})\s*min', 'i'))[1]::int, 0))) as mins
    from public.shifts s
    where s.profile_id = p_profile
      and s.starts_at >= (p_from::timestamp at time zone 'Europe/Paris') - interval '1 day'
      and s.starts_at < ((p_to + 2)::timestamp at time zone 'Europe/Paris')
    group by 1
  ), team as (
    select distinct ((e.clock_in at time zone 'Europe/Paris') - interval '5 hours')::date as day
    from public.time_entries e
    join public.profiles pr on pr.id = e.profile_id and pr.role <> 'gerant'
    where e.clock_in >= (p_from::timestamp at time zone 'Europe/Paris') - interval '1 day'
      and e.clock_in < ((p_to + 2)::timestamp at time zone 'Europe/Paris')
  )
  select d.day,
         case when d.day < p_start then 0 else coalesce(w.mins, 0) end,
         coalesce(pl.mins, 0),
         case when extract(isodow from d.day) = 1 then 0
              when d.day < p_start then 1
              when exists (select 1 from public.hours_closed_days c where c.day = d.day) then 1
              else least(1, coalesce((
                select sum(case when l.part = 'full' then 1 else 0.5 end)
                from public.leave_requests l
                where l.profile_id = p_profile and l.status = 'approved' and l.reason <> 'recuperation'
                  and d.day between l.start_date and l.end_date), 0)) end,
         t.day is not null
  from days d
  left join work w on w.day = d.day
  left join plan pl on pl.day = d.day
  left join team t on t.day = d.day
  order by d.day
$$;

-- Le compteur d'une personne (Pointeuse), sans contrôle d'accès. Même forme que la 0045, plus « planned » : les minutes
-- comptées d'après le planning, les jours passés où personne n'a pointé.
create or replace function public._hours_bank(p_profile uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  p       public.profiles;
  v_today date := public.service_day();
  v_start date;
  v_track boolean;
  v_weeks int := 0;
  v_adj   int := 0;
  v_list  jsonb := '[]';
  v_cur   jsonb;
  v_adjs  jsonb := '[]';
begin
  select * into p from public.profiles where id = p_profile;
  if not found then raise exception 'Personne introuvable.' using errcode = 'P0002'; end if;
  v_track := p.role <> 'gerant' and p.contract <> 'extra' and p.weekly_hours > 0;
  v_start := greatest((select start_on from public.hours_bank_settings where id),
                      ((p.created_at at time zone 'Europe/Paris') - interval '5 hours')::date);
  if v_track and v_start is not null then
    with d as (
      select * from public._hours_daily(p.id, date_trunc('week', v_start::timestamp)::date,
                                        date_trunc('week', v_today::timestamp)::date + 6, v_start)
    ), w as (
      select date_trunc('week', d.day::timestamp)::date as week,
             round(sum(case when d.day <= v_today then d.worked else 0 end))::int as worked,
             round(sum(case when d.day < v_today and not d.clocked and d.credit < 1 then d.planned else 0 end))::int as planned,
             least(round(p.weekly_hours * 60), round(sum(d.credit) * p.weekly_hours * 60 / greatest(1, p.work_days)))::int as credit,
             round(p.weekly_hours * 60)::int as expected
      from d group by 1
    ), g as (
      select w.*, w.worked + w.planned + w.credit - w.expected as gap, w.week + 7 <= v_today as complete from w
    )
    select coalesce(sum(g.gap) filter (where g.complete), 0)::int,
           coalesce(jsonb_agg(jsonb_build_object('week', g.week, 'worked', g.worked, 'planned', g.planned, 'credit', g.credit,
                                                 'expected', g.expected, 'gap', g.gap) order by g.week desc)
                      filter (where g.complete and g.week >= date_trunc('week', v_today::timestamp)::date - 7 * 26), '[]'),
           (jsonb_agg(jsonb_build_object('week', g.week, 'worked', g.worked, 'planned', g.planned, 'credit', g.credit, 'expected', g.expected,
                                         'left', greatest(0, g.expected - g.worked - g.planned - g.credit))) filter (where not g.complete)) -> 0
      into v_weeks, v_list, v_cur
    from g;
  end if;
  select coalesce(sum(a.minutes), 0)::int,
         coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'day', a.day, 'minutes', a.minutes, 'kind', a.kind, 'note', a.note,
                                               'by_name', (select first_name from public.profiles where id = a.created_by))
                            order by a.day desc, a.created_at desc), '[]')
    into v_adj, v_adjs
    from public.hour_adjustments a where a.profile_id = p.id;
  return jsonb_build_object(
    'profile_id', p.id,
    'first_name', p.first_name,
    'last_name', p.last_name,
    'tracked', v_track,
    'contract', p.contract,
    'weekly_hours', p.weekly_hours,
    'work_days', p.work_days,
    'start_on', v_start,
    'started', v_start <= v_today,
    'balance', v_weeks + v_adj,
    'weeks_total', v_weeks,
    'adjust_total', v_adj,
    'current', v_cur,
    'weeks', v_list,
    'adjustments', v_adjs);
end $$;

-- Une personne, une semaine du planning : prévu, pointé, contrat, compteur avant et après (minutes). Sans contrôle d'accès.
-- Chaque jour compte : passé = pointé (ou le planning si personne n'a pointé ce jour-là), aujourd'hui = le plus grand des
-- deux, à venir = le planning ; un jour d'absence entière ne compte pas son service.
create or replace function public._hours_week(p_profile uuid, p_week date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  p        public.profiles;
  v_today  date := public.service_day();
  wk       date := date_trunc('week', p_week::timestamp)::date;
  v_start  date;
  v_track  boolean;
  wk_min   numeric;
  day_min  numeric;
  v_first  date;
  r        record;
  v_before numeric := 0;
  v_gap    numeric := 0;
  v_cnt    numeric;
  v_planned numeric := 0;
  v_worked  numeric := 0;
  v_credit_wk int := 0;
  v_from_plan int := 0;
  v_adj_before int := 0;
  v_adj_in     int := 0;
  v_days   jsonb := '[]';
begin
  select * into p from public.profiles where id = p_profile;
  if not found then raise exception 'Personne introuvable.' using errcode = 'P0002'; end if;
  v_track := p.role <> 'gerant' and p.contract <> 'extra' and p.weekly_hours > 0;
  v_start := greatest((select start_on from public.hours_bank_settings where id),
                      ((p.created_at at time zone 'Europe/Paris') - interval '5 hours')::date);
  wk_min := p.weekly_hours * 60;
  day_min := p.weekly_hours * 60 / greatest(1, p.work_days);
  -- La semaine affichée, jour par jour (les pointages de chaque jour, même avant le départ du compteur).
  for r in select * from public._hours_daily(p.id, wk, wk + 6, wk) loop
    v_planned := v_planned + r.planned;
    v_worked := v_worked + r.worked;
    v_days := v_days || jsonb_build_object('day', r.day, 'planned', round(r.planned)::int, 'worked', round(r.worked)::int,
                                           'credit', r.credit, 'clocked', r.clocked);
  end loop;
  if not v_track or v_start is null or v_start > wk + 6 then
    return jsonb_build_object('profile_id', p.id, 'tracked', v_track, 'started', false, 'start_on', v_start,
      'contract', p.contract, 'weekly_hours', p.weekly_hours, 'expected', round(wk_min)::int,
      'planned', round(v_planned)::int, 'worked', round(v_worked)::int, 'days', v_days);
  end if;
  -- Semaine après semaine, du départ du compteur à la semaine affichée : ce qui compte chaque jour.
  v_first := date_trunc('week', v_start::timestamp)::date;
  for r in
    select date_trunc('week', x.day::timestamp)::date as week,
           sum(case when x.day < v_today and x.clocked then x.worked
                    when x.credit >= 1 then case when x.day = v_today then x.worked else 0 end
                    when x.day = v_today then greatest(x.worked, x.planned)
                    else x.planned end) as counted,
           sum(case when x.day < v_today and not x.clocked and x.credit < 1 then x.planned else 0 end) as from_plan,
           sum(x.credit) as credit
    from public._hours_daily(p.id, v_first, wk + 6, v_start) x
    group by 1 order by 1
  loop
    v_cnt := round(r.counted) + least(round(wk_min), round(r.credit * day_min)) - round(wk_min);
    if r.week < wk then
      v_before := v_before + v_cnt;
    else
      v_gap := v_cnt;
      v_credit_wk := least(round(wk_min), round(r.credit * day_min));
      v_from_plan := round(r.from_plan);
    end if;
  end loop;
  select coalesce(sum(a.minutes) filter (where a.day < wk), 0)::int,
         coalesce(sum(a.minutes) filter (where a.day between wk and wk + 6), 0)::int
    into v_adj_before, v_adj_in
    from public.hour_adjustments a where a.profile_id = p.id;
  return jsonb_build_object(
    'profile_id', p.id,
    'tracked', true,
    'started', true,
    'start_on', v_start,
    'contract', p.contract,
    'weekly_hours', p.weekly_hours,
    'expected', round(wk_min)::int,
    'planned', round(v_planned)::int,
    'worked', round(v_worked)::int,
    'from_plan', v_from_plan,
    'credit', v_credit_wk,
    'gap', v_gap::int,
    'balance_start', (v_before + v_adj_before)::int,
    'adjust_in', v_adj_in,
    'balance_end', (v_before + v_adj_before + v_gap + v_adj_in)::int,
    'days', v_days);
end $$;

-- Ce que l'écran Planning met au bout des lignes et en face des services, avec le départ du compteur.
create or replace function public.planning_hours(p_week date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me    uuid := public._member();
  v_all boolean := public.can('planning') or public.can('pointages');
  wk    date := date_trunc('week', p_week::timestamp)::date;
begin
  if p_week is null or p_week < public.service_day() - 400 or p_week > public.service_day() + 120 then
    raise exception 'Choisis une semaine de l''année écoulée ou des quatre mois qui viennent.' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'week', wk,
    'today', public.service_day(),
    'all', v_all,
    'start_on', (select start_on from public.hours_bank_settings where id),
    'people', coalesce((
      select jsonb_agg(public._hours_week(p.id, wk) || jsonb_build_object('entries', public._week_entries(p.id, wk))
                       order by p.first_name, p.last_name)
      from public.profiles p
      where p.active and (v_all or p.id = me)), '[]'));
end $$;

-- Les calculs de la 0045 et de la 0047 remplacés par _hours_daily.
drop function if exists public._hours_weeks(uuid, date, date);
drop function if exists public._hours_days(uuid, date, date, date);

revoke all on function public._hours_daily(uuid, date, date, date), public._hours_bank(uuid), public._hours_week(uuid, date)
  from public, anon, authenticated;
revoke all on function public.planning_hours(date) from public;
grant execute on function public.planning_hours(date) to anon, authenticated;

commit;
