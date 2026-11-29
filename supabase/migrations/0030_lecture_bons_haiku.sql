-- =====================================================================
-- Nuba Gestion · migration 0030 · lecture des bons de livraison par le modèle le moins cher
--
-- À exécuter une seule fois dans Supabase, après la 0029 :
--   SQL Editor > New query > coller tout ce fichier > Run.
-- Supabase doit répondre « Success. No rows returned ».
--
-- La lecture des bons passe de Claude Opus 5.5 à Claude Haiku 5.5, environ 40 fois moins cher
-- (moins d'un centime par bon). Il lit les photos et rend le même format imposé ; on lui laisse plus de
-- réflexion (effort « high ») pour les chiffres écrits à la main, ce qui coûte quelques millièmes de centime.
-- Haiku n'a pas de modèle de relais : un document refusé se saisit à la main, comme avant.
-- Rien d'autre ne change : même consigne, même liste de produits, même plafond de 40 lectures par jour.
-- =====================================================================
begin;

do $$ begin
  if to_regprocedure('public.delivery_scan(uuid)') is null or to_regprocedure('public._delivery_schema()') is null then
    raise exception 'Il manque la mise à jour 0029. Exécute-la d''abord, puis relance celle-ci (0030).';
  end if;
end $$;

-- Lancer la lecture : la demande part vers Claude par pg_net ; la réponse arrive en quelques secondes.
create or replace function public.delivery_scan(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries := public._delivery_draft(p_id);
  v_key  text;
  v_req  bigint;
  v_cont jsonb;
begin
  if not exists (select 1 from public.delivery_photos where delivery_id = p_id) then
    raise exception 'Prends d''abord le bon en photo.' using errcode = 'P0001';
  end if;
  if to_regprocedure('net.http_post(text, jsonb, jsonb, jsonb, integer)') is null or to_regclass('vault.decrypted_secrets') is null then
    return jsonb_build_object('status', 'unavailable', 'message', 'La lecture automatique n''est pas disponible (pg_net ou Vault manquant).');
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v_key using 'anthropic_api_key';
  if coalesce(btrim(v_key), '') = '' then
    return jsonb_build_object('status', 'unavailable', 'message', 'La lecture automatique n''est pas activée : le gérant doit ranger la clé d''Anthropic dans le coffre de Supabase (anthropic_api_key).');
  end if;
  -- Garde-fou sur la dépense : 40 lectures par jour au plus.
  if (select count(*) from public.deliveries where scan_at > now() - interval '24 hours') >= 40 then
    return jsonb_build_object('status', 'unavailable', 'message', 'Plafond de 40 lectures par jour atteint : saisis les lignes à la main.');
  end if;

  select jsonb_agg(jsonb_build_object('type', 'image', 'source', jsonb_build_object('type', 'base64', 'media_type', mime, 'data', data)) order by page)
    into v_cont from public.delivery_photos where delivery_id = p_id;
  v_cont := v_cont || jsonb_build_array(jsonb_build_object('type', 'text', 'text', public._delivery_prompt(d.supplier_name)));

  -- Claude Haiku 5.5 : pas de paramètre de relais (« fallbacks ») pour ce modèle, il serait refusé.
  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 180000)' into v_req
    using 'https://api.anthropic.com/v1/messages',
          jsonb_build_object(
            'model', 'claude-haiku-5-5',
            'max_tokens', 16000,
            'output_config', jsonb_build_object('effort', 'high', 'format', jsonb_build_object('type', 'json_schema', 'schema', public._delivery_schema())),
            'messages', jsonb_build_array(jsonb_build_object('role', 'user', 'content', v_cont))),
          jsonb_build_object('x-api-key', btrim(v_key), 'anthropic-version', '2026-10-21', 'content-type', 'application/json');
  update public.deliveries set scan_status = 'pending', scan_request = v_req, scan_at = now(), scan_error = '' where id = p_id;
  return jsonb_build_object('status', 'pending');
exception when others then
  if sqlstate in ('P0001', '42501') then raise; end if;
  update public.deliveries set scan_status = 'error', scan_error = left('Lecture impossible : ' || sqlerrm, 300) where id = p_id;
  return jsonb_build_object('status', 'error', 'message', left(sqlerrm, 300));
end $$;

commit;
