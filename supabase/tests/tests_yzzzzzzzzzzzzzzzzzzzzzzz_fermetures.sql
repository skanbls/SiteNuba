-- Tests de la migration 0039 : fermer la réservation en ligne un jour précis. Données inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
\set ines '''{"sub":"00000000-0000-0000-0000-000000000005"}'''
reset role;
reset request.headers;
-- Les tests de la 0038 ont relancé la 0038 (heures de groupe sans les jours fermés) : on repasse la 0039.
\ir ../migrations/0039_jours_fermes.sql
update public.profiles set active = true where email in ('theo@nuba.fr', 'ines@nuba.fr');
delete from public.profile_rights where area = 'reservations';
delete from public.booking_closures where true;
update public.booking_settings set online_enabled = true, capacity_per_slot = null, review_from = null where true;
update public.reservations set created_at = created_at - interval '1 day' where true;
-- Prochain mercredi, au moins trois jours après aujourd'hui.
create temp table t_close as select
  (current_date + 3 + ((3 - extract(isodow from current_date + 3)::int + 7) % 7))::date as d_wed,
  null::text as ticket;
grant select, update on t_close to anon, authenticated;

-- 1. Seuls le gérant et un responsable qui a l'accès « Réservations » ferment un jour
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.set_booking_closure((select d_wed from t_close), 'jour', ''); raise exception 'TEST: un équipier a fermé un jour';
  exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims = :ines;
do $$ begin
  begin perform public.set_booking_closure((select d_wed from t_close), 'jour', ''); raise exception 'TEST: une responsable sans l''accès a fermé un jour';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
insert into public.profile_rights (profile_id, area) select id, 'reservations' from public.profiles where email = 'ines@nuba.fr';
set role authenticated;
set request.jwt.claims = :ines;
do $$
declare wed date := (select d_wed from t_close);
begin
  begin perform public.set_booking_closure(current_date - 1, 'jour', ''); raise exception 'TEST: un jour passé';
  exception when raise_exception then null; end;
  begin perform public.set_booking_closure(wed, 'apres-midi', ''); raise exception 'TEST: moment inconnu';
  exception when raise_exception then null; end;
  perform public.set_booking_closure(wed, ' Soir ', '  Soirée privée, à bientôt !  ');
  assert (select part || '|' || note from public.booking_closures where day = wed) = 'soir|Soirée privée, à bientôt !', 'le soir est fermé, avec le message';
  assert (select created_by from public.booking_closures where day = wed) = public.my_profile_id(), 'on sait qui l''a fermé';
end $$;
reset role;

-- 2. Le soir fermé : plus d'heure du soir en ligne, ni pour un groupe ; le midi reste
set role anon;
set request.jwt.claims = '';
do $$
declare
  wed date := (select d_wed from t_close);
  s jsonb := public.booking_slots(wed, 2);
  g jsonb := public.group_slots(wed);
  i jsonb := public.booking_info();
  r jsonb;
begin
  assert s ? '12:30' and not s ? '19:00' and not s ? '20:00', 'le midi reste ouvert, pas le soir : ' || s::text;
  assert g ? '12:30' and not g ? '20:00', 'pareil pour une grande table : ' || g::text;
  assert i -> 'closed' @> jsonb_build_array(jsonb_build_object('day', wed, 'part', 'soir', 'note', 'Soirée privée, à bientôt !')),
    'la page publique connaît le jour fermé : ' || (i -> 'closed')::text;
  assert i ? 'review_from' and i ? 'open_weekdays' and i ? 'phone', 'booking_info garde sa forme';
  r := public.book_table(wed, '20:00', 2, 'Léa Robin', '0600000391', '', '', '');
  assert r ->> 'error' = 'slot', 'le soir est refusé : ' || r::text;
  r := public.request_group_table(wed, '20:00', 12, 'Léa Robin', '', '0600000391', '', '', '');
  assert r ->> 'error' = 'slot', 'la grande table du soir aussi : ' || r::text;
  r := public.book_table(wed, '12:30', 2, 'Léa Robin', '0600000391', '', '', '');
  assert (r ->> 'ok')::boolean, 'le midi se réserve : ' || r::text;
  assert (select count(*) from public.booking_closures) = 0, 'un inconnu ne lit pas les jours fermés';
end $$;
reset role;

-- 3. Toute la journée : plus rien en ligne ; l'équipe note encore au téléphone
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare
  wed date := (select d_wed from t_close);
  id uuid;
begin
  perform public.set_booking_closure(wed, 'jour', '');
  assert public.booking_slots(wed, 2) = '[]'::jsonb and public.group_slots(wed) = '[]'::jsonb, 'journée fermée en ligne';
  assert (select count(*) from public.reservations where day = wed and name = 'Léa Robin' and status = 'confirmed') = 1, 'la réservation déjà faite reste';
  id := public.save_reservation(null, wed, '20:00', 6, 'Famille Morel', '0600000392', '', '', 'telephone', '', false);
  assert id is not null, 'l''équipe note une réservation au téléphone';
end $$;
reset role;

-- 4. Sur l'iPad, par code PIN : on voit le jour fermé, on ne le change pas
set request.jwt.claims = :boss;
update t_close set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad salle fermetures')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare
  tok text := (public.claim_kiosk((select ticket from t_close))) ->> 'token';
  hugo uuid := (select (e ->> 'id')::uuid from jsonb_array_elements(public.kiosk_team(tok)) e where e ->> 'first_name' = 'Hugo');
begin
  update t_close set ticket = (public.kiosk_login(tok, hugo, '8642')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_close))::text, false) \gset ignore_
do $$ begin
  assert (select part from public.booking_closures where day = (select d_wed from t_close)) = 'jour', 'l''iPad voit le jour fermé';
  begin perform public.set_booking_closure((select d_wed from t_close), '', ''); raise exception 'TEST: l''iPad a rouvert un jour';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
reset role;

-- 5. Rouvrir
set role authenticated;
set request.jwt.claims = :ines;
do $$
declare wed date := (select d_wed from t_close);
begin
  perform public.set_booking_closure(wed, '', '');
  assert not exists (select 1 from public.booking_closures where day = wed), 'rouvert';
  assert public.booking_slots(wed, 2) ? '20:00', 'le soir se réserve de nouveau';
end $$;
reset role;

-- 6. Droits et relance
do $$ begin
  assert not has_function_privilege('anon', 'public.set_booking_closure(date, text, text)', 'execute'), 'pas de fermeture sans compte';
  assert not has_function_privilege('authenticated', 'public._booking_closed(date, time)', 'execute'), 'fonction interne fermée';
  assert not has_table_privilege('authenticated', 'public.booking_closures', 'insert'), 'on écrit seulement par la fonction';
end $$;
\ir ../migrations/0039_jours_fermes.sql
delete from public.reservations where phone in ('0600000391', '0600000392');
delete from public.profile_rights where area = 'reservations';
delete from public.booking_closures where true;
