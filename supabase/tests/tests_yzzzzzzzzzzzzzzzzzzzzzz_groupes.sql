-- Tests de la migration 0038 : grande table pour un groupe, privatisation changée en réservation, numéro de table. Données inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
\set ines '''{"sub":"00000000-0000-0000-0000-000000000005"}'''
reset role;
reset request.headers;
\ir ../migrations/0038_groupes_et_tables.sql
update public.profiles set active = true where email in ('theo@nuba.fr', 'ines@nuba.fr');
delete from public.profile_rights where area = 'evenements';
-- Un service d'envoi qui marche, une adresse d'envoi (des tests précédents les ont changés).
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
  headers jsonb default '{"Content-Type": "application/json"}', timeout_milliseconds int default 5000) returns bigint
language plpgsql security definer as $$
declare v bigint;
begin
  insert into net.sent (url, body, headers) values ($1, $2, $4) returning id into v;
  return v;
end $$;
insert into vault.decrypted_secrets (name, decrypted_secret) values ('brevo_api_key', 'xkeysib-test') on conflict (name) do nothing;
update public.email_settings set enabled = true, sender_email = 'reservation@nuba.fr', notify_email = 'boss@nuba.fr',
  confirm_booking = true, notify_booking = true where true;
-- La réservation en ligne coupée ne ferme pas les demandes de groupe (comme les privatisations).
update public.booking_settings set online_enabled = false where true;
update public.reservations set created_at = created_at - interval '1 day' where true;
delete from net.sent;
-- Prochain mercredi, au moins trois jours après aujourd'hui.
create temp table t_grp as select
  (current_date + 3 + ((3 - extract(isodow from current_date + 3)::int + 7) % 7))::date as d_wed,
  null::uuid as res, null::uuid as ev, null::uuid as ev2, null::text as ticket;
grant select, update on t_grp to anon, authenticated;

-- 1. Page publique : les heures d'un groupe, puis la demande
set role anon;
set request.jwt.claims = '';
do $$
declare
  wed date := (select d_wed from t_grp);
  s jsonb := public.group_slots(wed);
  r jsonb;
begin
  assert s ? '12:00' and s ? '20:00', 'les heures d''ouverture du mercredi : ' || s::text;
  assert public.group_slots((select d_wed from t_grp) - 2) = '[]'::jsonb, 'le lundi est fermé';
  r := public.request_group_table(wed, '20:00', 14, 'Léon Durand', 'Atelier Essai', '06 00 00 03 81', 'leon@exemple.fr', 'Pot de départ', 'robot');
  assert r ->> 'error' = 'contact', 'le piège à robots : ' || r::text;
  r := public.request_group_table(wed, '20:00', 14, 'L', '', '0600000381', '', '', '');
  assert r ->> 'error' = 'contact', 'nom trop court';
  r := public.request_group_table(wed, '20:00', 1, 'Léon Durand', '', '0600000381', '', '', '');
  assert r ->> 'error' = 'guests', 'une personne seule n''est pas un groupe';
  r := public.request_group_table(wed, '04:00', 14, 'Léon Durand', '', '0600000381', '', '', '');
  assert r ->> 'error' = 'slot', 'heure fermée';
  r := public.request_group_table(current_date - 1, '20:00', 14, 'Léon Durand', '', '0600000381', '', '', '');
  assert r ->> 'error' = 'day', 'jour passé';
  r := public.request_group_table(wed, '20:00', 14, ' Léon Durand ', 'Atelier Essai', '06 00 00 03 81', 'Leon@Exemple.fr', 'Pot de départ', '');
  assert (r ->> 'ok')::boolean and (r ->> 'emailed')::boolean, 'la demande est reçue : ' || r::text;
  update t_grp set res = (r ->> 'id')::uuid;
  assert public.my_booking((r ->> 'id')::uuid, r ->> 'code') ->> 'status' = 'pending', 'le client suit sa demande avec son lien';
end $$;
reset role;
do $$
declare
  x public.reservations;
  c net.sent;
begin
  select * into strict x from public.reservations where id = (select res from t_grp);
  assert x.status = 'pending' and x.source = 'en_ligne' and x.party = 14 and x.slot = '20:00' and x.name = 'Léon Durand'
     and x.phone = '0600000381' and x.email = 'leon@exemple.fr' and x.note = 'Atelier Essai · Pot de départ' and x.table_label = '',
    'une réservation à valider, pas un événement : ' || to_jsonb(x)::text;
  assert not exists (select 1 from public.events where title like '%Léon Durand%'), 'rien dans les événements';
  select * into strict c from net.sent where body -> 'to' -> 0 ->> 'email' = 'leon@exemple.fr';
  assert c.body ->> 'subject' = 'Votre demande de réservation à la Nuba', 'le client reçoit l''accusé de sa demande : ' || c.body::text;
  assert exists (select 1 from net.sent where body ->> 'subject' like 'Demande à valider : Léon Durand%14 personnes'
                 and body -> 'to' -> 0 ->> 'email' = 'boss@nuba.fr'), 'la Nuba est prévenue';
end $$;
-- Garde-fou : trois demandes à venir pour le même téléphone, la quatrième attend
set role anon;
do $$
declare
  wed date := (select d_wed from t_grp);
  r jsonb;
begin
  perform public.request_group_table(wed, '12:30', 12, 'Léon Durand', '', '0600000381', '', '', '');
  perform public.request_group_table(wed + 7, '12:30', 12, 'Léon Durand', '', '0600000381', '', '', '');
  r := public.request_group_table(wed + 14, '12:30', 12, 'Léon Durand', '', '0600000381', '', '', '');
  assert r ->> 'error' = 'too_many', 'trop de demandes pour un téléphone : ' || r::text;
end $$;
reset role;
delete from public.reservations where phone = '0600000381' and id <> (select res from t_grp);

-- 2. Une privatisation qui ne prend pas toute la salle devient une réservation
set role anon;
do $$
declare r jsonb;
begin
  r := public.request_private_event('privatisation', (select d_wed from t_grp), 18, 'Maya Roux', 'Studio Essai', '0600000382', 'maya@exemple.fr', 'Anniversaire, une grande table', '');
  assert (r ->> 'ok')::boolean, 'demande de privatisation : ' || r::text;
end $$;
reset role;
update t_grp set ev = (select id from public.events where title = 'Privatisation, Maya Roux'),
                 ev2 = (select id from public.events where kind = 'concert' limit 1);
delete from net.sent;
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.event_to_reservation((select ev from t_grp), '19:30', 18, '12', false); raise exception 'TEST: un équipier sans accès a changé un événement';
  exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims = :boss;
do $$
declare
  v_id uuid;
  x public.reservations;
begin
  begin perform public.event_to_reservation((select ev from t_grp), null, 18, '', false); raise exception 'TEST: sans heure';
  exception when raise_exception then null; end;
  if (select ev2 from t_grp) is not null then
    begin perform public.event_to_reservation((select ev2 from t_grp), '20:00', 40, '', false); raise exception 'TEST: un concert est devenu une réservation';
    exception when raise_exception then null; end;
  end if;
  v_id := public.event_to_reservation((select ev from t_grp), '19:30', null, ' 12 ', true);
  select * into strict x from public.reservations where reservations.id = v_id;
  assert x.status = 'confirmed' and x.source = 'telephone' and x.party = 18 and x.slot = '19:30' and x.name = 'Maya Roux'
     and x.phone = '0600000382' and x.email = 'maya@exemple.fr' and x.table_label = '12' and x.note = 'Studio Essai · Anniversaire, une grande table'
     and x.day = (select d_wed from t_grp) and x.created_by is not null,
    'réservation confirmée, avec la table : ' || to_jsonb(x)::text;
  assert not exists (select 1 from public.events where events.id = (select ev from t_grp)), 'l''événement a quitté la liste';
  assert not exists (select 1 from public.event_tasks where event_id = (select ev from t_grp)), 'ses tâches aussi';
end $$;
reset role;
do $$ begin
  assert exists (select 1 from net.sent where body -> 'to' -> 0 ->> 'email' = 'maya@exemple.fr' and body ->> 'subject' like 'Votre réservation à la Nuba, %'),
    'le client reçoit la confirmation quand l''équipe le demande';
  assert not exists (select 1 from net.sent where body ->> 'subject' like 'Demande à valider : Maya%'), 'pas d''alerte « à valider » pour une réservation prise par l''équipe';
end $$;
-- Une responsable qui a l'accès « Événements » le peut aussi
insert into public.profile_rights (profile_id, area) select id, 'evenements' from public.profiles where email = 'ines@nuba.fr';
set role anon;
select public.request_private_event('privatisation', (select d_wed from t_grp), 12, 'Nils Blanc', '', '0600000383', '', '', '') is not null as ok \gset
reset role;
update t_grp set ev = (select id from public.events where title = 'Privatisation, Nils Blanc');
set role authenticated;
set request.jwt.claims = :ines;
do $$
declare v_id uuid := public.event_to_reservation((select ev from t_grp), '12:30', 12, '', true);
begin
  assert (select name || '|' || table_label || '|' || email from public.reservations r where r.id = v_id) = 'Nils Blanc||', 'sans table ni e-mail';
end $$;
reset role;
delete from public.profile_rights where area = 'evenements';
do $$ begin
  assert not exists (select 1 from net.sent where body ->> 'subject' like 'Votre réservation à la Nuba, %' and body::text like '%Nils%'), 'sans adresse, pas d''e-mail';
end $$;

-- 3. Le numéro de table : toute l'équipe, l'iPad compris, jamais un inconnu
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  perform public.set_reservation_table((select res from t_grp), ' Terrasse 4 ');
  assert (select table_label from public.reservations where id = (select res from t_grp)) = 'Terrasse 4', 'un équipier note la table';
  begin perform public.set_reservation_table(gen_random_uuid(), '3'); raise exception 'TEST: réservation inconnue';
  exception when raise_exception then null; end;
end $$;
reset role;
set request.jwt.claims = :boss;
update t_grp set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad salle groupes')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare
  tok text := (public.claim_kiosk((select ticket from t_grp))) ->> 'token';
  hugo uuid := (select (e ->> 'id')::uuid from jsonb_array_elements(public.kiosk_team(tok)) e where e ->> 'first_name' = 'Hugo');
begin
  begin perform public.set_reservation_table((select res from t_grp), '9'); raise exception 'TEST: un inconnu a noté une table';
  exception when insufficient_privilege then null; end;
  update t_grp set ticket = (public.kiosk_login(tok, hugo, '8642')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_grp))::text, false) \gset ignore_
do $$ begin
  perform public.set_reservation_table((select res from t_grp), '7');
  assert (select table_label from public.reservations where id = (select res from t_grp)) = '7', 'l''iPad note la table';
  perform public.set_reservation_table((select res from t_grp), '   ');
  assert (select table_label from public.reservations where id = (select res from t_grp)) = '', 'l''iPad retire la table';
  begin perform public.event_to_reservation(gen_random_uuid(), '20:00', 10, '', false); raise exception 'TEST: l''iPad a changé un événement';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
reset role;

-- 4. Droits et relance
do $$ begin
  assert not has_function_privilege('anon', 'public._group_slots(date)', 'execute'), 'fonction interne fermée';
  assert has_function_privilege('anon', 'public.request_group_table(date, time, int, text, text, text, text, text, text)', 'execute'), 'page publique';
  assert not has_function_privilege('anon', 'public.event_to_reservation(uuid, time, int, text, boolean)', 'execute'), 'pas de privatisation changée sans compte';
end $$;
\ir ../migrations/0038_groupes_et_tables.sql
delete from public.reservations where phone in ('0600000381', '0600000382', '0600000383');
delete from public.customers where phone in ('0600000382', '0600000383');
update public.booking_settings set online_enabled = true where true;
update public.email_settings set sender_email = '' where true;
delete from net.sent;
