-- Nuba Gestion · 0037 : pourquoi la fonction « caisse » ne répond pas.
-- À exécuter après la 0035 (et la 0036). Se relance sans risque.
--
-- La base garde le numéro du dernier appel de la fonction (pg_net). « Lire ce jour » (Administration) relit alors la
-- réponse de Supabase : fonction introuvable (404), « Enforce JWT verification » encore coché (401), fonction qui ne
-- démarre pas (5xx), clé de service refusée (réponse de la fonction elle-même)… et le dit simplement.

begin;

do $$
begin
  if to_regprocedure('public.cash_sync_request(date, boolean)') is null or to_regclass('public.cash_auto') is null then
    raise exception 'Il manque la mise à jour 0035 (caisse automatique). Exécute-la d''abord, puis relance celle-ci (0037).';
  end if;
end $$;

alter table public.cash_auto
  add column if not exists last_kick    bigint,       -- numéro de la dernière demande pg_net vers la fonction
  add column if not exists last_kick_at timestamptz;  -- et son heure

-- Appelle la fonction de lecture et note le numéro de la demande. Ne lève jamais d'erreur.
create or replace function public._cash_kick() returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_url text;
  v_id  bigint;
begin
  select function_url into v_url from public.cash_auto;
  if coalesce(v_url, '') = '' then return false; end if;
  select net.http_post(url := v_url, body := '{}'::jsonb, headers := '{"Content-Type": "application/json"}'::jsonb) into v_id;
  update public.cash_auto set last_kick = v_id, last_kick_at = now() where id;
  return true;
exception when others then
  return false;
end $$;

-- Ce qui s'est passé au dernier appel : la réponse de Supabase (gardée six heures par pg_net) et l'état du jour demandé.
-- Rien de secret : ni clé ni montant. Gérant et responsables de la caisse.
create or replace function public.cash_auto_check(p_day date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  a     public.cash_auto;
  s     public.cash_sync;
  v_net boolean := to_regclass('net._http_response') is not null;
  v_res jsonb;
begin
  if not public.can('caisse') then raise exception 'Réservé au gérant et aux responsables de la caisse.' using errcode = '42501'; end if;
  select * into a from public.cash_auto;
  if v_net and a.last_kick is not null then
    begin
      execute 'select jsonb_build_object(''status'', r.status_code, ''timed_out'', r.timed_out, ''error'', left(r.error_msg, 300),
                 ''body'', left(r.content, 400), ''at'', r.created)
               from net._http_response r where r.id = $1' into v_res using a.last_kick;
    exception when others then
      v_res := jsonb_build_object('status', null, 'error', 'réponse illisible : ' || left(sqlerrm, 200));
    end;
  end if;
  if p_day is not null then select * into s from public.cash_sync where day = p_day; end if;
  return jsonb_build_object(
    'net', v_net,
    'function_url', a.function_url,
    'kicked_at', a.last_kick_at,
    'response', v_res,
    'sync', case when s.day is null then null else jsonb_build_object(
      'status', s.status, 'tries', s.tries, 'requested_at', s.requested_at, 'started_at', s.started_at, 'error', s.error) end);
end $$;

revoke all on function public._cash_kick(), public.cash_auto_check(date) from public, anon, authenticated;
grant execute on function public.cash_auto_check(date) to authenticated;

commit;
