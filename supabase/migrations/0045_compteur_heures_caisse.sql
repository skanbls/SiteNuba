-- Nuba Gestion · 0045 : le compteur d'heures de chacun (heures à récupérer ou à rattraper par rapport au contrat),
-- et la caisse lue chaque jour dans Zelty, sans attendre que quelqu'un ouvre la fermeture. À exécuter après la 0044.
-- Se relance sans risque.
--
-- Demande du gérant : « un comptage des heures à rattraper ou à récupérer par rapport aux nombres d'heures sur leurs
-- contrats » ; « que les chiffres de Zelty se mettent automatiquement à jour quotidiennement sur l'appli et qu'il faille
-- uniquement compter les espèces ».
--
-- Compteur d'heures, semaine par semaine (lundi – dimanche, jour de service 5 h – 5 h) :
--   écart = heures pointées (pauses déduites, présences terminées) + absences comptées − heures du contrat.
--   Positif : heures à récupérer ; négatif : heures à rattraper. Seules les semaines finies comptent dans le solde.
-- - Une absence acceptée compte pour une journée du contrat (heures ÷ jours travaillés par semaine, profiles.work_days),
--   une demi-journée pour moitié, jamais un lundi (la Nuba est fermée), au plus les heures du contrat dans la semaine.
--   Sauf la récupération : prendre ses heures à récupérer fait baisser le compteur.
-- - Un jour de fermeture de la Nuba (hours_closed_days, noté par l'accès « Pointages ») compte comme une absence pour tous.
-- - Départ : hours_bank_settings.start_on (le lundi qui suit la mise à jour, réglable), ou l'arrivée de la personne.
--   Les jours d'avant son arrivée, dans sa première semaine, comptent comme des absences.
-- - Pas de compteur pour le gérant, les extras et un contrat à 0 h.
-- - Ajustements (hour_adjustments) : solde de départ, heures payées, correction. Accès « Pointages » seulement.
-- - Chacun voit son compteur (code PIN compris) ; l'accès « Pointages » voit et règle celui de toute l'équipe.
--
-- Caisse :
-- - cash_sync_auto (toutes les heures) lit aussi le jour en cours, en plus des trois jours d'avant.
-- - Un jour avec des ventes dans Zelty a sa fermeture, en brouillon, même si personne n'a encore ouvert l'écran :
--   l'historique montre le CA et « Espèces à compter ». Les fonds de caisse restent vides (préremplis à l'écran).
-- - Quand il reste des jours à lire après un appel de la fonction, la base la rappelle (elle lit trois jours par appel).

begin;

do $$
begin
  if to_regprocedure('public.stock_check()') is null or to_regprocedure('public.cash_sync_auto()') is null then
    raise exception 'Il manque la mise à jour 0044 (stock juste) ou la 0035 (caisse automatique). Exécute-la d''abord, puis relance celle-ci (0045).';
  end if;
end $$;

-- =================================================================================================
-- 1. Compteur d'heures
-- =================================================================================================
alter table public.profiles add column if not exists work_days int not null default 5;
do $$ begin
  alter table public.profiles add constraint profiles_work_days_check check (work_days between 1 and 6);
exception when duplicate_object then null;
end $$;

-- Le jour de départ du compteur (une seule ligne).
create table if not exists public.hours_bank_settings (
  id         boolean primary key default true check (id),
  start_on   date not null,
  updated_by uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now()
);
-- Le lundi qui suit (ou aujourd'hui si c'est un lundi) : la semaine en cours n'est pas comptée à moitié.
insert into public.hours_bank_settings (id, start_on)
  values (true, date_trunc('week', ((now() at time zone 'Europe/Paris') - interval '5 hours')::date + 6)::date)
  on conflict (id) do nothing;
alter table public.hours_bank_settings enable row level security;
revoke all on public.hours_bank_settings from anon, authenticated;

-- Les jours où la Nuba est fermée pour tout le monde (vacances, travaux…) : comptés comme des absences.
create table if not exists public.hours_closed_days (
  day        date primary key,
  note       text not null default '' check (length(note) <= 120),
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.hours_closed_days enable row level security;
revoke all on public.hours_closed_days from anon, authenticated;

-- Solde de départ, heures payées, corrections : en minutes, positives quand elles ajoutent des heures à récupérer.
create table if not exists public.hour_adjustments (
  id         uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles (id) on delete cascade,
  day        date not null,
  minutes    int not null check (minutes <> 0 and minutes between -60000 and 60000),
  kind       text not null default 'correction' check (kind in ('depart', 'paiement', 'correction')),
  note       text not null default '' check (length(note) <= 200),
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists hour_adjustments_by_profile on public.hour_adjustments (profile_id, day desc);
alter table public.hour_adjustments enable row level security;
revoke all on public.hour_adjustments from anon, authenticated;
-- Lecture et écriture par les fonctions ci-dessous seulement.

-- Les semaines d'une personne, de son départ à la semaine en cours. Minutes.
-- worked : pointages terminés (pauses déduites), rangés au jour de service de leur arrivée ;
-- credit : absences acceptées (sauf récupération), jours de fermeture, jours d'avant l'arrivée ; pas les lundis.
create or replace function public._hours_weeks(p_profile uuid, p_start date, p_today date)
returns table (week date, worked int, credit int, expected int, complete boolean)
language sql stable security definer set search_path = '' as $$
  with p as (
    select pr.weekly_hours * 60 as wk_min, pr.weekly_hours * 60 / greatest(1, pr.work_days) as day_min
    from public.profiles pr where pr.id = p_profile
  ), weeks as (
    select g::date as week
    from generate_series(date_trunc('week', p_start::timestamp), date_trunc('week', p_today::timestamp), interval '1 week') g
  ), days as (
    select w.week, w.week + i as day from weeks w cross join generate_series(0, 6) i
  ), cred as (
    select d.week, sum(
      case when extract(isodow from d.day) = 1 then 0
           when d.day < p_start then 1
           when exists (select 1 from public.hours_closed_days c where c.day = d.day) then 1
           else least(1, coalesce((
             select sum(case when l.part = 'full' then 1 else 0.5 end)
             from public.leave_requests l
             where l.profile_id = p_profile and l.status = 'approved' and l.reason <> 'recuperation'
               and d.day between l.start_date and l.end_date), 0)) end) as f
    from days d group by d.week
  ), work as (
    select date_trunc('week', x.day::timestamp)::date as week, sum(x.mins) as mins
    from (
      select ((e.clock_in at time zone 'Europe/Paris') - interval '5 hours')::date as day,
             greatest(0, extract(epoch from e.clock_out - e.clock_in)
               - coalesce((select sum(greatest(0, extract(epoch from least(coalesce(b.ended_at, e.clock_out), e.clock_out) - b.started_at)))
                           from public.time_breaks b where b.entry_id = e.id), 0)) / 60 as mins
      from public.time_entries e
      where e.profile_id = p_profile and e.clock_out is not null
        and e.clock_in >= (p_start::timestamp at time zone 'Europe/Paris') - interval '1 day'
    ) x
    where x.day >= p_start and x.day <= p_today
    group by 1
  )
  select w.week,
         round(coalesce(k.mins, 0))::int,
         least(round(p.wk_min), round(coalesce(c.f, 0) * p.day_min))::int,
         round(p.wk_min)::int,
         w.week + 7 <= p_today
  from weeks w
  cross join p
  left join cred c on c.week = w.week
  left join work k on k.week = w.week
  order by w.week
$$;

-- Le compteur d'une personne, sans contrôle d'accès (appelé par les fonctions ci-dessous).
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
    select coalesce(sum(w.worked + w.credit - w.expected) filter (where w.complete), 0)::int,
           coalesce(jsonb_agg(jsonb_build_object('week', w.week, 'worked', w.worked, 'credit', w.credit, 'expected', w.expected,
                                                 'gap', w.worked + w.credit - w.expected) order by w.week desc)
                      filter (where w.complete and w.week >= date_trunc('week', v_today::timestamp)::date - 7 * 26), '[]'),
           (jsonb_agg(jsonb_build_object('week', w.week, 'worked', w.worked, 'credit', w.credit, 'expected', w.expected,
                                         'left', greatest(0, w.expected - w.worked - w.credit))) filter (where not w.complete)) -> 0
      into v_weeks, v_list, v_cur
    from public._hours_weeks(p.id, v_start, v_today) w;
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

-- Son compteur (toute l'équipe, code PIN compris) ; celui d'un autre avec l'accès « Pointages ».
create or replace function public.hours_bank(p_profile uuid default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := public._member();
  v  uuid := coalesce(p_profile, me);
begin
  if v <> me and not public.can('pointages') then
    raise exception 'Seuls le gérant et les responsables des pointages voient le compteur des autres.' using errcode = '42501';
  end if;
  return public._hours_bank(v) || jsonb_build_object('can_edit', public.can('pointages'));
end $$;

-- Toute l'équipe : le solde et la semaine en cours de chacun, le jour de départ, les jours de fermeture.
create or replace function public.hours_bank_team() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.can('pointages') then
    raise exception 'Réservé au gérant et aux responsables des pointages.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'start_on', (select start_on from public.hours_bank_settings where id),
    'closed_days', coalesce((select jsonb_agg(jsonb_build_object('day', c.day, 'note', c.note) order by c.day desc)
                             from public.hours_closed_days c where c.day >= public.service_day() - 400), '[]'),
    'people', coalesce((select jsonb_agg(public._hours_bank(p.id) - 'weeks' - 'adjustments' order by p.first_name, p.last_name)
                        from public.profiles p
                        where p.active and p.role <> 'gerant' and p.contract <> 'extra' and p.weekly_hours > 0), '[]'),
    'untracked', coalesce((select jsonb_agg(p.first_name order by p.first_name)
                           from public.profiles p
                           where p.active and p.role <> 'gerant' and (p.contract = 'extra' or p.weekly_hours = 0)), '[]'));
end $$;

-- Le jour de départ du compteur.
create or replace function public.hours_bank_start(p_start date) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('pointages') then
    raise exception 'Réservé au gérant et aux responsables des pointages.' using errcode = '42501';
  end if;
  if p_start is null or p_start < public.service_day() - 400 or p_start > public.service_day() + 60 then
    raise exception 'Choisis un jour de départ dans l''année écoulée (ou dans les deux mois qui viennent).' using errcode = '22023';
  end if;
  update public.hours_bank_settings set start_on = p_start, updated_by = public.my_profile_id(), updated_at = now() where id;
  return public.hours_bank_team();
end $$;

-- Un jour de fermeture de la Nuba (p_closed = false : il redevient un jour normal).
create or replace function public.hours_closed_day(p_day date, p_closed boolean, p_note text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('pointages') then
    raise exception 'Réservé au gérant et aux responsables des pointages.' using errcode = '42501';
  end if;
  if p_day is null or p_day < public.service_day() - 400 or p_day > public.service_day() + 400 then
    raise exception 'Jour inattendu.' using errcode = '22023';
  end if;
  if coalesce(p_closed, false) then
    insert into public.hours_closed_days (day, note, created_by)
      values (p_day, left(btrim(coalesce(p_note, '')), 120), public.my_profile_id())
      on conflict (day) do update set note = excluded.note;
  else
    delete from public.hours_closed_days where day = p_day;
  end if;
  return public.hours_bank_team();
end $$;

-- Ajouter un ajustement : minutes positives = heures à récupérer en plus, négatives = en moins.
create or replace function public.hours_adjust(p_profile uuid, p_minutes int, p_kind text, p_note text default '', p_day date default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('pointages') then
    raise exception 'Réservé au gérant et aux responsables des pointages.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.profiles where id = p_profile) then
    raise exception 'Personne introuvable.' using errcode = 'P0002';
  end if;
  if coalesce(p_minutes, 0) = 0 or abs(p_minutes) > 60000 then
    raise exception 'Indique un nombre d''heures (1 000 h au plus).' using errcode = '22023';
  end if;
  if coalesce(p_kind, '') not in ('depart', 'paiement', 'correction') then
    raise exception 'Sorte d''ajustement inattendue.' using errcode = '22023';
  end if;
  if p_kind = 'paiement' and p_minutes > 0 then
    raise exception 'Des heures payées font baisser les heures à récupérer.' using errcode = '22023';
  end if;
  if p_kind = 'correction' and btrim(coalesce(p_note, '')) = '' then
    raise exception 'Explique la correction en quelques mots.' using errcode = '22023';
  end if;
  insert into public.hour_adjustments (profile_id, day, minutes, kind, note, created_by)
    values (p_profile, coalesce(p_day, public.service_day()), p_minutes, p_kind, left(btrim(coalesce(p_note, '')), 200), public.my_profile_id());
  return public._hours_bank(p_profile) || jsonb_build_object('can_edit', true);
end $$;

create or replace function public.hours_adjust_delete(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if not public.can('pointages') then
    raise exception 'Réservé au gérant et aux responsables des pointages.' using errcode = '42501';
  end if;
  delete from public.hour_adjustments where id = p_id returning profile_id into v;
  if v is null then raise exception 'Ajustement introuvable.' using errcode = 'P0002'; end if;
  return public._hours_bank(v) || jsonb_build_object('can_edit', true);
end $$;

revoke all on function public._hours_weeks(uuid, date, date), public._hours_bank(uuid), public.hours_bank(uuid), public.hours_bank_team(),
  public.hours_bank_start(date), public.hours_closed_day(date, boolean, text), public.hours_adjust(uuid, int, text, text, date),
  public.hours_adjust_delete(uuid)
  from public, anon, authenticated;
-- Chacun son compteur, sur son téléphone ou sur l'iPad avec son code PIN (rôle anon).
grant execute on function public.hours_bank(uuid) to anon, authenticated;
grant execute on function public.hours_bank_team(), public.hours_bank_start(date), public.hours_closed_day(date, boolean, text),
  public.hours_adjust(uuid, int, text, text, date), public.hours_adjust_delete(uuid) to authenticated;

-- =================================================================================================
-- 2. Caisse : Zelty lu chaque jour, la fermeture prête même si personne ne l'a ouverte
-- =================================================================================================

-- Comme la 0035, et : un jour récent (sept jours) avec des ventes a sa fermeture en brouillon. Ne touche ni au
-- comptage des espèces, ni aux fonds de caisse, ni aux dépenses, ni à la note.
create or replace function public._cash_apply(d date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.cash_sync;
  a public.cash_auto;
  k jsonb;
begin
  select * into s from public.cash_sync where day = d;
  if not found then return; end if;
  select * into a from public.cash_auto;
  if coalesce((s.zelty ->> 'ok')::boolean, false) then
    if d between public.service_day() - 7 and public.service_day()
       and ((case when coalesce(s.zelty ->> 'ca_ttc', '') ~ '^-?\d+(\.\d+)?$' then (s.zelty ->> 'ca_ttc')::numeric else 0 end) > 0
            or coalesce(s.zelty ->> 'tickets', '') ~ '^0*[1-9]\d{0,5}$') then
      insert into public.cash_closings (day) values (d) on conflict (day) do nothing;
    end if;
    k := public._cash_kinds(s.zelty, a.method_kinds);
    update public.cash_closings c set
        z_number    = coalesce(nullif(left(s.zelty ->> 'z_number', 40), ''), c.z_number),
        z_total     = greatest(0, round(coalesce((s.zelty ->> 'ca_ttc')::numeric, 0), 2)),
        z_tickets   = case when coalesce(s.zelty ->> 'tickets', '') ~ '^\d{1,6}$' then (s.zelty ->> 'tickets')::int else c.z_tickets end,
        -- Couverts : seulement si Zelty en compte, sinon ceux saisis par l'équipe restent.
        z_covers    = case when coalesce(s.zelty ->> 'covers', '') ~ '^[1-9]\d{0,5}$' then (s.zelty ->> 'covers')::int else c.z_covers end,
        z_cash      = greatest(0, (k ->> 'cash')::numeric),
        z_card      = greatest(0, (k ->> 'card')::numeric),
        z_meal      = greatest(0, (k ->> 'meal_card')::numeric + (k ->> 'meal_paper')::numeric),
        z_meal_card = greatest(0, (k ->> 'meal_card')::numeric),
        z_cheque    = greatest(0, (k ->> 'cheque')::numeric),
        z_other     = greatest(0, (k ->> 'other')::numeric),
        z_detail    = k || jsonb_build_object('open_orders', coalesce((s.zelty ->> 'open_orders')::int, 0),
                                              'payments', coalesce(s.zelty -> 'payments', '[]'), 'read_at', s.finished_at),
        auto_at     = now()
      where c.day = d;
  end if;
  if coalesce((s.yavin ->> 'ok')::boolean, false) then
    update public.cash_closings c set
        tpe_total  = round(coalesce((s.yavin ->> 'total')::numeric, 0)
                           - case when a.tips_in_amount then coalesce((s.yavin ->> 'gifts')::numeric, 0) else 0 end, 2),
        tips       = greatest(0, round(coalesce((s.yavin ->> 'gifts')::numeric, 0), 2)),
        tpe_detail = jsonb_build_object('count', s.yavin -> 'count', 'refunds', s.yavin -> 'refunds', 'gifts', s.yavin -> 'gifts',
                                        'by_scheme', s.yavin -> 'by_scheme', 'read_at', s.finished_at),
        auto_at    = now()
      where c.day = d;
  end if;
end $$;

-- Comme la 0035, et : s'il reste des jours à lire, la fonction est rappelée (elle en lit trois par appel).
create or replace function public.cash_sync_done(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r   jsonb;
  d   date;
  zok boolean;
  yok boolean;
  err text;
begin
  for r in select * from jsonb_array_elements(case when jsonb_typeof(p -> 'results') = 'array' then p -> 'results' else '[]' end) loop
    begin
      d := (r ->> 'day')::date;
      zok := coalesce((r -> 'zelty' ->> 'ok')::boolean, false);
      yok := coalesce((r -> 'yavin' ->> 'ok')::boolean, false);
      err := concat_ws(' · ',
        case when not zok and coalesce(r -> 'zelty' ->> 'error', '') <> '' then 'Zelty : ' || left(r -> 'zelty' ->> 'error', 200) end,
        case when not yok and coalesce(r -> 'yavin' ->> 'error', '') <> '' then 'Yavin : ' || left(r -> 'yavin' ->> 'error', 200) end);
      update public.cash_sync s set
          status      = case when err = '' then 'done' else 'error' end,
          finished_at = now(),
          zelty       = case when zok then (r -> 'zelty') - 'diag' else s.zelty end,
          yavin       = case when yok then (r -> 'yavin') - 'diag' else s.yavin end,
          error       = err,
          diag        = jsonb_strip_nulls(jsonb_build_object('zelty', r -> 'zelty' -> 'diag', 'yavin', r -> 'yavin' -> 'diag'))
        where s.day = d;
      update public.cash_auto set
          zelty_ok_at = case when zok then now() else zelty_ok_at end,
          yavin_ok_at = case when yok then now() else yavin_ok_at end,
          zelty_error = case when zok then '' when coalesce(r -> 'zelty' ->> 'error', '') <> '' then left(r -> 'zelty' ->> 'error', 300) else zelty_error end,
          yavin_error = case when yok then '' when coalesce(r -> 'yavin' ->> 'error', '') <> '' then left(r -> 'yavin' ->> 'error', 300) else yavin_error end
        where id;
      perform public._cash_apply(d);
    exception when others then
      null;
    end;
  end loop;
  -- Les moyens de paiement de Zelty et les terminaux vus chez Yavin, pour le réglage.
  if jsonb_typeof(p -> 'methods') = 'array' and jsonb_array_length(p -> 'methods') > 0 then
    update public.cash_auto set zelty_methods = (
        select coalesce(jsonb_agg(jsonb_build_object('id', left(m ->> 'id', 40), 'name', left(coalesce(m ->> 'name', ''), 80),
                                                     'guess', left(coalesce(m ->> 'guess', 'other'), 20))), '[]')
        from (select m from jsonb_array_elements(p -> 'methods') m limit 60) x), updated_at = now()
      where id;
  end if;
  if jsonb_typeof(p -> 'terminals') = 'array' and jsonb_array_length(p -> 'terminals') > 0 then
    update public.cash_auto set yavin_terminals = (
        select coalesce(jsonb_agg(distinct t), '[]') from (
          select t from jsonb_array_elements(yavin_terminals) t
          union select t from jsonb_array_elements(p -> 'terminals') t where jsonb_typeof(t) = 'string' and length(t #>> '{}') <= 40) x)
      where id;
  end if;
  -- 0045 : d'autres jours attendent (une lecture en échec n'est pas reprise ici : elle n'est plus « queued »).
  begin
    if exists (select 1 from public.cash_sync where status = 'queued' and tries < 5) then
      perform public._cash_kick();
    end if;
  exception when others then
    null;
  end;
end $$;

-- Toutes les heures : les trois jours précédents (comme la 0035) et, en plus, le jour en cours, relu s'il a été lu
-- il y a plus de 45 minutes. Les jours les plus anciens d'abord.
create or replace function public.cash_sync_auto() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int := 0;
begin
  if not public._cash_configured() then return 0; end if;
  insert into public.cash_sync (day, status, requested_at, tries)
    select g.d, 'queued', now() - make_interval(secs => g.i), 0
    from (select public.service_day() - i as d, i from generate_series(0, 3) i) g
    left join public.cash_sync s on s.day = g.d
    where s.day is null
       or (g.i > 0 and s.status = 'done' and s.finished_at < (((g.d + 1) + time '05:10') at time zone 'Europe/Paris'))
       or (g.i > 0 and s.status = 'error' and s.finished_at < now() - interval '3 hours')
       or (g.i = 0 and s.status in ('done', 'error') and s.finished_at < now() - interval '45 minutes')
       or (s.status in ('queued', 'running') and s.requested_at < now() - interval '10 minutes')
    order by g.d
    on conflict (day) do update set status = 'queued', requested_at = excluded.requested_at, started_at = null, tries = 0;
  get diagnostics v_n = row_count;
  if v_n > 0 then perform public._cash_kick(); end if;
  return v_n;
exception when others then
  return 0;
end $$;

-- Les jours déjà lus cette semaine ont leur fermeture tout de suite.
do $$
declare d date;
begin
  for d in select day from public.cash_sync where day >= public.service_day() - 7 order by day loop
    perform public._cash_apply(d);
  end loop;
exception when others then
  null;
end $$;

commit;
