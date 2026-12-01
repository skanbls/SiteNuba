-- =====================================================================
-- 0033 · Notifications de l'appli (Web Push) : planning publié ou modifié
--
-- Chacun active les notifications sur son téléphone, dans Mon compte (avec son compte, jamais avec
-- le code PIN de l'iPad partagé). Quand son planning change, ou qu'un planning est publié pour lui
-- (seulement des services ajoutés), il reçoit une notification en même temps que l'e-mail
-- récapitulatif (send_shift_notices, 5 minutes après le dernier changement).
--
-- L'envoi passe par la fonction Edge « push » (supabase/functions/push/index.ts, à coller une fois
-- dans Supabase) : la base met les notifications dans la file push_outbox et appelle la fonction
-- par pg_net ; la fonction chiffre, signe (clés VAPID créées au premier appel, la privée dans le
-- coffre Vault sous le nom « push_vapid_private ») et rend compte. Un envoi ne bloque jamais rien.
-- =====================================================================
begin;

do $$ begin
  if to_regprocedure('public.send_shift_notices(timestamp with time zone)') is null then
    raise exception 'Il manque une mise à jour plus ancienne. Exécute d''abord la 0027, puis relance celle-ci (0033).';
  end if;
end $$;

-- ---------- Tables ------------------------------------------------------------------------
-- Un abonnement par appareil (le navigateur le donne) ; il suit la personne connectée.
create table public.push_subscriptions (
  id          uuid primary key default gen_random_uuid(),
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  endpoint    text not null unique check (endpoint ~ '^https://[^\s]+$' and length(endpoint) <= 1000),
  p256dh      text not null check (p256dh ~ '^[A-Za-z0-9_-]{80,100}$'),
  auth        text not null check (auth ~ '^[A-Za-z0-9_-]{16,32}$'),
  device      text not null default '' check (length(device) <= 120),
  created_at  timestamptz not null default now(),
  last_ok_at  timestamptz,
  last_error  text not null default ''
);
create index push_subscriptions_profile on public.push_subscriptions (profile_id);

-- Réglage unique : la clé publique VAPID et l'adresse de la fonction. Rien de secret ici.
create table public.push_config (
  id           boolean primary key default true check (id),
  public_key   text not null default '',
  function_url text not null default '',
  updated_at   timestamptz not null default now()
);
insert into public.push_config default values;

-- File d'envoi : une ligne par appareil et par notification.
create table public.push_outbox (
  id              bigint generated always as identity primary key,
  subscription_id uuid not null references public.push_subscriptions (id) on delete cascade,
  profile_id      uuid references public.profiles (id) on delete cascade,
  kind            text not null,
  payload         jsonb not null,
  created_at      timestamptz not null default now(),
  claimed_at      timestamptz,
  tries           smallint not null default 0,
  sent_at         timestamptz,
  status          int,
  error           text not null default ''
);
create index push_outbox_pending on public.push_outbox (id) where sent_at is null;

alter table public.push_subscriptions enable row level security;
alter table public.push_config enable row level security;
alter table public.push_outbox enable row level security;
revoke all on public.push_subscriptions, public.push_config, public.push_outbox from anon, authenticated;
-- Chacun voit les appareils où ses notifications sont actives (pas avec le code PIN).
grant select on public.push_subscriptions to authenticated;
create policy "notifications: mes appareils" on public.push_subscriptions
  for select to authenticated using (profile_id = (select public.my_profile_id()));

-- ---------- Côté appli ----------------------------------------------------------------------
-- La clé publique, pour s'abonner (vide tant que la fonction n'a jamais tourné).
create function public.push_public_key() returns text
language sql stable security definer set search_path = '' as $$
  select public_key from public.push_config
$$;

-- Enregistre l'appareil pour la personne connectée (avec son compte).
create function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_device text default '') returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me   uuid := public.my_profile_id();
  v_id uuid;
begin
  -- Pas de code PIN : la fonction n'est ouverte qu'aux comptes (rôle authenticated).
  if me is null then
    raise exception 'Connecte-toi avec ton compte pour activer les notifications.' using errcode = '42501';
  end if;
  insert into public.push_subscriptions (profile_id, endpoint, p256dh, auth, device)
    values (me, btrim(p_endpoint), btrim(p_p256dh), btrim(p_auth), left(btrim(coalesce(p_device, '')), 120))
  on conflict (endpoint) do update
    set profile_id = excluded.profile_id, p256dh = excluded.p256dh, auth = excluded.auth, device = excluded.device,
        created_at = now(), last_error = ''
  returning id into v_id;
  -- Dix appareils au plus par personne : les plus anciens partent.
  delete from public.push_subscriptions
    where profile_id = me and id in (select id from public.push_subscriptions where profile_id = me order by created_at desc offset 10);
  return v_id;
end $$;

create function public.push_unsubscribe(p_endpoint text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.push_subscriptions where endpoint = btrim(p_endpoint) and profile_id = public.my_profile_id();
end $$;

-- Appelle la fonction d'envoi. Ne lève jamais d'erreur.
create function public._push_kick() returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_url text;
begin
  select function_url into v_url from public.push_config;
  if coalesce(v_url, '') = '' then return false; end if;
  perform net.http_post(url := v_url, body := '{}'::jsonb, headers := '{"Content-Type": "application/json"}'::jsonb);
  return true;
exception when others then
  return false;
end $$;

-- Met une notification dans la file pour chaque appareil de la personne. Ne lève jamais d'erreur.
create function public._push_queue(p_profile uuid, p_kind text, p_title text, p_body text, p_url text default '#/') returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  insert into public.push_outbox (subscription_id, profile_id, kind, payload)
    select s.id, s.profile_id, p_kind,
           jsonb_build_object('title', left(p_title, 80), 'body', left(coalesce(p_body, ''), 400), 'url', coalesce(p_url, '#/'), 'tag', p_kind)
    from public.push_subscriptions s where s.profile_id = p_profile;
  get diagnostics v_n = row_count;
  return v_n;
exception when others then
  return 0;
end $$;

-- Notification d'essai sur ses propres appareils.
create function public.push_test() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := public.my_profile_id();
  v_n int;
begin
  if me is null then
    raise exception 'Connecte-toi avec ton compte.' using errcode = '42501';
  end if;
  v_n := public._push_queue(me, 'essai', 'Nuba Gestion', 'Les notifications marchent sur cet appareil.', '#/compte');
  return jsonb_build_object('queued', v_n, 'kicked', v_n > 0 and public._push_kick());
end $$;

-- Le gérant enregistre l'adresse de la fonction (l'appli la connaît : adresse du projet + /functions/v1/push).
create function public.push_setup(p_function_url text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_gerant() then raise exception 'Réservé au gérant.' using errcode = '42501'; end if;
  if coalesce(p_function_url, '') !~ '^(https://[a-z0-9-]+\.supabase\.co|http://(127\.0\.0\.1|localhost)(:[0-9]+)?)/functions/v1/push$' then
    raise exception 'Adresse de fonction inattendue.' using errcode = '22023';
  end if;
  update public.push_config set function_url = p_function_url, updated_at = now() where id;
end $$;

-- État pour Administration (gérant).
create function public.push_status() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_gerant() then raise exception 'Réservé au gérant.' using errcode = '42501'; end if;
  return (select jsonb_build_object(
    'function_url', c.function_url,
    'ready', c.public_key <> '',
    'devices', (select count(*) from public.push_subscriptions),
    'people', (select count(distinct profile_id) from public.push_subscriptions),
    'sent_today', (select count(*) from public.push_outbox where sent_at > now() - interval '24 hours' and status between 200 and 299),
    'waiting', (select count(*) from public.push_outbox where sent_at is null),
    'last_error', coalesce((select error from public.push_outbox where error <> '' order by id desc limit 1), ''))
    from public.push_config c);
end $$;

-- ---------- Côté fonction Edge (clé de service seulement) ---------------------------------
create function public.push_keys() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  c   public.push_config;
  v_p text;
  v_s text;
begin
  select * into c from public.push_config;
  if c.public_key = '' then return null; end if;
  select decrypted_secret into v_p from vault.decrypted_secrets where name = 'push_vapid_private';
  if v_p is null then return null; end if;
  select coalesce(nullif(app_url, ''), 'https://nuba.app/') into v_s from public.email_settings;
  return jsonb_build_object('public_key', c.public_key, 'private_jwk', v_p, 'subject', coalesce(v_s, 'https://nuba.app/'));
end $$;

-- Garde les clés créées par la fonction (seulement s'il n'y en a pas encore).
create function public.push_set_keys(p_public text, p_private text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if p_public !~ '^[A-Za-z0-9_-]{80,100}$' or coalesce(p_private, '') !~ '^\{.*"d".*\}$' then
    raise exception 'Clés illisibles.' using errcode = '22023';
  end if;
  if exists (select 1 from public.push_config where public_key <> '')
     and exists (select 1 from vault.decrypted_secrets where name = 'push_vapid_private') then
    return false;
  end if;
  select id into v_id from vault.decrypted_secrets where name = 'push_vapid_private';
  if v_id is null then
    perform vault.create_secret(p_private, 'push_vapid_private', 'Clé privée des notifications de l''appli (VAPID)');
  else
    perform vault.update_secret(v_id, p_private);
  end if;
  update public.push_config set public_key = p_public, updated_at = now() where id;
  -- Les anciens abonnements étaient liés à d'autres clés : ils ne marcheront plus.
  delete from public.push_subscriptions where true;
  return true;
end $$;

-- Prend un lot à envoyer (une notification réclamée et sans réponse depuis 2 minutes est reprise).
create function public.push_batch(p_limit int default 50) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  with picked as (
    select o.id from public.push_outbox o
    where o.sent_at is null and (o.claimed_at is null or o.claimed_at < now() - interval '2 minutes')
    order by o.id limit greatest(1, least(coalesce(p_limit, 50), 200))
    for update skip locked
  ), upd as (
    update public.push_outbox o set claimed_at = now(), tries = o.tries + 1
    from picked where o.id = picked.id
    returning o.id, o.subscription_id, o.payload
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'payload', u.payload) order by u.id), '[]'::jsonb)
    into v
  from upd u join public.push_subscriptions s on s.id = u.subscription_id;
  -- Trop vieux ou trop essayé : abandonné.
  update public.push_outbox set sent_at = now(), error = coalesce(nullif(error, ''), 'abandonné')
    where sent_at is null and (created_at < now() - interval '1 day' or tries >= 4);
  return v;
end $$;

-- Ce que la fonction a obtenu : envoyé, appareil parti (404/410 : abonnement retiré) ou erreur.
create function public.push_done(p_results jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r  jsonb;
  st int;
begin
  for r in select * from jsonb_array_elements(coalesce(p_results, '[]'::jsonb)) loop
    st := coalesce((r ->> 'status')::int, 0);
    if st between 200 and 299 then
      update public.push_outbox set sent_at = now(), status = st, error = '' where id = (r ->> 'id')::bigint;
      update public.push_subscriptions s set last_ok_at = now(), last_error = ''
        from public.push_outbox o where o.id = (r ->> 'id')::bigint and s.id = o.subscription_id;
    elsif st in (404, 410) then
      delete from public.push_subscriptions s using public.push_outbox o
        where o.id = (r ->> 'id')::bigint and s.id = o.subscription_id;
    else
      update public.push_outbox set status = st, error = left(coalesce(r ->> 'error', ''), 300), claimed_at = null
        where id = (r ->> 'id')::bigint;
      update public.push_subscriptions s set last_error = left(st || ' ' || coalesce(r ->> 'error', ''), 300)
        from public.push_outbox o where o.id = (r ->> 'id')::bigint and s.id = o.subscription_id;
    end if;
  end loop;
end $$;

-- ---------- Planning : e-mail et notification ---------------------------------------------
-- Comme en 0027, plus la notification : « Ton planning est publié » quand il n'y a que des ajouts,
-- sinon « Ton planning a changé ». La notification part même si les e-mails sont coupés.
create or replace function public.send_shift_notices(p_now timestamptz default now()) returns int
language plpgsql security definer set search_path = '' as $$
declare
  m       public.email_settings;
  p       record;
  c       record;
  v_body  text;
  v_short text;
  v_n     int;
  v_add   int;
  v_sent  int := 0;
  v_push  int := 0;
begin
  select * into m from public.email_settings;
  for p in
    select pr.id, pr.first_name, pr.email, count(*) as n, max(sc.created_at) as last_at
    from public.shift_changes sc join public.profiles pr on pr.id = sc.profile_id
    where sc.emailed_at is null
    group by pr.id, pr.first_name, pr.email
    having max(sc.created_at) < p_now - interval '5 minutes'
  loop
    v_body := '';
    v_short := '';
    v_n := 0;
    v_add := 0;
    -- Un même service ajouté puis retiré (ou l'inverse) avant l'envoi ne compte pas ; sinon, seul le dernier état est dit.
    for c in
      select * from public.shift_changes c0 where c0.profile_id = p.id and c0.emailed_at is null and c0.ends_at > p_now
        and not (c0.kind in ('added', 'removed') and (
          exists (select 1 from public.shift_changes c1
                  where c1.profile_id = c0.profile_id and c1.emailed_at is null and c1.kind in ('added', 'removed')
                    and c1.starts_at = c0.starts_at and c1.ends_at = c0.ends_at and c1.id > c0.id)
          or (select count(*) filter (where c1.kind = 'added') - count(*) filter (where c1.kind = 'removed')
              from public.shift_changes c1
              where c1.profile_id = c0.profile_id and c1.emailed_at is null and c1.kind in ('added', 'removed')
                and c1.starts_at = c0.starts_at and c1.ends_at = c0.ends_at) = 0))
      order by c0.starts_at, c0.id
    loop
      v_n := v_n + 1;
      if c.kind = 'added' then v_add := v_add + 1; end if;
      if v_n <= 15 then
        v_body := v_body || E'\n' || case c.kind
          when 'added' then '+ Ajouté : ' || public._shift_label(c.starts_at, c.ends_at, c.area)
          when 'removed' then '– Retiré : ' || public._shift_label(c.starts_at, c.ends_at, c.area)
          else '~ Modifié : ' || public._shift_label(c.starts_at, c.ends_at, c.area)
               || ' (avant : ' || public._fr_time((c.old_starts_at at time zone 'Europe/Paris')::time) || ' – '
               || public._fr_time((c.old_ends_at at time zone 'Europe/Paris')::time)
               || case when coalesce(c.old_area, '') <> coalesce(c.area, '') and coalesce(c.old_area, '') <> '' then ', ' || c.old_area else '' end || ')'
          end;
      end if;
      if v_n <= 3 then
        v_short := v_short || case when v_n > 1 then E'\n' else '' end || case c.kind
          when 'added' then '+ ' when 'removed' then '– ' else '~ ' end || public._shift_label(c.starts_at, c.ends_at, c.area);
      end if;
    end loop;
    if v_n > 15 then v_body := v_body || E'\n… et ' || (v_n - 15) || ' autre(s) changement(s), à voir dans l''appli.'; end if;
    if v_n > 3 then v_short := v_short || E'\n… et ' || (v_n - 3) || ' autre' || case when v_n > 4 then 's' else '' end; end if;

    if v_n > 0 and m.enabled and m.notify_planning and coalesce(p.email, '') <> '' and public._email_queue('planning', p.email,
         'Ton planning a changé (' || v_n || ' changement' || case when v_n > 1 then 's' else '' end || ')',
         'Bonjour ' || p.first_name || E',\n\nTon planning à la Nuba a changé :\n' || v_body
         || E'\n\n[[Voir mon planning|' || m.app_url || '#/planning]]'
         || E'\n\n' || m.signature) then
      v_sent := v_sent + 1;
    end if;
    if v_n > 0 then
      v_push := v_push + public._push_queue(p.id, 'planning',
        case when v_add = v_n then 'Ton planning est publié' else 'Ton planning a changé' end,
        case when v_add = v_n then v_n || ' service' || case when v_n > 1 then 's' else '' end || E' :\n' else '' end || v_short,
        '#/planning');
    end if;
    update public.shift_changes set emailed_at = p_now where profile_id = p.id and emailed_at is null and created_at <= p.last_at;
  end loop;
  if v_push > 0 or exists (select 1 from public.push_outbox where sent_at is null and claimed_at is null) then
    perform public._push_kick();
  end if;
  -- Ménage : les changements vus et envoyés de plus de 60 jours, les notifications de plus de 30 jours.
  delete from public.shift_changes where created_at < p_now - interval '60 days';
  delete from public.push_outbox where created_at < p_now - interval '30 days';
  return v_sent;
end $$;

-- Le récapitulatif part plus vite : la tâche planifiée passe de 10 à 5 minutes.
do $$ begin
  if to_regclass('cron.job') is not null then
    execute 'select cron.schedule($1, $2, $3)' using 'nuba-planning', '*/5 * * * *', 'select public.send_shift_notices()';
  end if;
exception when others then null;
end $$;

-- ---------- Droits ------------------------------------------------------------------------
revoke all on function public.push_public_key(), public.push_subscribe(text, text, text, text), public.push_unsubscribe(text),
  public._push_kick(), public._push_queue(uuid, text, text, text, text), public.push_test(), public.push_setup(text),
  public.push_status(), public.push_keys(), public.push_set_keys(text, text), public.push_batch(int), public.push_done(jsonb),
  public.send_shift_notices(timestamptz)
  from public, anon, authenticated;
grant execute on function public.push_public_key(), public.push_subscribe(text, text, text, text), public.push_unsubscribe(text),
  public.push_test(), public.push_setup(text), public.push_status() to authenticated;
grant execute on function public.push_keys(), public.push_set_keys(text, text), public.push_batch(int), public.push_done(jsonb) to service_role;

commit;
