-- Nuba Gestion · 0038 : groupes et numéros de table.
-- À exécuter après la 0037. Se relance sans risque.
--
-- 1. Une grande table pour un groupe n'est plus une privatisation : la page « Votre groupe ou votre événement »
--    (lien #/privatiser) propose « Une grande table (sans privatiser la salle) ». La demande arrive dans
--    Réservations, en « Demandes à valider » (sa place est gardée), pas dans Événements.
-- 2. Une demande de privatisation déjà reçue qui ne prend pas toute la salle devient une réservation
--    (event_to_reservation, accès « Événements »).
-- 3. Le numéro de table se note en un geste depuis la liste (set_reservation_table, toute l'équipe, iPad compris).

begin;

do $$
begin
  if to_regprocedure('public._client_mail(text, uuid, text, text)') is null or to_regprocedure('public._booking_link(uuid)') is null then
    raise exception 'Il manque la mise à jour 0022 (e-mails des réservations). Exécute-la d''abord, puis relance celle-ci (0038).';
  end if;
  if to_regprocedure('public.can(text)') is null or to_regclass('public.events') is null then
    raise exception 'Il manque les mises à jour 0008 et 0010. Exécute-les d''abord, puis relance celle-ci (0038).';
  end if;
end $$;

-- ---------- Heures possibles pour un groupe ----------------------------------------------
-- Les heures d'ouverture du jour, sans plafond de personnes ni de places : l'équipe valide chaque demande.
-- Ne dépend pas de la réservation en ligne (comme la page des privatisations).
create or replace function public._group_slots(p_day date) returns setof time
language sql stable security definer set search_path = '' as $$
  select t::time
  from public.booking_settings s
  join public.opening_hours h on h.weekday = extract(isodow from p_day)::int and h.open
  cross join lateral generate_series(p_day + h.first_slot, p_day + h.last_slot, make_interval(mins => s.slot_minutes)) t
  where p_day <= (now() at time zone 'Europe/Paris')::date + 365
    and t >= (now() at time zone 'Europe/Paris') + make_interval(mins => s.min_lead_minutes)
    and (h.break_from is null or t::time < h.break_from or t::time >= h.break_to)
  order by t
$$;

create or replace function public.group_slots(p_day date) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_char(s, 'HH24:MI') order by s), '[]'::jsonb) from public._group_slots(p_day) s
$$;

-- ---------- Demande d'une grande table (page publique) -----------------------------------
-- Une réservation « à valider » (status pending, source en_ligne) : l'alerte « Demande à valider » part au gérant
-- (déclencheur des réservations) et le client reçoit l'accusé de sa demande s'il a donné son e-mail.
-- Renvoie {ok:true, id, code, emailed} ou {ok:false, error}.
create or replace function public.request_group_table(
  p_day date, p_slot time, p_party int, p_name text, p_company text, p_phone text, p_email text, p_message text, p_trap text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m      public.email_settings;
  v_id   uuid;
  v_code text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 20);
  tel    text := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');
  mail   text := lower(btrim(coalesce(p_email, '')));
  v_note text := left(concat_ws(' · ', nullif(btrim(coalesce(p_company, '')), ''), nullif(btrim(coalesce(p_message, '')), '')), 300);
  v_sent boolean := false;
begin
  if length(coalesce(p_trap, '')) > 0 then return jsonb_build_object('ok', false, 'error', 'contact'); end if;
  if length(btrim(coalesce(p_name, ''))) < 2 or length(tel) < 8 then return jsonb_build_object('ok', false, 'error', 'contact'); end if;
  if p_day is null or p_day < (now() at time zone 'Europe/Paris')::date then return jsonb_build_object('ok', false, 'error', 'day'); end if;
  if p_party is null or p_party < 2 or p_party > 500 then return jsonb_build_object('ok', false, 'error', 'guests'); end if;

  -- Garde-fous contre les envois en rafale (comme la réservation en ligne).
  if (select count(*) from public.reservations where source = 'en_ligne' and created_at > now() - interval '10 minutes') >= 20
     or (select count(*) from public.reservations
         where source = 'en_ligne' and phone = tel and status in ('pending', 'confirmed') and day >= (now() at time zone 'Europe/Paris')::date) >= 3 then
    return jsonb_build_object('ok', false, 'error', 'too_many');
  end if;
  if p_slot is null or not exists (select 1 from public._group_slots(p_day) t where t = p_slot) then
    return jsonb_build_object('ok', false, 'error', 'slot');
  end if;

  insert into public.reservations (day, slot, party, name, phone, email, note, source, code_hash, status)
    values (p_day, p_slot, p_party, left(btrim(p_name), 80), tel, mail, v_note, 'en_ligne', sha256(convert_to(v_code, 'UTF8')), 'pending')
    returning id into v_id;

  select * into m from public.email_settings;
  if m.confirm_booking and mail <> '' then
    v_sent := public._client_mail('demande', v_id, m.app_url || '#/reservation?r=' || v_id || '&c=' || v_code, '');
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'code', v_code, 'emailed', v_sent);
end $$;

-- ---------- Une privatisation qui n'en est pas une --------------------------------------
-- La demande devient une réservation confirmée (heure, personnes et table choisies par l'équipe) et quitte les événements.
-- Le client reçoit la confirmation par e-mail si l'équipe le demande et qu'il a une adresse.
create or replace function public.event_to_reservation(p_event uuid, p_slot time, p_party int, p_table text default '', p_notify boolean default false)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := public._member();
  e      public.events;
  c      public.customers;
  v_id   uuid;
  v_name text;
  v_n    int;
begin
  if not public.can('evenements') then
    raise exception 'Réservé au gérant et aux responsables des événements.' using errcode = '42501';
  end if;
  select * into e from public.events where id = p_event for update;
  if not found then raise exception 'Événement introuvable.' using errcode = 'P0001'; end if;
  if e.kind <> 'privatisation' then raise exception 'Seule une privatisation peut devenir une réservation.' using errcode = 'P0001'; end if;
  if p_slot is null then raise exception 'Indique l''heure.' using errcode = 'P0001'; end if;
  v_n := coalesce(p_party, e.guests);
  if v_n is null or v_n < 1 or v_n > 500 then raise exception 'Indique le nombre de personnes.' using errcode = 'P0001'; end if;

  if e.customer_id is not null then select * into c from public.customers where id = e.customer_id; end if;
  v_name := coalesce(nullif(btrim(c.name), ''), nullif(btrim(regexp_replace(e.title, '^Privatisation,\s*', '')), ''), e.title);
  insert into public.reservations (day, slot, party, name, phone, email, note, source, table_label, created_by, status)
    values (e.day, p_slot, v_n, left(v_name, 80), coalesce(c.phone, ''), lower(btrim(coalesce(c.email, ''))),
            left(concat_ws(' · ', nullif(btrim(coalesce(c.company, '')), ''), nullif(btrim(e.note), '')), 300),
            'telephone', left(btrim(coalesce(p_table, '')), 30), me, 'confirmed')
    returning id into v_id;
  delete from public.events where id = e.id;

  if coalesce(p_notify, false) and coalesce(c.email, '') <> '' and e.day >= (now() at time zone 'Europe/Paris')::date
     and (select confirm_booking from public.email_settings) then
    perform public._client_mail('confirmation', v_id, public._booking_link(v_id), '');
  end if;
  return v_id;
end $$;

-- ---------- Numéro de table -------------------------------------------------------------
-- Toute l'équipe, code PIN compris (comme une réservation). Vide : la table est retirée.
create or replace function public.set_reservation_table(p_id uuid, p_table text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public._member();
  update public.reservations set table_label = left(btrim(coalesce(p_table, '')), 30), updated_at = now() where id = p_id;
  if not found then raise exception 'Réservation introuvable.' using errcode = 'P0001'; end if;
end $$;

-- ---------- Droits ------------------------------------------------------------------------
revoke all on function public._group_slots(date), public.group_slots(date),
  public.request_group_table(date, time, int, text, text, text, text, text, text),
  public.event_to_reservation(uuid, time, int, text, boolean), public.set_reservation_table(uuid, text)
  from public, anon, authenticated;
grant execute on function public.group_slots(date), public.request_group_table(date, time, int, text, text, text, text, text, text)
  to anon, authenticated;
grant execute on function public.event_to_reservation(uuid, time, int, text, boolean) to authenticated;
grant execute on function public.set_reservation_table(uuid, text) to anon, authenticated;

commit;
