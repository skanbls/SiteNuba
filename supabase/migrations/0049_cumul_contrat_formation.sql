-- Nuba Gestion · 0049 : le cumul d'heures part du début du contrat, la semaine se lit en heures à faire, et les semaines
-- d'école du fichier deviennent des absences « Formation ».
-- À exécuter après la 0048. Se relance sans risque.
--
-- Demandes du gérant :
-- « Sur la semaine, il faut se référer en nombre d'heures à faire, mais sur le cumul, pour savoir s'ils ont des heures à
--   récupérer ou à faire, on se réfère au début du contrat. » ;
-- « Pour [l'apprentie], il ne faut pas comptabiliser les semaines où elle est en cours pour le cumul des heures, c'est comme si
--   elle les avait faites ; il faut les ajouter au planning avec "Formation". » ;
-- « L'équipe pointait depuis le 1er décembre. Du 1er au 4 inclus, ces heures sont effectivement manquantes. »
--
-- - Chaque fiche a un début de contrat (et une fin, pour un CDD) : le cumul part du début du contrat (jamais avant le départ
--   réglé dans Pointeuse) ; après la fin, plus rien ne compte. Les contrats de l'équipe actuelle datent du 1er décembre.
-- - La semaine : heures à faire = contrat moins les absences comptées ; l'écart de la semaine dit « ajoute » ou « retire ».
-- - Plus de « compté au planning » : un jour passé sans pointage compte zéro (l'équipe pointe depuis le 1er décembre).
-- - Le calendrier du fichier « Planning équipe » : une case « X école » (ou examens, formation) devient une absence
--   « Formation » acceptée pour la semaine, comptée comme faite. Le fichier fait foi pour ces absences ; supprimée dans
--   l'appli, elle n'est pas recréée.

begin;

do $$
begin
  if to_regprocedure('public._hours_daily(uuid, date, date, date)') is null then
    raise exception 'Il manque la mise à jour 0048 (compteur depuis le 1er décembre). Exécute-la d''abord, puis relance celle-ci (0049).';
  end if;
end $$;

-- =================================================================================================
-- 1. Les dates du contrat
-- =================================================================================================
alter table public.profiles add column if not exists contract_start date;
alter table public.profiles add column if not exists contract_end date;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'profiles_contract_dates') then
    alter table public.profiles add constraint profiles_contract_dates
      check (contract_start is null or contract_end is null or contract_end >= contract_start);
  end if;
end $$;
-- L'équipe déjà dans l'appli : contrats au 1er décembre 2026 (fichier du planning). Modifiable dans Équipe.
update public.profiles set contract_start = date '2026-12-01'
  where contract_start is null and active and role <> 'gerant' and contract <> 'extra' and weekly_hours > 0
    and created_at < timestamptz '2026-12-24 00:00:00+01';

-- Le départ du cumul d'une personne : le début de son contrat (sinon son arrivée dans l'appli), jamais avant le départ
-- réglé dans Pointeuse.
create or replace function public._hours_start(p public.profiles) returns date
language sql stable security definer set search_path = '' as $$
  select greatest((select start_on from public.hours_bank_settings where id),
                  coalesce(p.contract_start, ((p.created_at at time zone 'Europe/Paris') - interval '5 hours')::date))
$$;

-- Les minutes comptées d'une semaine sans y travailler : absences et fermetures des jours du contrat (part de jour ×
-- heures ÷ jours travaillés), et, une semaine où le contrat commence ou finit, ce que les jours du contrat ne
-- permettent pas de faire (jours du contrat hors lundi, au plus les jours travaillés par semaine). Jamais plus que le contrat.
create or replace function public._hours_credit(p public.profiles, p_days int, p_parts numeric) returns int
language sql immutable security definer set search_path = '' as $$
  select least(round(p.weekly_hours * 60),
               round(greatest(0, p.weekly_hours * 60 - least(p_days, greatest(1, p.work_days)) * p.weekly_hours * 60 / greatest(1, p.work_days))
                     + coalesce(p_parts, 0) * p.weekly_hours * 60 / greatest(1, p.work_days)))::int
$$;

-- =================================================================================================
-- 2. Le cumul (Pointeuse) : pointé, absences, contrat ; rien d'après le planning ; rien après la fin du contrat
-- =================================================================================================
create or replace function public._hours_bank(p_profile uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  p       public.profiles;
  v_today date := public.service_day();
  v_start date;
  v_end   date;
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
  v_start := public._hours_start(p);
  v_end := p.contract_end;
  if v_track and v_start is not null then
    with d as (
      select x.day, x.worked, x.credit, x.day >= v_start and (v_end is null or x.day <= v_end) as inside
      from public._hours_daily(p.id, date_trunc('week', v_start::timestamp)::date,
                               date_trunc('week', v_today::timestamp)::date + 6, v_start) x
    ), w as (
      select date_trunc('week', d.day::timestamp)::date as week,
             round(sum(case when d.inside and d.day <= v_today then d.worked else 0 end))::int as worked,
             public._hours_credit(p, count(*) filter (where d.inside and extract(isodow from d.day) <> 1)::int,
                                  sum(case when d.inside then d.credit else 0 end)) as credit,
             round(p.weekly_hours * 60)::int as expected
      from d group by 1
    ), g as (
      select w.*, w.worked + w.credit - w.expected as gap, w.week + 7 <= v_today as complete from w
    )
    select coalesce(sum(g.gap) filter (where g.complete), 0)::int,
           coalesce(jsonb_agg(jsonb_build_object('week', g.week, 'worked', g.worked, 'credit', g.credit,
                                                 'expected', g.expected, 'gap', g.gap) order by g.week desc)
                      filter (where g.complete and g.week >= date_trunc('week', v_today::timestamp)::date - 7 * 26), '[]'),
           (jsonb_agg(jsonb_build_object('week', g.week, 'worked', g.worked, 'credit', g.credit, 'expected', g.expected,
                                         'left', greatest(0, g.expected - g.worked - g.credit))) filter (where not g.complete)) -> 0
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
    'contract_end', v_end,
    'started', v_start <= v_today,
    'balance', v_weeks + v_adj,
    'weeks_total', v_weeks,
    'adjust_total', v_adj,
    'current', v_cur,
    'weeks', v_list,
    'adjustments', v_adjs);
end $$;

-- =================================================================================================
-- 3. Le planning : la semaine en heures à faire, le cumul depuis le début du contrat
-- =================================================================================================
-- Chaque jour compte : passé = pointé, aujourd'hui = le plus grand de pointé et prévu, à venir = prévu ; un jour
-- d'absence entière ne compte pas son service ; hors du contrat, rien. « todo » : contrat moins les absences comptées.
create or replace function public._hours_week(p_profile uuid, p_week date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  p        public.profiles;
  v_today  date := public.service_day();
  wk       date := date_trunc('week', p_week::timestamp)::date;
  v_start  date;
  v_end    date;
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
  v_adj_before int := 0;
  v_adj_in     int := 0;
  v_days   jsonb := '[]';
begin
  select * into p from public.profiles where id = p_profile;
  if not found then raise exception 'Personne introuvable.' using errcode = 'P0002'; end if;
  v_track := p.role <> 'gerant' and p.contract <> 'extra' and p.weekly_hours > 0;
  v_start := public._hours_start(p);
  v_end := p.contract_end;
  wk_min := p.weekly_hours * 60;
  day_min := p.weekly_hours * 60 / greatest(1, p.work_days);
  -- La semaine affichée, jour par jour (les pointages de chaque jour, même avant le départ du compteur).
  for r in select * from public._hours_daily(p.id, wk, wk + 6, wk) loop
    v_planned := v_planned + r.planned;
    v_worked := v_worked + r.worked;
    v_days := v_days || jsonb_build_object('day', r.day, 'planned', round(r.planned)::int, 'worked', round(r.worked)::int, 'credit', r.credit);
  end loop;
  if not v_track or v_start is null or v_start > wk + 6 or v_end < wk then
    return jsonb_build_object('profile_id', p.id, 'tracked', v_track, 'started', false, 'start_on', v_start,
      'contract_end', v_end, 'ended', coalesce(v_end < wk, false),
      'contract', p.contract, 'weekly_hours', p.weekly_hours, 'expected', round(wk_min)::int,
      'planned', round(v_planned)::int, 'worked', round(v_worked)::int, 'days', v_days);
  end if;
  -- Semaine après semaine, du début du cumul à la semaine affichée : ce qui compte chaque jour.
  v_first := date_trunc('week', v_start::timestamp)::date;
  for r in
    select y.week,
           sum(case when not y.inside then 0
                    when y.day < v_today then y.worked
                    when y.credit >= 1 then case when y.day = v_today then y.worked else 0 end
                    when y.day = v_today then greatest(y.worked, y.planned)
                    else y.planned end) as counted,
           public._hours_credit(p, count(*) filter (where y.inside and extract(isodow from y.day) <> 1)::int,
                                sum(case when y.inside then y.credit else 0 end)) as credit
    from (select x.*, date_trunc('week', x.day::timestamp)::date as week,
                 x.day >= v_start and (v_end is null or x.day <= v_end) as inside
          from public._hours_daily(p.id, v_first, wk + 6, v_start) x) y
    group by 1 order by 1
  loop
    v_cnt := round(r.counted) + r.credit - round(wk_min);
    if r.week < wk then
      v_before := v_before + v_cnt;
    else
      v_gap := v_cnt;
      v_credit_wk := r.credit;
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
    'contract_end', v_end,
    'ended', false,
    'contract', p.contract,
    'weekly_hours', p.weekly_hours,
    'expected', round(wk_min)::int,
    'todo', greatest(0, round(wk_min)::int - v_credit_wk),
    'planned', round(v_planned)::int,
    'worked', round(v_worked)::int,
    'credit', v_credit_wk,
    'gap', v_gap::int,
    'balance_start', (v_before + v_adj_before)::int,
    'adjust_in', v_adj_in,
    'balance_end', (v_before + v_adj_before + v_gap + v_adj_in)::int,
    'days', v_days);
end $$;

-- =================================================================================================
-- 4. Les absences du calendrier du fichier
-- =================================================================================================
alter table public.leave_requests add column if not exists sheet_key text;
create unique index if not exists leave_requests_sheet_key on public.leave_requests (sheet_key) where sheet_key is not null;

-- Une absence du fichier supprimée dans l'appli n'est pas recréée par la synchronisation.
create or replace function public._leave_detach() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.sheet_key is not null and current_setting('nuba.sync', true) is distinct from 'on' then
    insert into public.planning_skips (sheet_key) values ('absence|' || old.sheet_key) on conflict do nothing;
  end if;
  return old;
end $$;
drop trigger if exists leave_requests_detach on public.leave_requests;
create trigger leave_requests_detach after delete on public.leave_requests
  for each row execute function public._leave_detach();

-- Comme la 0027, et : p_payload.absences [{name, from, to, reason, note}] et p_payload.calendar_from (premier lundi du
-- calendrier). Sans « absences », rien ne change pour les absences.
create or replace function public.sync_planning(p_key text, p_payload jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s        public.merc_sync;
  v_from   date := public._mdate(p_payload -> 'from');
  v_to     date := public._mdate(p_payload -> 'to');
  r        jsonb;
  v_prof   uuid;
  v_day    date;
  v_start  time;
  v_end    time;
  v_s      timestamptz;
  v_e      timestamptz;
  v_area   text;
  v_note   text;
  v_key    text;
  keys     text[] := '{}';
  v_problems text[] := '{}';
  unknown  text[] := '{}';
  n_add    int := 0;
  n_upd    int := 0;
  n_del    int := 0;
  n_same   int := 0;
  n_leave  int := 0;
  old      public.shifts;
  -- 0049 : absences du calendrier (« X école » → Formation)
  v_cal    date := public._mdate(p_payload -> 'calendar_from');
  v_a      date;
  v_b      date;
  v_reason text;
  v_lid    uuid;
  v_lnote  text;
  akeys    text[] := '{}';
  n_aadd   int := 0;
  n_adel   int := 0;
  n_asame  int := 0;
begin
  select * into s from public.merc_sync;
  if s.key_hash is null or coalesce(p_key, '') = '' or sha256(convert_to(p_key, 'UTF8')) <> s.key_hash then
    if (select count(*) from public.merc_sync_log where not ok and at > now() - interval '1 hour') < 50 then
      insert into public.merc_sync_log (brand, ok, message) values ('planning', false, 'Clé refusée');
    end if;
    return jsonb_build_object('ok', false, 'error', 'key');
  end if;
  if p_payload ->> 'brand' is distinct from 'planning' or v_from is null or v_to is null or v_to < v_from or v_to - v_from > 120
     or coalesce(jsonb_typeof(p_payload -> 'shifts'), '') <> 'array' or jsonb_array_length(p_payload -> 'shifts') > 3000
     or (p_payload ? 'absences' and (coalesce(jsonb_typeof(p_payload -> 'absences'), '') <> 'array' or jsonb_array_length(p_payload -> 'absences') > 400)) then
    return jsonb_build_object('ok', false, 'error', 'payload');
  end if;

  begin
    -- Les retraits faits ici par la synchronisation ne sont pas des suppressions de l'équipe.
    perform set_config('nuba.sync', 'on', true);
    delete from public.planning_skips where created_at < now() - interval '120 days' and sheet_key not like 'absence|%';

    -- 0049 : les absences du calendrier, avant les services (un service n'est pas créé un jour d'absence). Le fichier fait
    -- foi pour elles, à partir du début du calendrier ; supprimée dans l'appli, une absence du fichier n'est pas recréée.
    if p_payload ? 'absences' then
      for r in select value from jsonb_array_elements(p_payload -> 'absences') loop
        v_a := public._mdate(r -> 'from');
        v_b := public._mdate(r -> 'to');
        v_reason := coalesce(nullif(r ->> 'reason', ''), 'formation');
        if v_a is null or v_b is null or v_b < v_a or v_b - v_a > 92 or v_a < public.service_day() - 400 or v_a > public.service_day() + 400
           or v_reason not in ('formation', 'conges_payes', 'absence_autorisee', 'sans_solde', 'autre') then
          continue;
        end if;
        v_prof := public._profile_by_name(r ->> 'name');
        if v_prof is null then
          if not (public._mtext(r -> 'name', 80) = any (unknown)) then unknown := unknown || public._mtext(r -> 'name', 80); end if;
          continue;
        end if;
        v_note := left(btrim(coalesce(r ->> 'note', '')), 120);
        v_key := v_prof || '|' || v_a || '|' || v_b || '|' || v_reason;
        if v_key = any (akeys) then continue; end if;
        akeys := akeys || v_key;
        if exists (select 1 from public.planning_skips k where k.sheet_key = 'absence|' || v_key) then
          n_asame := n_asame + 1;
          continue;
        end if;
        select l.id, l.note into v_lid, v_lnote from public.leave_requests l where l.sheet_key = v_key;
        if found then
          if v_lnote is distinct from v_note then update public.leave_requests set note = v_note where id = v_lid; end if;
          n_asame := n_asame + 1;
          continue;
        end if;
        -- Déjà saisie dans l'appli pour toute la période : rien à ajouter.
        if exists (select 1 from public.leave_requests l where l.profile_id = v_prof and l.sheet_key is null and l.status <> 'refused'
                   and l.reason = v_reason and l.start_date <= v_a and l.end_date >= v_b) then
          n_asame := n_asame + 1;
          continue;
        end if;
        insert into public.leave_requests (profile_id, kind, start_date, end_date, note, status, reason, part, decided_at, sheet_key)
          values (v_prof, 'conge', v_a, v_b, v_note, 'approved', v_reason, 'full', now(), v_key);
        n_aadd := n_aadd + 1;
      end loop;
      delete from public.leave_requests
        where sheet_key is not null and not (sheet_key = any (akeys)) and start_date >= coalesce(v_cal, v_from);
      get diagnostics n_adel = row_count;
    end if;
    for r in select value from jsonb_array_elements(p_payload -> 'shifts') loop
      v_day := public._mdate(r -> 'day');
      v_start := nullif(r ->> 'start', '')::time;
      v_end := nullif(r ->> 'end', '')::time;
      if v_day is null or v_start is null or v_end is null or v_day < v_from or v_day > v_to then continue; end if;
      v_prof := public._profile_by_name(r ->> 'name');
      if v_prof is null then
        if not (public._mtext(r -> 'name', 80) = any (unknown)) then unknown := unknown || public._mtext(r -> 'name', 80); end if;
        continue;
      end if;
      -- En congé accepté ce jour-là : pas de service.
      if exists (select 1 from public.leave_requests l where l.profile_id = v_prof and l.status = 'approved'
                 and v_day between l.start_date and l.end_date and coalesce(l.part, 'full') = 'full') then
        n_leave := n_leave + 1;
        continue;
      end if;
      v_s := (v_day + v_start) at time zone 'Europe/Paris';
      v_e := ((v_day + case when v_end <= v_start then 1 else 0 end) + v_end) at time zone 'Europe/Paris';
      -- Un service qui commence avant 5 h appartient à la nuit précédente : on le décale au lendemain.
      if v_start < time '05:00' then v_s := v_s + interval '1 day'; v_e := v_e + interval '1 day'; end if;
      if v_e <= v_s or v_e - v_s > interval '16 hours' then
        v_problems := v_problems || (public._mtext(r -> 'name', 60) || ', ' || public._fr_day(v_day) || ' : horaire illisible');
        continue;
      end if;
      if v_s <= now() then continue; end if;   -- le passé ne bouge pas
      v_area := left(btrim(coalesce(r ->> 'area', '')), 30);
      v_note := left(btrim(coalesce(r ->> 'note', '')), 120);
      v_key := v_prof || '|' || to_char(v_s at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI') || '|' || to_char(v_e at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI');
      if v_key = any (keys) then continue; end if;
      keys := keys || v_key;
      -- Déplacé ou supprimé dans l'appli : l'appli garde la main.
      if exists (select 1 from public.planning_skips k where k.sheet_key = v_key) then
        n_same := n_same + 1;
        continue;
      end if;
      select * into old from public.shifts where sheet_key = v_key;
      if found then
        if old.area is distinct from v_area or old.note is distinct from v_note then
          update public.shifts set area = v_area, note = v_note where id = old.id;
          n_upd := n_upd + 1;
        else
          n_same := n_same + 1;
        end if;
        continue;
      end if;
      begin
        insert into public.shifts (profile_id, starts_at, ends_at, area, note, source, sheet_key)
          values (v_prof, v_s, v_e, v_area, v_note, 'sheet', v_key);
        n_add := n_add + 1;
      exception when others then
        v_problems := v_problems || (public._mtext(r -> 'name', 60) || ', ' || public._fr_day(v_day) || ' '
                                 || public._fr_time(v_start) || ' – ' || public._fr_time(v_end) || ' : ' || sqlerrm);
      end;
    end loop;

    -- Les services « fichier » à venir de la période qui n'y sont plus : retirés.
    delete from public.shifts
      where source = 'sheet' and starts_at > now() and not (sheet_key = any (keys))
        and ((starts_at at time zone 'Europe/Paris') - interval '5 hours')::date between v_from and v_to;
    get diagnostics n_del = row_count;

    if array_length(unknown, 1) > 0 then
      v_problems := v_problems || ('Pas dans l''équipe de l''appli : ' || array_to_string(unknown, ', '));
    end if;
    update public.planning_sync
      set synced_at = now(), date_from = v_from, date_to = v_to,
          counts = jsonb_build_object('added', n_add, 'updated', n_upd, 'removed', n_del, 'unchanged', n_same, 'on_leave', n_leave,
                                      'absences_added', n_aadd, 'absences_removed', n_adel, 'absences', n_aadd + n_asame,
                                      'total', (select count(*) from public.shifts where source = 'sheet' and starts_at > now())),
          problems = to_jsonb(v_problems[1:30])
      where id;
    perform set_config('nuba.sync', 'off', true);
    delete from public.merc_sync_log where at < now() - interval '30 days';
    insert into public.merc_sync_log (brand, ok, message)
      values ('planning', true, n_add || ' ajouté(s), ' || n_upd || ' modifié(s), ' || n_del || ' retiré(s)'
                                || case when n_aadd + n_adel > 0 then ' · absences : ' || n_aadd || ' ajoutée(s), ' || n_adel || ' retirée(s)' else '' end
                                || case when cardinality(v_problems) > 0 then ' · ' || cardinality(v_problems) || ' point(s) à vérifier' else '' end);
    return jsonb_build_object('ok', true, 'counts', jsonb_build_object('added', n_add, 'updated', n_upd, 'removed', n_del, 'problems', cardinality(v_problems),
                                                                      'absences_added', n_aadd, 'absences_removed', n_adel));
  exception when others then
    perform set_config('nuba.sync', 'off', true);
    insert into public.merc_sync_log (brand, ok, message) values ('planning', false, left('Envoi refusé par la base : ' || sqlerrm, 300));
    return jsonb_build_object('ok', false, 'error', 'db', 'message', sqlerrm);
  end;
end $$;

revoke all on function public._hours_start(public.profiles), public._hours_credit(public.profiles, int, numeric),
  public._hours_bank(uuid), public._hours_week(uuid, date),
  public._leave_detach() from public, anon, authenticated;
revoke all on function public.sync_planning(text, jsonb) from public;
grant execute on function public.sync_planning(text, jsonb) to anon, authenticated;

commit;
