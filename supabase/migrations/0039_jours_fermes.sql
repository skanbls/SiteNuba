-- Nuba Gestion · 0039 : fermer la réservation en ligne un jour précis.
-- À exécuter après la 0038. Se relance sans risque.
--
-- Le gérant, ou un responsable qui a l'accès « Réservations », ferme un jour à la réservation en ligne :
-- toute la journée, le midi (avant 15 h) ou le soir (à partir de 15 h), avec un message facultatif pour les clients.
-- Ce jour-là, la page de réservation, le site web (booking_slots, book_table) et la demande de grande table
-- ne proposent plus d'heure ; booking_info donne la liste des jours fermés. L'équipe peut toujours noter
-- une réservation prise au téléphone, et les réservations déjà faites restent.

begin;

do $$
begin
  if to_regprocedure('public._booking_slots(date, integer)') is null or to_regprocedure('public.can(text)') is null then
    raise exception 'Il manque les mises à jour 0007 et 0010. Exécute-les d''abord, puis relance celle-ci (0039).';
  end if;
  if to_regclass('public.booking_settings') is null or not exists (
       select 1 from information_schema.columns where table_schema = 'public' and table_name = 'booking_settings' and column_name = 'review_from') then
    raise exception 'Il manque la mise à jour 0022 (e-mails des réservations). Exécute-la d''abord, puis relance celle-ci (0039).';
  end if;
  if to_regprocedure('public._group_slots(date)') is null then
    raise exception 'Il manque la mise à jour 0038 (groupes et tables). Exécute-la d''abord, puis relance celle-ci (0039).';
  end if;
end $$;

-- ---------- Les jours fermés -----------------------------------------------------------
create table if not exists public.booking_closures (
  day        date primary key,
  part       text not null default 'jour' check (part in ('jour', 'midi', 'soir')),
  note       text not null default '' check (length(note) <= 200),
  created_by uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now()
);
alter table public.booking_closures enable row level security;
revoke all on public.booking_closures from public, anon, authenticated;
grant select on public.booking_closures to anon, authenticated;
-- Toute l'équipe les voit (code PIN compris) ; seul set_booking_closure les écrit.
drop policy if exists "jours fermés : lecture équipe" on public.booking_closures;
create policy "jours fermés : lecture équipe" on public.booking_closures for select to anon, authenticated
  using (public.my_profile_id() is not null);

-- Vrai si l'heure p_slot du jour p_day est fermée à la réservation en ligne.
create or replace function public._booking_closed(p_day date, p_slot time) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.booking_closures c
    where c.day = p_day
      and (c.part = 'jour' or (c.part = 'midi' and p_slot < time '15:00') or (c.part = 'soir' and p_slot >= time '15:00')))
$$;

-- ---------- Créneaux en ligne (forme de la 0022, plus les jours fermés) -----------------
create or replace function public._booking_slots(p_day date, p_party int) returns setof time
language sql stable security definer set search_path = '' as $$
  select t::time
  from public.booking_settings s
  join public.opening_hours h on h.weekday = extract(isodow from p_day)::int and h.open
  cross join lateral generate_series(p_day + h.first_slot, p_day + h.last_slot, make_interval(mins => s.slot_minutes)) t
  where s.online_enabled
    and p_party between 1 and s.max_party_online
    and p_day <= (now() at time zone 'Europe/Paris')::date + s.max_days_ahead
    and t >= (now() at time zone 'Europe/Paris') + make_interval(mins => s.min_lead_minutes)
    and (h.break_from is null or t::time < h.break_from or t::time >= h.break_to)
    and not public._booking_closed(p_day, t::time)
    and (s.capacity_per_slot is null or p_party + coalesce((
          select sum(r.party) from public.reservations r
          where r.day = p_day and r.slot = t::time and r.status in ('pending', 'confirmed', 'seated')), 0) <= s.capacity_per_slot)
  order by t
$$;

-- ---------- Heures d'un groupe (forme de la 0038, plus les jours fermés) -----------------
create or replace function public._group_slots(p_day date) returns setof time
language sql stable security definer set search_path = '' as $$
  select t::time
  from public.booking_settings s
  join public.opening_hours h on h.weekday = extract(isodow from p_day)::int and h.open
  cross join lateral generate_series(p_day + h.first_slot, p_day + h.last_slot, make_interval(mins => s.slot_minutes)) t
  where p_day <= (now() at time zone 'Europe/Paris')::date + 365
    and t >= (now() at time zone 'Europe/Paris') + make_interval(mins => s.min_lead_minutes)
    and (h.break_from is null or t::time < h.break_from or t::time >= h.break_to)
    and not public._booking_closed(p_day, t::time)
  order by t
$$;

-- ---------- Ce que lit la page publique (forme de la 0022, plus « closed ») ---------------
create or replace function public.booking_info() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'online_enabled', s.online_enabled, 'max_party_online', s.max_party_online, 'max_days_ahead', s.max_days_ahead,
    'phone', s.phone, 'notice', s.notice,
    'today', (now() at time zone 'Europe/Paris')::date,
    'open_weekdays', (select coalesce(jsonb_agg(weekday order by weekday), '[]'::jsonb) from public.opening_hours where open),
    'review_from', s.review_from,
    'closed', (select coalesce(jsonb_agg(jsonb_build_object('day', c.day, 'part', c.part, 'note', c.note) order by c.day), '[]'::jsonb)
               from public.booking_closures c
               where c.day between (now() at time zone 'Europe/Paris')::date and (now() at time zone 'Europe/Paris')::date + 365))
  from public.booking_settings s
$$;

-- ---------- Fermer ou rouvrir un jour ---------------------------------------------------
-- p_part : 'jour', 'midi' ou 'soir' pour fermer ; vide (ou 'ouvert') pour rouvrir.
create or replace function public.set_booking_closure(p_day date, p_part text, p_note text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_part text := lower(btrim(coalesce(p_part, '')));
begin
  if not public.can('reservations') then
    raise exception 'Réservé au gérant et aux responsables des réservations.' using errcode = '42501';
  end if;
  if p_day is null or p_day < (now() at time zone 'Europe/Paris')::date then
    raise exception 'Choisis un jour à venir.' using errcode = 'P0001';
  end if;
  if v_part in ('', 'ouvert') then
    delete from public.booking_closures where day = p_day;
    return;
  end if;
  if v_part not in ('jour', 'midi', 'soir') then
    raise exception 'Choisis toute la journée, le midi ou le soir.' using errcode = 'P0001';
  end if;
  insert into public.booking_closures (day, part, note, created_by, updated_at)
    values (p_day, v_part, left(btrim(coalesce(p_note, '')), 200), public.my_profile_id(), now())
  on conflict (day) do update set part = excluded.part, note = excluded.note, created_by = excluded.created_by, updated_at = now();
end $$;

-- ---------- Droits ------------------------------------------------------------------------
revoke all on function public._booking_closed(date, time), public.set_booking_closure(date, text, text) from public, anon, authenticated;
grant execute on function public.set_booking_closure(date, text, text) to authenticated;

commit;
