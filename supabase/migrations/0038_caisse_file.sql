-- Nuba Gestion · 0038 : la caisse automatique lit tous les jours en attente, la dernière demande d'abord.
-- À exécuter après la 0037. Se relance sans risque.
--
-- Chaque appel de la fonction « caisse » prend 3 jours. « Lire ce jour » passait après les jours mis en attente
-- par la relecture de chaque heure, et personne ne rappelait la fonction pour la suite. Désormais la demande la plus
-- récente passe d'abord, et la base rappelle la fonction tant que des jours attendent.

begin;

do $$
begin
  if to_regprocedure('public.cash_sync_batch(int)') is null or to_regprocedure('public.cash_sync_done(jsonb)') is null then
    raise exception 'Il manque la mise à jour 0035 (caisse automatique). Exécute-la d''abord, puis la 0037, puis relance celle-ci (0038).';
  end if;
  if to_regprocedure('public.cash_auto_check(date)') is null then
    raise exception 'Il manque la mise à jour 0037 (diagnostic de la caisse). Exécute-la d''abord, puis relance celle-ci (0038).';
  end if;
end $$;

create or replace function public.cash_sync_batch(p_limit int default 3) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v  jsonb;
  a  public.cash_auto;
  zk text;
  yk text;
begin
  update public.cash_sync set status = 'error', finished_at = now(),
      error = coalesce(nullif(error, ''), 'La lecture n''a pas abouti (5 essais).')
    where status in ('queued', 'running') and tries >= 5 and coalesce(started_at, requested_at) < now() - interval '3 minutes';
  with picked as (
    select s.day from public.cash_sync s
    where s.tries < 5 and (s.status = 'queued' or (s.status = 'running' and s.started_at < now() - interval '3 minutes'))
    order by s.requested_at desc, s.day desc limit greatest(1, least(coalesce(p_limit, 3), 7))  -- la dernière demande d'abord, puis le jour le plus récent
    for update skip locked
  ), upd as (
    update public.cash_sync s set status = 'running', started_at = now(), tries = s.tries + 1
    from picked where s.day = picked.day
    returning s.day
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'day', u.day,
      'from_local', u.day::text || ' 05:00:00',
      'until_local', to_char(least((now() at time zone 'Europe/Paris') - interval '1 minute', (u.day + 1) + time '05:00'), 'YYYY-MM-DD HH24:MI:SS'))
    order by u.day), '[]'::jsonb) into v
  from upd u;
  if jsonb_array_length(v) = 0 then
    return jsonb_build_object('jobs', v);
  end if;
  select * into a from public.cash_auto;
  select decrypted_secret into zk from vault.decrypted_secrets where name = 'zelty_api_key';
  select decrypted_secret into yk from vault.decrypted_secrets where name = 'yavin_api_key';
  return jsonb_build_object('jobs', v, 'zelty_key', nullif(btrim(coalesce(zk, '')), ''), 'yavin_key', nullif(btrim(coalesce(yk, '')), ''),
                            'serials', to_jsonb(a.yavin_serials));
end $$;

-- Ce que la fonction a lu. Une source en erreur garde sa dernière lecture réussie.
-- p = {results: [{day, zelty: {ok, …, diag}, yavin: {ok, …, diag}}], methods: [{id, name, guess}], terminals: ["…"]}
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
  -- D'autres jours attendent : la fonction est rappelée (chaque appel en prend 3 ; un jour en échec s'arrête à 5 essais).
  if exists (select 1 from public.cash_sync where status = 'queued' and tries < 5) then
    perform public._cash_kick();
  end if;
end $$;

-- Mêmes droits qu'avant : la fonction Edge seulement, avec la clé de service.
revoke all on function public.cash_sync_batch(int), public.cash_sync_done(jsonb) from public, anon, authenticated;
grant execute on function public.cash_sync_batch(int), public.cash_sync_done(jsonb) to service_role;

commit;
