-- Nuba Gestion · 0047 : le planning comparé aux pointages, et le compteur d'heures au bout de chaque ligne du planning.
-- À exécuter après la 0046. Se relance sans risque.
--
-- Demande du gérant : « Met en relation le shift théorique des employés avec leurs pointages réels sur l'appli comme sur
-- Skello. J'aimerais avoir le compteur d'heures directement à la fin de la ligne. Je dois pouvoir savoir en faisant le
-- planning si je dois ajouter ou supprimer des heures. »
--
-- planning_hours(p_week) rend, pour la semaine affichée (lundi – dimanche, jour de service 5 h – 5 h) et chaque personne :
-- - ses pointages de la semaine (arrivée, départ, pauses), que l'écran met en face des services prévus ;
-- - les heures prévues au planning, les heures pointées, les absences comptées, le contrat ;
-- - le compteur d'heures (même calcul que la 0045) avant la semaine et en fin de semaine « si le planning est suivi » :
--   jours passés = heures pointées, aujourd'hui = le plus grand des deux, jours à venir = services prévus (pas un jour
--   d'absence entière). Les semaines d'avant comptent de la même façon (une semaine finie : comme Pointeuse) ;
--   les ajustements (solde de départ, heures payées, corrections) comptent à leur jour.
-- Toute l'équipe et le gérant avec l'accès « Planning » ou « Pointages » ; sinon (code PIN compris) sa propre ligne.

begin;

do $$
begin
  if to_regprocedure('public._hours_bank(uuid)') is null or to_regprocedure('public.invoice_files_list()') is null then
    raise exception 'Il manque la mise à jour 0046 (factures d''achat) ou la 0045 (compteur d''heures). Exécute-la d''abord, puis relance celle-ci (0047).';
  end if;
end $$;

-- Jour par jour, d'un lundi à un dimanche (ou plus) : minutes pointées (pauses déduites, présences terminées), minutes
-- prévues au planning, part du jour comptée comme absence (0 à 1 : absences acceptées sauf récupération, fermetures,
-- jours d'avant le départ ; jamais un lundi).
create or replace function public._hours_days(p_profile uuid, p_from date, p_to date, p_start date)
returns table (day date, worked numeric, planned numeric, credit numeric)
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
           sum(extract(epoch from s.ends_at - s.starts_at) / 60) as mins
    from public.shifts s
    where s.profile_id = p_profile
      and s.starts_at >= (p_from::timestamp at time zone 'Europe/Paris') - interval '1 day'
      and s.starts_at < ((p_to + 2)::timestamp at time zone 'Europe/Paris')
    group by 1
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
                  and d.day between l.start_date and l.end_date), 0)) end
  from days d
  left join work w on w.day = d.day
  left join plan pl on pl.day = d.day
  order by d.day
$$;

-- Une personne, une semaine : prévu, pointé, contrat, compteur avant et après (minutes). Sans contrôle d'accès.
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
  v_credit  numeric := 0;
  v_credit_wk int := 0;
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
  for r in select * from public._hours_days(p.id, wk, wk + 6, wk) loop
    v_planned := v_planned + r.planned;
    v_worked := v_worked + r.worked;
    v_credit := v_credit + r.credit;
    v_days := v_days || jsonb_build_object('day', r.day, 'planned', round(r.planned)::int, 'worked', round(r.worked)::int, 'credit', r.credit);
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
           sum(case when x.day < v_today then x.worked
                    when x.credit >= 1 then case when x.day = v_today then x.worked else 0 end
                    when x.day = v_today then greatest(x.worked, x.planned)
                    else x.planned end) as counted,
           sum(x.credit) as credit
    from public._hours_days(p.id, v_first, wk + 6, v_start) x
    group by 1 order by 1
  loop
    v_cnt := round(r.counted) + least(round(wk_min), round(r.credit * day_min)) - round(wk_min);
    if r.week < wk then
      v_before := v_before + v_cnt;
    else
      v_gap := v_cnt;
      v_credit_wk := least(round(wk_min), round(r.credit * day_min));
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
    'credit', v_credit_wk,
    'gap', v_gap::int,
    'balance_start', (v_before + v_adj_before)::int,
    'adjust_in', v_adj_in,
    'balance_end', (v_before + v_adj_before + v_gap + v_adj_in)::int,
    'days', v_days);
end $$;

-- Les pointages d'une personne dans une semaine (jour de service de l'arrivée), présences en cours comprises.
create or replace function public._week_entries(p_profile uuid, p_week date) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'clock_in', e.clock_in, 'clock_out', e.clock_out, 'source', e.source, 'needs_review', e.needs_review,
           'pause', coalesce((select round(sum(greatest(0, extract(epoch from coalesce(b.ended_at, e.clock_out, now()) - b.started_at))) / 60)
                              from public.time_breaks b where b.entry_id = e.id), 0)::int,
           'on_break', exists (select 1 from public.time_breaks b where b.entry_id = e.id and b.ended_at is null))
         order by e.clock_in), '[]')
  from public.time_entries e
  where e.profile_id = p_profile
    and e.clock_in >= ((p_week::timestamp + interval '5 hours') at time zone 'Europe/Paris')
    and e.clock_in < (((p_week + 7)::timestamp + interval '5 hours') at time zone 'Europe/Paris')
$$;

-- Ce que l'écran Planning met au bout des lignes et en face des services.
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
    'people', coalesce((
      select jsonb_agg(public._hours_week(p.id, wk) || jsonb_build_object('entries', public._week_entries(p.id, wk))
                       order by p.first_name, p.last_name)
      from public.profiles p
      where p.active and (v_all or p.id = me)), '[]'));
end $$;

revoke all on function public._hours_days(uuid, date, date, date), public._hours_week(uuid, date), public._week_entries(uuid, date)
  from public, anon, authenticated;
revoke all on function public.planning_hours(date) from public;
grant execute on function public.planning_hours(date) to anon, authenticated;

commit;
