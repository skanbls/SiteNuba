-- Tests de la migration 0033 : notifications de l'appli (Web Push). Clés et adresses inventées.
\set ON_ERROR_STOP on
\set boss  '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo  '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
update public.profiles set active = true where email = 'theo@nuba.fr';
delete from public.shift_changes where true;
delete from net.sent where true;
create temp table t_push as select (select id from public.profiles where email = 'theo@nuba.fr') as theo,
  repeat('B', 87) as p256dh, repeat('a', 22) as auth;
grant select on t_push to anon, authenticated, service_role;

-- 1. Théo active les notifications sur son téléphone ; sans compte, c'est refusé
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare v uuid;
begin
  assert coalesce(public.push_public_key(), '') = '', 'pas encore de clé';
  v := public.push_subscribe('https://web.push.apple.com/abc', (select p256dh from t_push), (select auth from t_push), 'iPhone');
  assert v is not null;
  -- Le même appareil réinscrit garde sa ligne.
  assert public.push_subscribe('https://web.push.apple.com/abc', (select p256dh from t_push), (select auth from t_push), 'iPhone') = v, 'même appareil';
  assert (select count(*) from public.push_subscriptions) = 1, 'il voit son appareil';
  begin perform public.push_subscribe('http://pas-https/x', (select p256dh from t_push), (select auth from t_push)); raise exception 'TEST: adresse non https acceptée';
  exception when check_violation then null; end;
  begin perform public.push_setup('https://projet.supabase.co/functions/v1/push'); raise exception 'TEST: un équipier a réglé la fonction';
  exception when insufficient_privilege then null; end;
  begin perform public.push_batch(); raise exception 'TEST: un équipier a pris la file';
  exception when insufficient_privilege then null; end;
  begin perform public.push_keys(); raise exception 'TEST: un équipier a lu la clé privée';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set role anon;
do $$ begin
  begin perform public.push_subscribe('https://web.push.apple.com/pin', (select p256dh from t_push), (select auth from t_push)); raise exception 'TEST: anon abonné';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.push_subscriptions; raise exception 'TEST: anon lit les abonnements';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 2. Le gérant règle l'adresse de la fonction ; une adresse quelconque est refusée
set role authenticated;
set request.jwt.claims = :boss;
do $$ begin
  begin perform public.push_setup('https://pirate.example/functions/v1/push'); raise exception 'TEST: adresse étrangère acceptée';
  exception when invalid_parameter_value then null; end;
  perform public.push_setup('https://projet-test.supabase.co/functions/v1/push');
  assert (public.push_status() ->> 'devices')::int = 1 and not (public.push_status() ->> 'ready')::boolean, 'état';
  assert (select count(*) from public.push_subscriptions) = 0, 'le gérant ne voit pas les appareils des autres';
end $$;
reset role;

-- 3. La fonction crée ses clés une fois (clé privée au coffre)
set role service_role;
do $$ begin
  assert public.push_keys() is null, 'pas de clés';
  begin perform public.push_set_keys('court', '{}'); raise exception 'TEST: clés illisibles acceptées';
  exception when invalid_parameter_value then null; end;
  assert public.push_set_keys(repeat('K', 87), '{"kty":"EC","d":"secret-test"}'), 'clés gardées';
  assert not public.push_set_keys(repeat('L', 87), '{"kty":"EC","d":"autre"}'), 'une seule fois';
  assert public.push_keys() ->> 'public_key' = repeat('K', 87) and public.push_keys() ->> 'private_jwk' like '%secret-test%', 'clés relues';
end $$;
reset role;
do $$ begin
  assert (select decrypted_secret from vault.decrypted_secrets where name = 'push_vapid_private') like '%secret-test%', 'au coffre';
  assert (select count(*) from public.push_subscriptions) = 0, 'les abonnements faits avec d''autres clés partent';
end $$;
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  assert public.push_public_key() = repeat('K', 87), 'la clé publique est lisible';
  perform public.push_subscribe('https://web.push.apple.com/abc', (select p256dh from t_push), (select auth from t_push), 'iPhone');
end $$;
reset role;

-- 4. Un planning publié pour Théo : notification « publié », puis un changement : « a changé »
insert into public.shifts (profile_id, starts_at, ends_at, area)
  select theo, ((current_date + 3) + time '18:00') at time zone 'Europe/Paris', ((current_date + 3) + time '23:00') at time zone 'Europe/Paris', 'Salle' from t_push
  union all
  select theo, ((current_date + 4) + time '11:00') at time zone 'Europe/Paris', ((current_date + 4) + time '15:00') at time zone 'Europe/Paris', 'Salle' from t_push;
update public.email_settings set enabled = false where true;
do $$
declare o public.push_outbox;
begin
  perform public.send_shift_notices(now() + interval '6 minutes');
  select * into o from public.push_outbox where kind = 'planning' order by id desc limit 1;
  assert o.payload ->> 'title' = 'Ton planning est publié', 'titre : ' || o.payload::text;
  assert o.payload ->> 'body' like E'2 services :\n+ %Salle\n+ %Salle', 'texte : ' || (o.payload ->> 'body');
  assert o.payload ->> 'url' = '#/planning' and o.payload ->> 'tag' = 'planning';
  assert (select count(*) from net.sent where url = 'https://projet-test.supabase.co/functions/v1/push') = 1, 'la fonction est appelée';
end $$;
update public.shifts set ends_at = ends_at + interval '1 hour' where profile_id = (select theo from t_push) and area = 'Salle'
  and starts_at = ((current_date + 3) + time '18:00') at time zone 'Europe/Paris';
do $$ begin
  perform public.send_shift_notices(now() + interval '12 minutes');
  assert (select payload ->> 'title' from public.push_outbox where kind = 'planning' order by id desc limit 1) = 'Ton planning a changé', 'changement';
  assert (select count(*) from public.push_outbox where kind = 'planning') = 2, 'une notification par envoi';
end $$;

-- 5. La fonction prend la file et rend compte : envoyé, puis appareil parti
set role service_role;
do $$
declare
  b jsonb;
begin
  b := public.push_batch();
  assert jsonb_array_length(b) = 2 and b #>> '{0,endpoint}' = 'https://web.push.apple.com/abc' and b #>> '{0,p256dh}' = repeat('B', 87), 'lot : ' || b::text;
  assert jsonb_array_length(public.push_batch()) = 0, 'déjà réclamé';
  perform public.push_done(jsonb_build_array(jsonb_build_object('id', (b #>> '{0,id}')::bigint, 'status', 201, 'error', ''),
                                             jsonb_build_object('id', (b #>> '{1,id}')::bigint, 'status', 500, 'error', 'panne')));
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.push_outbox where sent_at is not null and status = 201) = 1, 'un envoyé';
  assert (select error from public.push_outbox where status = 500) = 'panne' and (select claimed_at from public.push_outbox where status = 500) is null, 'l''autre sera repris';
  assert (select last_ok_at from public.push_subscriptions) is not null;
end $$;
set role service_role;
do $$
declare b jsonb;
begin
  b := public.push_batch();
  assert jsonb_array_length(b) = 1, 'repris';
  perform public.push_done(jsonb_build_array(jsonb_build_object('id', (b #>> '{0,id}')::bigint, 'status', 410, 'error', 'Gone')));
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.push_subscriptions) = 0, 'appareil parti : abonnement retiré';
end $$;

-- 6. Essai depuis Mon compte, et désabonnement
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  perform public.push_subscribe('https://fcm.googleapis.com/fcm/send/xyz', (select p256dh from t_push), (select auth from t_push), 'Android');
  r := public.push_test();
  assert (r ->> 'queued')::int = 1 and (r ->> 'kicked')::boolean, 'essai : ' || r::text;
  perform public.push_unsubscribe('https://fcm.googleapis.com/fcm/send/xyz');
  assert (select count(*) from public.push_subscriptions) = 0, 'désabonné';
end $$;
reset role;
update public.email_settings set enabled = true where true;
delete from public.push_outbox where true;
delete from public.shifts where profile_id = (select theo from t_push) and area = 'Salle' and starts_at > now();
delete from public.shift_changes where true;
