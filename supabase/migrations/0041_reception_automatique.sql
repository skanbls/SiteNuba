-- Nuba Gestion · 0041 : réception automatique des livraisons, d'après la photo du bon.
-- À exécuter après la 0040. Se relance sans risque.
--
-- Demande du gérant : « de notre côté, on doit juste prendre la photo ».
-- - La photo part à la lecture comme avant (0029, 0030) : fournisseur, numéro, date, total, chaque ligne avec
--   sa quantité, son prix, son lot et sa date limite, reliée aux produits de la mercuriale Nuba.
-- - La lecture est relevée par la base toutes les minutes (pg_cron « nuba-livraisons ») : l'appli peut être fermée.
-- - Deux minutes après la lecture (le temps d'ajouter une page), la réception se valide toute seule :
--   le stock augmente, la commande est close avec ce qui est arrivé, les écarts sont notés et le gérant est
--   prévenu par e-mail s'il y en a. Une ligne qui n'est pas dans la mercuriale n'entre pas en stock et devient
--   un écart (« pas trouvé ») ; une ligne de transport, de consigne ou de remise est simplement laissée de côté.
-- - Nouveaux écarts : « livré sans être commandé », « pas trouvé dans la mercuriale », et la remarque de la
--   lecture quand un chiffre est douteux.
-- - « Je vérifie d'abord » arrête la validation automatique : on vérifie et on valide à la main, comme avant.
-- - Après coup (7 jours), une ligne mal lue se corrige ; le stock et la commande suivent. Pendant 2 jours,
--   on peut noter la température ou signaler un problème.
-- - Une réception qui n'a pas pu se faire toute seule (photo illisible, lecture indisponible, rien de reconnu)
--   est signalée au gérant par e-mail, une fois, au bout d'un quart d'heure.

begin;

do $$
begin
  if to_regclass('public.deliveries') is null or to_regprocedure('public._delivery_apply_scan(uuid, jsonb)') is null
     or to_regprocedure('public._stock_from_merc(text)') is null then
    raise exception 'Il manque la mise à jour 0029 (stocks et livraisons). Exécute-la d''abord, puis relance celle-ci (0041).';
  end if;
  if to_regprocedure('public.stock_consume()') is null then
    raise exception 'Il manque la mise à jour 0040 (sorties de stock). Exécute-la d''abord, puis relance celle-ci (0041).';
  end if;
end $$;

-- ---------- Colonnes ------------------------------------------------------------------------
alter table public.deliveries add column if not exists auto boolean not null default false;          -- validée toute seule
alter table public.deliveries add column if not exists auto_after timestamptz;                       -- validation automatique prévue
alter table public.deliveries add column if not exists auto_off boolean not null default false;      -- quelqu'un vérifie à la main
alter table public.deliveries add column if not exists auto_error text not null default '';          -- pourquoi elle ne s'est pas faite
alter table public.deliveries add column if not exists auto_alert_at timestamptz;                    -- gérant prévenu d'une réception bloquée
alter table public.delivery_lines add column if not exists unmatched boolean not null default false; -- pas trouvée : pas entrée en stock

-- ---------- Lecture finie : la validation automatique est prévue deux minutes plus tard ---------
create or replace function public._delivery_auto_arm() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status = 'draft' and new.scan_status is distinct from old.scan_status then
    if new.scan_status = 'done' and not new.auto_off then
      new.auto_after := now() + interval '2 minutes';
      new.auto_error := '';
    else
      new.auto_after := null;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists delivery_auto_arm on public.deliveries;
create trigger delivery_auto_arm before update of scan_status on public.deliveries
  for each row execute function public._delivery_auto_arm();

-- Une réception, avec ses lignes, le nombre de pages et les secondes avant la validation automatique.
create or replace function public._delivery_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select to_jsonb(d) - 'scan_request'
    || jsonb_build_object(
      'pages', (select count(*) from public.delivery_photos ph where ph.delivery_id = d.id),
      'received_by_name', (select first_name from public.profiles where id = d.received_by),
      'auto_in', case when d.status = 'draft' and not d.auto_off and d.auto_after is not null
                      then greatest(0, ceil(extract(epoch from d.auto_after - now())))::int end,
      'lines', coalesce((select jsonb_agg(to_jsonb(l) || jsonb_build_object(
          'product_name', p.name, 'product_unit', p.unit, 'merc_name', m.name, 'merc_unit', m.unit)
          order by l.position, l.label)
        from public.delivery_lines l
        left join public.products p on p.id = l.product_id
        left join public.merc_products m on m.key = l.merc_key
        where l.delivery_id = d.id), '[]'::jsonb))
  from public.deliveries d where d.id = p_id
$$;

-- Les lignes qui ne sont pas de la marchandise : transport, frais de port, consigne, remise, taxe.
create or replace function public._delivery_fee(p_label text) returns boolean
language sql immutable set search_path = '' as $$
  select ' ' || public._prod_key(coalesce(p_label, '')) || ' '
    ~ ' (transport|transports|livraison|port|franco|consigne|consignes|deconsigne|remise|remises|ristourne|emballage|emballages|taxe|taxes|participation|frais de gestion|frais de dossier) '
$$;

-- ---------- Relever la lecture (l'appli ou la tâche de chaque minute) ---------------------------
create or replace function public._delivery_scan_poll(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  v_code int;
  v_body text;
  v_out  boolean;
  v_err  text;
  r      jsonb;
  v_txt  text;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.scan_status <> 'pending' or d.scan_request is null then return public._delivery_json(p_id); end if;
  if to_regclass('net._http_response') is not null then
    execute 'select status_code, content, timed_out, error_msg from net._http_response where id = $1' into v_code, v_body, v_out, v_err using d.scan_request;
  end if;
  if v_code is null and coalesce(v_out, false) is false and coalesce(v_err, '') = '' then
    if d.scan_at < now() - interval '4 minutes' then
      update public.deliveries set scan_status = 'error', scan_error = 'Pas de réponse de la lecture : réessaie, ou saisis les lignes à la main.' where id = p_id;
    end if;
    return public._delivery_json(p_id);
  end if;
  begin
    if coalesce(v_out, false) or coalesce(v_err, '') <> '' then
      raise exception 'Pas de réponse de la lecture (%).', coalesce(nullif(v_err, ''), 'délai dépassé');
    end if;
    r := v_body::jsonb;
    if v_code = 401 then raise exception 'La clé d''Anthropic est refusée : le gérant doit la vérifier dans le coffre de Supabase.'; end if;
    if v_code in (429, 500, 529) then raise exception 'Le service de lecture est occupé : réessaie dans une minute.'; end if;
    if v_code <> 200 then raise exception 'Lecture refusée (%) : %', v_code, left(coalesce(r #>> '{error,message}', v_body), 200); end if;
    if r ->> 'stop_reason' = 'refusal' then raise exception 'La lecture a été refusée pour ce document.'; end if;
    if r ->> 'stop_reason' = 'max_tokens' then raise exception 'Bon trop long pour une seule lecture : saisis les dernières lignes à la main.'; end if;
    select string_agg(b ->> 'text', '') into v_txt from jsonb_array_elements(r -> 'content') b where b ->> 'type' = 'text';
    if coalesce(btrim(v_txt), '') = '' then raise exception 'La lecture n''a rien renvoyé : réessaie, ou saisis les lignes à la main.'; end if;
    perform public._delivery_apply_scan(p_id, v_txt::jsonb);
  exception when others then
    update public.deliveries set scan_status = 'error', scan_error = left(sqlerrm, 300) where id = p_id;
  end;
  return public._delivery_json(p_id);
end $$;

create or replace function public.delivery_scan_poll(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public._member();
  return public._delivery_scan_poll(p_id);
end $$;

-- ---------- Les écarts, d'après les lignes telles qu'elles sont ------------------------------------
-- p_day : le jour de service de la réception (pour les dates limites courtes) ; p_reading : ajouter la
-- remarque de la lecture (réception automatique : personne n'a relu le bon).
create or replace function public._delivery_issues(p_id uuid, p_day date, p_reading boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d     public.deliveries;
  l     record;
  v_ref numeric;
  v_sum numeric := 0;
  v_out jsonb := '[]';
begin
  select * into d from public.deliveries where id = p_id;
  for l in
    select x.*, coalesce(p.name, m.name, nullif(btrim(x.label), ''), 'Produit') as pname,
           coalesce(nullif(p.unit, ''), nullif(m.unit, ''), x.unit, '') as punit, p.merc_key as pmerc, p.unit_price as pprice
    from public.delivery_lines x
    left join public.products p on p.id = x.product_id
    left join public.merc_products m on m.key = x.merc_key
    where x.delivery_id = p_id order by x.position, x.label
  loop
    v_sum := v_sum + coalesce(l.quantity, 0) * coalesce(l.unit_price, 0);
    if l.skip then
      if l.unmatched then
        v_out := v_out || jsonb_build_object('kind', 'unmatched', 'product', l.pname,
          'text', 'Pas trouvé dans la mercuriale : pas entré en stock (' || trim_scale(coalesce(l.quantity, 0)) || case when l.unit <> '' then ' ' || l.unit else '' end || ')');
      end if;
      continue;
    end if;
    -- Écarts avec la commande.
    if l.ordered is not null and coalesce(l.quantity, 0) = 0 then
      v_out := v_out || jsonb_build_object('kind', 'missing', 'product', l.pname, 'text', 'Commandé ' || trim_scale(l.ordered) || ' ' || l.punit || ', pas livré');
    elsif l.ordered is not null and abs(l.quantity - l.ordered) > greatest(0.01, l.ordered * 0.02) then
      v_out := v_out || jsonb_build_object('kind', 'quantity', 'product', l.pname,
        'text', 'Commandé ' || trim_scale(l.ordered) || ', livré ' || trim_scale(l.quantity) || ' ' || l.punit);
    elsif d.order_id is not null and l.ordered is null and l.source <> 'order' and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'extra', 'product', l.pname,
        'text', 'Livré sans être commandé (' || trim_scale(l.quantity) || case when l.punit <> '' then ' ' || l.punit else '' end || ')');
    end if;
    -- Prix du bon et prix de référence (mercuriale, sinon le prix du produit).
    if l.product_id is not null and l.unit_price is not null and coalesce(l.quantity, 0) > 0 then
      v_ref := coalesce((select price_ht from public.merc_product_prices where key = l.pmerc), nullif(l.pprice, 0));
      if v_ref is not null and v_ref > 0 and abs(l.unit_price - v_ref) / v_ref > 0.05 then
        v_out := v_out || jsonb_build_object('kind', 'price', 'product', l.pname,
          'text', case when l.unit_price > v_ref then 'Prix en hausse de ' else 'Prix en baisse de ' end
                  || round(abs(l.unit_price - v_ref) / v_ref * 100) || ' % par rapport à la mercuriale');
      end if;
    end if;
    if l.use_by is not null and l.use_by < p_day + 2 and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'use_by', 'product', l.pname, 'text', 'Date limite courte : ' || to_char(l.use_by, 'DD/MM/YYYY'));
    end if;
  end loop;
  if d.bl_total_ht is not null and v_sum > 0 and abs(d.bl_total_ht - v_sum) > 1 then
    v_out := v_out || jsonb_build_object('kind', 'total', 'product', '',
      'text', 'Total du bon ' || public._eur(d.bl_total_ht) || ', lignes ' || public._eur(round(v_sum, 2)));
  end if;
  if p_reading and btrim(d.scan_note) <> '' then
    v_out := v_out || jsonb_build_object('kind', 'reading', 'product', '', 'text', 'Lecture à vérifier : ' || btrim(d.scan_note));
  end if;
  return v_out;
end $$;

-- ---------- Valider une réception (à la main, ou toute seule) --------------------------------------
-- p_by : qui réceptionne (la personne, ou celle qui a pris la photo) ; p_auto : d'après la photo, sans relecture.
-- À la main, chaque ligne livrée doit être reliée ; toute seule, une ligne sans produit est laissée de côté
-- (transport, consigne…) ou notée « pas trouvée ».
create or replace function public._delivery_validate(p_id uuid, p_ok boolean, p_temp numeric, p_note text, p_by uuid, p_auto boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  l      public.delivery_lines;
  p      public.products;
  v_prod uuid;
  v_issues jsonb;
  m      public.email_settings;
  v_body text := '';
  v_who  text;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status <> 'draft' then raise exception 'Cette livraison est déjà réceptionnée.' using errcode = 'P0001'; end if;
  if p_ok is not true and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'Décris le problème constaté à la réception.' using errcode = 'P0001';
  end if;
  if p_auto then
    update public.delivery_lines set skip = true, unmatched = not public._delivery_fee(label)
      where delivery_id = p_id and not skip and product_id is null and merc_key is null and coalesce(quantity, 0) > 0;
    if not exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0) then
      raise exception 'Aucun produit de la mercuriale reconnu sur le bon : vérifie les lignes, puis valide.' using errcode = 'P0001';
    end if;
  else
    if exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and product_id is null and merc_key is null and coalesce(quantity, 0) > 0) then
      raise exception 'Chaque ligne livrée doit être reliée à un produit de la mercuriale (ou marquée « pas en stock »).' using errcode = 'P0001';
    end if;
    if not exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0) and p_ok is true then
      raise exception 'Aucune quantité livrée : indique ce qui est arrivé.' using errcode = 'P0001';
    end if;
  end if;

  -- Le stock : chaque ligne livrée et reliée ; un produit de la mercuriale devient suivi en stock.
  for l in select * from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0 order by position loop
    v_prod := l.product_id;
    if v_prod is null and l.merc_key is not null then
      v_prod := public._stock_from_merc(l.merc_key);
      update public.delivery_lines set product_id = v_prod where id = l.id;
    end if;
    continue when v_prod is null;
    select * into p from public.products where id = v_prod;
    perform public._move_stock(v_prod, p.quantity + l.quantity, 'reception',
      'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end, p_by);
  end loop;
  v_issues := public._delivery_issues(p_id, public.service_day(), p_auto);

  -- La commande reliée est close, avec ce qui est arrivé.
  if d.order_id is not null then
    update public.order_lines ol set received_quantity = coalesce((select sum(x.quantity) from public.delivery_lines x
        where x.delivery_id = p_id and x.product_id = ol.product_id and not x.skip), 0)
      where ol.order_id = d.order_id;
    update public.orders set status = 'received', received_by = p_by, received_at = now(),
        reception_ok = coalesce(p_ok, false), reception_temp = p_temp, reception_note = left(coalesce(btrim(p_note), ''), 200)
      where id = d.order_id and status = 'sent';
  end if;

  update public.deliveries set status = 'done', ok = coalesce(p_ok, false), temp = p_temp, note = left(coalesce(btrim(p_note), ''), 500),
      issues = v_issues, received_by = p_by, received_at = now(), auto = p_auto, auto_after = null, auto_error = ''
    where id = p_id;

  -- Le gérant est prévenu d'un problème ou d'un écart.
  select * into m from public.email_settings;
  if (p_ok is not true or jsonb_array_length(v_issues) > 0) and m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
    v_who := coalesce((select first_name from public.profiles where id = p_by), 'l''équipe');
    select string_agg('- ' || case when i ->> 'product' <> '' then (i ->> 'product') || ' : ' else '' end || (i ->> 'text'), E'\n') into v_body
      from jsonb_array_elements(v_issues) i;
    perform public._email_queue('livraison', m.notify_email,
      'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'reçue') || case when p_ok is not true then ' : problème signalé' else ' : ' || jsonb_array_length(v_issues) || ' écart(s)' end,
      case when p_auto then 'Réception automatique, d''après la photo du bon prise par ' || v_who else 'Réception par ' || v_who end
      || case when d.bl_number <> '' then ', bon n° ' || d.bl_number else '' end || E'.\n\n'
      || case when p_ok is not true then 'Problème signalé : ' || coalesce(btrim(p_note), '') || E'\n\n' else '' end
      || coalesce(v_body, '') || E'\n\n[[Voir la livraison|' || m.app_url || '#/livraisons?l=' || p_id || ']]');
  end if;
  return public._delivery_json(p_id);
end $$;

-- Valider à la main, après vérification (même forme qu'avant).
create or replace function public.delivery_validate(p_id uuid, p_ok boolean, p_temp numeric, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public._member();
begin
  perform public._delivery_draft(p_id);
  return public._delivery_validate(p_id, p_ok, p_temp, p_note, me, false);
end $$;

-- Les lignes telles que la personne les a vérifiées : la validation automatique s'arrête (on vérifie à la main).
create or replace function public.delivery_save(p_id uuid, p_lines jsonb, p_meta jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  l jsonb;
  n int := 0;
begin
  perform public._delivery_draft(p_id);
  if coalesce(jsonb_typeof(p_lines), '') <> 'array' or jsonb_array_length(p_lines) > 300 then
    raise exception 'Contenu illisible.' using errcode = 'P0001';
  end if;
  update public.deliveries set
      bl_number = public._mtext(coalesce(p_meta -> 'bl_number', to_jsonb(bl_number)), 60),
      bl_date = coalesce(public._mdate(p_meta -> 'bl_date'), case when p_meta ? 'bl_date' then null else bl_date end),
      bl_total_ht = case when p_meta ? 'bl_total_ht' then round(public._mnum(p_meta -> 'bl_total_ht'), 2) else bl_total_ht end,
      auto_off = true, auto_after = null
    where id = p_id;
  delete from public.delivery_lines where delivery_id = p_id;
  for l in select value from jsonb_array_elements(p_lines) loop
    n := n + 1;
    insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, lot, use_by, ordered, skip, source)
      values (p_id, n, public._mtext(l -> 'label', 160),
              (select id from public.products where id = case when (l ->> 'product_id') ~ '^[0-9a-f-]{36}$' then (l ->> 'product_id')::uuid end),
              (select key from public.merc_products where key = l ->> 'merc_key'),
              round(public._mnum(l -> 'quantity'), 3), public._mtext(l -> 'unit', 20), round(public._mnum(l -> 'unit_price'), 4),
              public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), round(public._mnum(l -> 'ordered'), 2),
              coalesce((l ->> 'skip')::boolean, false),
              case when l ->> 'source' in ('scan', 'order', 'manual') then l ->> 'source' else 'manual' end);
  end loop;
  return public._delivery_json(p_id);
end $$;

-- ---------- Ce que l'appli demande pendant la réception automatique --------------------------------
-- Valider tout de suite (« Valider maintenant », p_force) ou quand l'heure est venue (le compte à rebours de l'écran).
-- Ce qui empêche la validation est gardé dans auto_error, que l'écran affiche.
create or replace function public.delivery_finish(p_id uuid, p_force boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := public._member();
  d  public.deliveries;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status = 'done' or d.scan_status = 'pending' then return public._delivery_json(p_id); end if;
  if not coalesce(p_force, false) and (d.auto_off or d.auto_after is null or d.auto_after > now()) then return public._delivery_json(p_id); end if;
  if d.scan_status <> 'done' then
    raise exception 'Le bon n''a pas été lu : vérifie les lignes, puis touche « Valider la réception ».' using errcode = 'P0001';
  end if;
  begin
    return public._delivery_validate(p_id, true, null, '', me, true);
  exception when sqlstate 'P0001' then
    update public.deliveries set auto_after = null, auto_error = left(sqlerrm, 300) where id = p_id;
    return public._delivery_json(p_id);
  end;
end $$;

-- « Je vérifie d'abord » : plus de validation automatique pour cette réception.
create or replace function public.delivery_hold(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public._delivery_draft(p_id);
  update public.deliveries set auto_off = true, auto_after = null where id = p_id;
  return public._delivery_json(p_id);
end $$;

-- Une page de plus va être photographiée : la validation automatique attend (5 minutes au plus).
create or replace function public.delivery_wait(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public._delivery_draft(p_id);
  update public.deliveries set auto_after = greatest(auto_after, now() + interval '5 minutes')
    where id = p_id and auto_after is not null and not auto_off;
  return public._delivery_json(p_id);
end $$;

-- ---------- Après la réception -----------------------------------------------------------------
-- Corriger une ligne mal lue (7 jours) : quantité, produit, ou « pas suivi en stock ». Le stock et la commande suivent.
create or replace function public.delivery_fix_line(p_line uuid, p_quantity numeric, p_product uuid, p_merc_key text, p_skip boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := public._member();
  l      public.delivery_lines;
  d      public.deliveries;
  v_qty  numeric;
  v_new  uuid;
  v_skip boolean := coalesce(p_skip, false);
  v_note text;
  q      numeric;
begin
  select * into l from public.delivery_lines where id = p_line;
  if not found then raise exception 'Ligne introuvable.' using errcode = 'P0001'; end if;
  select * into d from public.deliveries where id = l.delivery_id for update;
  select * into l from public.delivery_lines where id = p_line for update;
  if d.status <> 'done' then raise exception 'Cette livraison n''est pas encore réceptionnée : corrige la ligne dans la liste.' using errcode = 'P0001'; end if;
  if d.received_at < now() - interval '7 days' then
    raise exception 'Cette livraison date de plus de 7 jours : corrige le stock dans Stocks.' using errcode = 'P0001';
  end if;
  if p_quantity is not null and (p_quantity < 0 or p_quantity > 100000) then raise exception 'Vérifie la quantité.' using errcode = 'P0001'; end if;
  v_qty := round(coalesce(p_quantity, l.quantity, 0), 3);
  v_new := l.product_id;
  if p_product is not null then
    select id into v_new from public.products where id = p_product;
    if not found then raise exception 'Produit introuvable.' using errcode = 'P0001'; end if;
  elsif coalesce(p_merc_key, '') <> '' then
    if not exists (select 1 from public.merc_products where key = p_merc_key) then raise exception 'Produit introuvable.' using errcode = 'P0001'; end if;
    v_new := public._stock_from_merc(p_merc_key);
  end if;
  if not v_skip and v_new is null and v_qty > 0 then
    raise exception 'Choisis le produit de la mercuriale, ou marque la ligne « pas suivie en stock ».' using errcode = 'P0001';
  end if;

  v_note := 'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end || ' (correction)';
  -- Ce que la ligne avait fait entrer, puis ce qu'elle fait entrer maintenant.
  if not l.skip and l.product_id is not null and coalesce(l.quantity, 0) > 0
     and (v_skip or v_new is distinct from l.product_id or v_qty <> l.quantity) then
    select quantity into q from public.products where id = l.product_id;
    if v_skip or v_new is distinct from l.product_id then
      perform public._move_stock(l.product_id, q - l.quantity, 'reception', v_note, me);
    else
      perform public._move_stock(l.product_id, q + v_qty - l.quantity, 'reception', v_note, me);
    end if;
  end if;
  if not v_skip and v_new is not null and v_qty > 0
     and (l.skip or l.product_id is null or v_new is distinct from l.product_id or coalesce(l.quantity, 0) = 0) then
    select quantity into q from public.products where id = v_new;
    perform public._move_stock(v_new, q + v_qty, 'reception', v_note, me);
  end if;

  update public.delivery_lines set quantity = v_qty, product_id = v_new, merc_key = case when v_new is null then merc_key end,
      skip = v_skip, unmatched = false
    where id = p_line;
  if d.order_id is not null then
    update public.order_lines ol set received_quantity = coalesce((select sum(x.quantity) from public.delivery_lines x
        where x.delivery_id = d.id and x.product_id = ol.product_id and not x.skip), 0)
      where ol.order_id = d.order_id;
  end if;
  update public.deliveries set issues = public._delivery_issues(d.id, ((d.received_at at time zone 'Europe/Paris') - interval '5 hours')::date, d.auto)
    where id = d.id;
  return public._delivery_json(d.id);
end $$;

-- Le contrôle après coup (2 jours) : température, marchandise conforme ou non. Un problème prévient le gérant.
create or replace function public.delivery_report(p_id uuid, p_ok boolean, p_temp numeric, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := public._member();
  d  public.deliveries;
  m  public.email_settings;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status <> 'done' then raise exception 'Cette livraison n''est pas encore réceptionnée.' using errcode = 'P0001'; end if;
  if d.received_at < now() - interval '2 days' then raise exception 'Le contrôle se note dans les deux jours qui suivent la livraison.' using errcode = 'P0001'; end if;
  if p_ok is not true and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'Décris le problème constaté à la réception.' using errcode = 'P0001';
  end if;
  if p_temp is not null and (p_temp < -40 or p_temp > 60) then raise exception 'Vérifie la température.' using errcode = 'P0001'; end if;
  update public.deliveries set ok = coalesce(p_ok, false), temp = p_temp, note = left(coalesce(btrim(p_note), ''), 500) where id = p_id;
  if d.order_id is not null then
    update public.orders set reception_ok = coalesce(p_ok, false), reception_temp = p_temp, reception_note = left(coalesce(btrim(p_note), ''), 200)
      where id = d.order_id and status = 'received';
  end if;
  select * into m from public.email_settings;
  if p_ok is not true and d.ok is distinct from false and m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
    perform public._email_queue('livraison', m.notify_email,
      'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'reçue') || ' : problème signalé',
      'Signalé par ' || coalesce((select first_name from public.profiles where id = me), 'l''équipe') || ' après la réception'
      || case when d.bl_number <> '' then ', bon n° ' || d.bl_number else '' end || E'.\n\n'
      || 'Problème signalé : ' || btrim(p_note)
      || case when p_temp is not null then E'\nTempérature : ' || trim_scale(p_temp) || ' °C' else '' end
      || E'\n\n[[Voir la livraison|' || m.app_url || '#/livraisons?l=' || p_id || ']]');
  end if;
  return public._delivery_json(p_id);
end $$;

-- ---------- Chaque minute (pg_cron « nuba-livraisons ») ---------------------------------------
-- Relève les lectures en cours, valide les réceptions dont l'heure est venue, et prévient le gérant
-- d'une réception restée bloquée un quart d'heure. Ne lève jamais d'erreur.
create or replace function public.delivery_auto_run() returns int
language plpgsql security definer set search_path = '' as $$
declare
  r   record;
  n   int := 0;
  m   public.email_settings;
  v_why text;
begin
  for r in select id from public.deliveries where status = 'draft' and scan_status = 'pending' and scan_at > now() - interval '1 day' loop
    begin
      perform public._delivery_scan_poll(r.id);
    exception when others then null;
    end;
  end loop;
  for r in select id, created_by from public.deliveries
           where status = 'draft' and scan_status = 'done' and not auto_off and auto_after <= now() order by auto_after loop
    begin
      perform public._delivery_validate(r.id, true, null, '', r.created_by, true);
      n := n + 1;
    exception when others then
      update public.deliveries set auto_after = null, auto_error = left(sqlerrm, 300) where id = r.id;
    end;
  end loop;

  select * into m from public.email_settings;
  for r in select d.* from public.deliveries d
           where d.status = 'draft' and not d.auto_off and d.auto_alert_at is null
             and d.created_at > now() - interval '1 day' and coalesce(d.scan_at, d.created_at) < now() - interval '15 minutes'
             and (d.scan_status = 'error' or d.auto_error <> ''
                  or (d.scan_status = 'none' and exists (select 1 from public.delivery_photos ph where ph.delivery_id = d.id))) loop
    begin
      update public.deliveries set auto_alert_at = now() where id = r.id;
      if m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
        v_why := coalesce(nullif(r.auto_error, ''), case when r.scan_status = 'error' then nullif(r.scan_error, '') end,
                          'la lecture automatique n''était pas disponible');
        perform public._email_queue('livraison', m.notify_email,
          'Livraison ' || coalesce(nullif(r.supplier_name, ''), 'à finir') || ' : réception à finir dans l''appli',
          'Le bon photographié par ' || coalesce((select first_name from public.profiles where id = r.created_by), 'l''équipe')
          || ' n''a pas pu être réceptionné tout seul : ' || v_why || E'\n\n'
          || 'Le stock n''est pas encore mis à jour. Ouvre la livraison pour vérifier les lignes et valider.'
          || E'\n\n[[Voir la livraison|' || m.app_url || '#/livraisons?l=' || r.id || ']]');
      end if;
    exception when others then null;
    end;
  end loop;
  return n;
exception when others then
  return n;
end $$;

-- ---------- Tâches planifiées : celles d'avant, plus « nuba-livraisons » ----------------------------
create or replace function public._schedule_booking_reminders() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if to_regclass('cron.job') is null then
    begin
      create extension if not exists pg_cron with schema pg_catalog;
    exception when others then
      begin
        create extension if not exists pg_cron;
      exception when others then
        null;
      end;
    end;
  end if;
  if to_regclass('cron.job') is null then return false; end if;
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-rappels-reservations', '5 * * * *', 'select public.send_booking_reminders()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-rappels-taches', '35 * * * *', 'select public.send_task_reminders()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-planning', '*/5 * * * *', 'select public.send_shift_notices()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-caisse', '7 * * * *', 'select public.cash_sync_auto()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-stock', '17 * * * *', 'select public.stock_consume()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-livraisons', '* * * * *', 'select public.delivery_auto_run()';
  return true;
exception when others then
  return false;
end $$;

do $$ begin
  if to_regclass('cron.job') is not null then
    execute 'select cron.schedule($1, $2, $3)' using 'nuba-livraisons', '* * * * *', 'select public.delivery_auto_run()';
  end if;
exception when others then null;
end $$;

-- ---------- Droits ------------------------------------------------------------------------------
revoke all on function
  public._delivery_auto_arm(), public._delivery_json(uuid), public._delivery_fee(text), public._delivery_scan_poll(uuid),
  public.delivery_scan_poll(uuid), public._delivery_issues(uuid, date, boolean),
  public._delivery_validate(uuid, boolean, numeric, text, uuid, boolean), public.delivery_validate(uuid, boolean, numeric, text),
  public.delivery_save(uuid, jsonb, jsonb), public.delivery_finish(uuid, boolean), public.delivery_hold(uuid), public.delivery_wait(uuid),
  public.delivery_fix_line(uuid, numeric, uuid, text, boolean), public.delivery_report(uuid, boolean, numeric, text),
  public.delivery_auto_run()
  from public, anon, authenticated;
revoke all on function public._schedule_booking_reminders() from public, anon, authenticated;
-- L'équipe, avec son compte ou son code PIN.
grant execute on function public.delivery_scan_poll(uuid), public.delivery_validate(uuid, boolean, numeric, text),
  public.delivery_save(uuid, jsonb, jsonb), public.delivery_finish(uuid, boolean), public.delivery_hold(uuid), public.delivery_wait(uuid),
  public.delivery_fix_line(uuid, numeric, uuid, text, boolean), public.delivery_report(uuid, boolean, numeric, text)
  to anon, authenticated;

commit;
