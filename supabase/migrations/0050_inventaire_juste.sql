-- Nuba Gestion · 0050 : l'inventaire et les livraisons s'accordent, sans doublon.
-- À exécuter après la 0046 (la 0047 à la 0049 peuvent passer avant ou après). Se relance sans risque.
--
-- Question du gérant, le jour de l'inventaire complet : « Est-ce que les quantités entre les bons de livraison, les factures
-- et l'inventaire fait sur l'appli s'accordent et se mettent à jour automatiquement pour éviter les doublons ? »
--
-- L'inventaire remplace la quantité de l'appli par ce qui est compté. Ce qui restait à régler :
-- - Un produit compté avec la même quantité que l'appli ne laissait pas de trace : une facture arrivée ensuite pouvait
--   l'ajouter une deuxième fois. Chaque produit compté a maintenant son mouvement « Inventaire » (0 s'il n'y a rien à
--   changer) et son heure de comptage (products.counted_at).
-- - Les comptes sont souvent enregistrés longtemps après avoir été tapés : chaque compte arrive avec son heure
--   (stock_moves.counted_at) ; ce qui a bougé entre le comptage et l'enregistrement (livraison validée, « − » au service)
--   est rajouté, et un compte plus récent du même produit n'est pas écrasé.
-- - Un bon validé après l'inventaire (laissé « Je vérifie d'abord », bloqué) alors que la livraison était arrivée avant :
--   le produit compté depuis l'arrivée (photo du bon) n'est pas ajouté une deuxième fois (delivery_lines.stocked = 0, écart
--   « compté à l'inventaire »). Une correction après coup ne le bouge plus non plus.
-- - Commandes Mijote et prestations, sorties le lendemain : un produit compté depuis le jour de la livraison Mijote (le
--   lendemain d'une prestation) n'est pas sorti une deuxième fois. La sortie reste notée dans stock_out.

begin;

do $$
begin
  if to_regprocedure('public._invoice_restate(uuid, uuid, text)') is null then
    raise exception 'Il manque la mise à jour 0046 (factures d''achat). Exécute-la d''abord, puis relance celle-ci (0050).';
  end if;
end $$;

-- =================================================================================================
-- 1. L'heure du comptage
-- =================================================================================================
alter table public.stock_moves add column if not exists counted_at timestamptz;
alter table public.products add column if not exists counted_at timestamptz;
comment on column public.stock_moves.counted_at is 'Inventaire : heure où le produit a été compté (avant l''enregistrement)';
comment on column public.products.counted_at is 'Dernier inventaire du produit (heure du comptage)';

-- Compté à l'inventaire après cet instant ?
create or replace function public._counted_since(p_product uuid, p_at timestamptz) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.stock_moves m
                 where m.product_id = p_product and m.reason = 'inventaire' and coalesce(m.counted_at, m.done_at) > p_at)
$$;

-- Compté à l'inventaire ce jour de service ou après ?
create or replace function public._counted_from(p_product uuid, p_day date) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.stock_moves m
                 where m.product_id = p_product and m.reason = 'inventaire'
                   and ((coalesce(m.counted_at, m.done_at) at time zone 'Europe/Paris') - interval '5 hours')::date >= p_day)
$$;

-- Un bon : le produit a-t-il été compté depuis l'arrivée de la livraison (la photo du bon, ou l'ouverture de la réception) ?
create or replace function public._bon_counted(d public.deliveries, p_product uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_product is not null and public._counted_since(p_product, d.created_at)
$$;

-- =================================================================================================
-- 2. Enregistrer l'inventaire
-- =================================================================================================
-- p_counts : [{id, quantity, at}] (at : heure où le produit a été compté, sinon maintenant). Chaque produit compté a son
-- mouvement « Inventaire », même sans rien à changer. Ce qui a bougé depuis le comptage (livraison, « − » au service) est
-- rajouté ; un compte plus récent du même produit est gardé. Renvoie le nombre de quantités changées.
create or replace function public.count_stock(p_counts jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare
  me_id   uuid := public._member();
  c       jsonb;
  v_id    uuid;
  p       public.products;
  q       numeric;
  v_at    timestamptz;
  v_since numeric;
  v_new   numeric;
  n       int := 0;
begin
  if jsonb_typeof(coalesce(p_counts, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_counts, '[]'::jsonb)) > 2000 then
    raise exception 'Inventaire illisible.' using errcode = 'P0001';
  end if;
  for c in select * from jsonb_array_elements(coalesce(p_counts, '[]'::jsonb)) loop
    continue when jsonb_typeof(c) <> 'object' or coalesce(c ->> 'id', '') !~ '^[0-9a-fA-F-]{36}$';
    begin
      q := (c ->> 'quantity')::numeric;
    exception when others then
      q := null;
    end;
    continue when q is null or q < 0 or q >= 10000000;
    begin
      v_at := (c ->> 'at')::timestamptz;
    exception when others then
      v_at := null;
    end;
    v_at := least(now(), greatest(coalesce(v_at, now()), now() - interval '3 days'));
    v_id := (c ->> 'id')::uuid;
    select * into p from public.products where id = v_id and active for update;
    continue when not found;
    -- Quelqu'un a compté ce produit plus tard et l'a déjà enregistré : son compte fait foi.
    continue when public._counted_since(v_id, v_at);
    select coalesce(sum(m.delta), 0) into v_since from public.stock_moves m
      where m.product_id = v_id and m.reason <> 'inventaire' and m.done_at > v_at;
    v_new := greatest(0, round(q + v_since, 2));
    insert into public.stock_moves (product_id, delta, quantity_after, reason, note, done_by, counted_at)
      values (v_id, v_new - p.quantity, v_new, 'inventaire',
        case when v_new = p.quantity then 'rien à changer'
             when v_since <> 0 then left('compté ' || trim_scale(round(q, 2)) || ', ' || case when v_since > 0 then '+' else '' end
                                         || trim_scale(round(v_since, 2)) || ' depuis le comptage', 200)
             else '' end,
        me_id, v_at);
    update public.products set quantity = v_new, counted_at = greatest(coalesce(counted_at, v_at), v_at) where id = v_id;
    if v_new <> p.quantity then n := n + 1; end if;
  end loop;
  return n;
end $$;

-- =================================================================================================
-- 3. Une facture : l'heure du comptage plutôt que celle de l'enregistrement
-- =================================================================================================
create or replace function public._invoice_counted(p_invoice uuid, p_product uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.deliveries d, public.stock_moves m
    where d.id = p_invoice and m.product_id = p_product and m.reason = 'inventaire'
      and coalesce(m.counted_at, m.done_at) <= coalesce(d.received_at, now())
      and ((coalesce(m.counted_at, m.done_at) at time zone 'Europe/Paris') - interval '5 hours')::date >
          least(public._doc_day(d), coalesce((select min(public._mdate(r -> 'date')) from jsonb_array_elements(d.refs) r), public._doc_day(d))))
$$;

-- =================================================================================================
-- 4. Les écarts d'une réception (comme en 0046) : « compté à l'inventaire » aussi pour un bon
-- =================================================================================================
create or replace function public._delivery_issues(p_id uuid, p_day date, p_reading boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d     public.deliveries;
  l     record;
  r     record;
  v_sum numeric := 0;
  v_out jsonb := '[]';
  v_counted uuid[] := '{}';
  v_doc text;
begin
  select * into d from public.deliveries where id = p_id;
  v_doc := case when d.doc_kind = 'facture' then 'Facture' else 'Bon de livraison' end;
  for l in
    select x.*, coalesce(p.name, m.name, nullif(btrim(x.new_name), ''), nullif(btrim(x.label), ''), 'Produit') as pname,
           coalesce(nullif(p.unit, ''), nullif(m.unit, ''), x.unit, '') as punit, p.merc_key as pmerc, p.unit as pu,
           coalesce(m.category, '') as mcat
    from public.delivery_lines x
    left join public.products p on p.id = x.product_id
    left join public.merc_products m on m.key = coalesce(x.merc_key, p.merc_key)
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
    if l.new_product and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'new', 'product', l.pname,
        'text', 'Nouveau produit ajouté à la mercuriale (' || coalesce(nullif(l.mcat, ''), nullif(l.new_category, ''), 'catégorie à choisir')
          || case when l.unit_price is not null then ', ' || public._eur(l.unit_price) || ' HT / ' || l.punit else '' end
          || ') : allergènes à compléter');
    end if;
    if l.ordered is not null and coalesce(l.quantity, 0) = 0 then
      v_out := v_out || jsonb_build_object('kind', 'missing', 'product', l.pname, 'text', 'Commandé ' || trim_scale(l.ordered) || ' ' || l.punit || ', pas livré');
    elsif l.ordered is not null and abs(l.quantity - l.ordered) > greatest(0.01, l.ordered * 0.02) then
      v_out := v_out || jsonb_build_object('kind', 'quantity', 'product', l.pname,
        'text', 'Commandé ' || trim_scale(l.ordered) || ', livré ' || trim_scale(l.quantity) || ' ' || l.punit);
    elsif d.order_id is not null and l.ordered is null and l.source <> 'order' and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'extra', 'product', l.pname,
        'text', 'Livré sans être commandé (' || trim_scale(l.quantity) || case when l.punit <> '' then ' ' || l.punit else '' end || ')');
    end if;
    if l.product_id is not null and l.unit_price is not null and coalesce(l.quantity, 0) > 0
       and public._prod_key(coalesce(l.unit, '')) = public._prod_key(coalesce(l.pu, '')) then
      select * into r from public._price_ref(l.product_id, l.pmerc, coalesce(d.received_at, now()), p_id);
      if r.price > 0 and abs(l.unit_price - r.price) / r.price > 0.05 then
        v_out := v_out || jsonb_build_object('kind', 'price', 'product', l.pname,
          'text', case when l.unit_price > r.price then 'Prix en hausse de ' else 'Prix en baisse de ' end
                  || round(abs(l.unit_price - r.price) / r.price * 100) || ' % '
                  || case r.src when 'bon' then 'par rapport au dernier bon' when 'mercuriale' then 'par rapport à la mercuriale' else 'par rapport à la fiche' end
                  || ' (' || public._eur(r.price) || ' → ' || public._eur(l.unit_price) || ' / ' || l.punit || ')');
      end if;
    end if;
    if l.use_by is not null and l.use_by < p_day + 2 and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'use_by', 'product', l.pname, 'text', 'Date limite courte : ' || to_char(l.use_by, 'DD/MM/YYYY'));
    end if;
    -- Un produit compté à l'inventaire depuis la livraison n'est pas ajouté une deuxième fois : ni par la facture, ni par un
    -- bon validé (ou corrigé) après l'inventaire.
    if d.status = 'done' and l.product_id is not null and coalesce(l.quantity, 0) > 0 and not l.product_id = any (v_counted)
       and ((d.doc_kind = 'facture' and public._invoice_counted(p_id, l.product_id)) or (d.doc_kind <> 'facture' and l.stocked = 0)) then
      v_counted := v_counted || l.product_id;
      v_out := v_out || jsonb_build_object('kind', 'counted', 'product', l.pname,
        'text', 'Compté à l''inventaire depuis la livraison : ' || case when d.doc_kind = 'facture' then 'la facture ne l''ajoute pas au stock'
                else 'le bon ne l''ajoute pas une deuxième fois' end);
    end if;
  end loop;
  if d.bl_total_ht is not null and v_sum > 0 and abs(d.bl_total_ht - v_sum) > 1 then
    v_out := v_out || jsonb_build_object('kind', 'total', 'product', '',
      'text', 'Total ' || case when d.doc_kind = 'facture' then 'de la facture ' else 'du bon ' end || public._eur(d.bl_total_ht) || ', lignes ' || public._eur(round(v_sum, 2)));
  end if;
  if p_reading and btrim(d.scan_note) <> '' then
    v_out := v_out || jsonb_build_object('kind', 'reading', 'product', '', 'text', 'Lecture à vérifier : ' || btrim(d.scan_note));
  end if;
  return v_out;
end $$;

-- =================================================================================================
-- 5. Valider (comme en 0046) : un bon validé après l'inventaire n'ajoute pas ce qui a déjà été compté
-- =================================================================================================
create or replace function public._delivery_validate(p_id uuid, p_ok boolean, p_temp numeric, p_note text, p_by uuid, p_auto boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  l      public.delivery_lines;
  p      public.products;
  v_issues jsonb;
  m      public.email_settings;
  v_body text := '';
  v_who  text;
  v_check text;
  v_bill boolean;
  v_bons text;
  n_gap  int;
  n_new  int;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status <> 'draft' then raise exception 'Cette livraison est déjà réceptionnée.' using errcode = 'P0001'; end if;
  v_bill := d.doc_kind = 'facture';
  if p_ok is not true and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'Décris le problème constaté à la réception.' using errcode = 'P0001';
  end if;
  v_check := public._delivery_units_check(p_id);
  if v_check <> '' then
    raise exception '%', v_check || case when p_auto then '' else ' Touche « Vérifier » sur la ligne pour indiquer la quantité reçue.' end
      using errcode = 'P0001';
  end if;
  perform public._delivery_new_products(p_id, p_by);
  if p_auto then
    update public.delivery_lines set skip = true, unmatched = not public._delivery_fee(label)
      where delivery_id = p_id and not skip and product_id is null and merc_key is null and coalesce(quantity, 0) > 0;
    if not exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0) then
      raise exception 'Aucun produit de la mercuriale reconnu sur %: vérifie les lignes, puis valide.',
        case when v_bill then 'la facture ' else 'le bon ' end using errcode = 'P0001';
    end if;
  else
    if exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and product_id is null and merc_key is null and coalesce(quantity, 0) > 0) then
      raise exception 'Chaque ligne livrée doit être reliée à un produit de la mercuriale (ou marquée « pas en stock »).' using errcode = 'P0001';
    end if;
    if not exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0) and p_ok is true then
      raise exception 'Aucune quantité livrée : indique ce qui est arrivé.' using errcode = 'P0001';
    end if;
  end if;

  -- Chaque produit de la mercuriale livré devient suivi en stock.
  for l in select * from public.delivery_lines
           where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0 and product_id is null and merc_key is not null loop
    update public.delivery_lines set product_id = public._stock_from_merc(l.merc_key) where id = l.id;
  end loop;
  -- La facture et ses bons, reliés avant de compter.
  perform public._doc_link(p_id);
  select * into d from public.deliveries where id = p_id;

  for l in select * from public.delivery_lines
           where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0 and product_id is not null order by position loop
    select * into p from public.products where id = l.product_id;
    -- Un bon fait entrer ce qu'il apporte ; une facture, plus bas, ce que ses bons n'ont pas apporté.
    -- Un bon validé après un inventaire qui a compté le produit depuis l'arrivée de la livraison : déjà dans le compte.
    if not v_bill then
      if public._bon_counted(d, l.product_id) then
        update public.delivery_lines set stocked = 0 where id = l.id;
      else
        update public.delivery_lines set stocked = null where id = l.id and stocked is not null;
        perform public._move_stock(l.product_id, p.quantity + l.quantity, 'reception',
          'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end, p_by);
      end if;
    end if;
    if l.pack_size > 0 and l.packs > 0 and abs(l.packs * l.pack_size - l.quantity) <= greatest(0.001, l.quantity * 0.01)
       and (select c.cls from public._unit_class(p.unit) c) <> 'colis'
       and (p.pack_size is null or (l.unit_ok and p.pack_size <> l.pack_size)) then
      update public.products set pack_size = l.pack_size, pack_name = left(coalesce(nullif(lower(btrim(l.pack_name)), ''), 'colis'), 30)
        where id = l.product_id;
    end if;
    perform public._delivery_alias_learn(p_id, l.label, l.product_id);
  end loop;

  -- Le dernier prix payé (dans l'unité du stock), sauf s'il en existe un plus récent.
  update public.products pr set last_price = x.unit_price, last_price_at = coalesce(d.bl_date, public.service_day())
    from (select distinct on (l2.product_id) l2.product_id, l2.unit_price
          from public.delivery_lines l2 join public.products q on q.id = l2.product_id
          where l2.delivery_id = p_id and not l2.skip and coalesce(l2.quantity, 0) > 0 and l2.unit_price > 0
            and public._prod_key(coalesce(l2.unit, '')) = public._prod_key(coalesce(q.unit, ''))
          order by l2.product_id, l2.position desc) x
    where pr.id = x.product_id and (pr.last_price_at is null or pr.last_price_at <= coalesce(d.bl_date, public.service_day()));

  if d.order_id is not null then
    update public.order_lines ol set received_quantity = coalesce((select sum(x.quantity) from public.delivery_lines x
        where x.delivery_id = p_id and x.product_id = ol.product_id and not x.skip), 0)
      where ol.order_id = d.order_id;
    update public.orders set status = 'received', received_by = p_by, received_at = now(),
        reception_ok = coalesce(p_ok, false), reception_temp = p_temp, reception_note = left(coalesce(btrim(p_note), ''), 200)
      where id = d.order_id and status = 'sent';
  end if;

  update public.deliveries set status = 'done', ok = coalesce(p_ok, false), temp = p_temp, note = left(coalesce(btrim(p_note), ''), 500),
      received_by = p_by, received_at = now(), auto = p_auto, auto_after = null, auto_error = ''
    where id = p_id;
  -- Ce que la facture ajoute ; ou ce qu'un bon arrivé après sa facture lui retire.
  if v_bill then
    perform public._invoice_restate(p_id, p_by, '');
  elsif d.invoice_id is not null then
    perform public._invoice_restate(d.invoice_id, p_by, ' (déjà reçu avec le bon' || case when d.bl_number <> '' then ' n° ' || d.bl_number else '' end || ')');
  end if;
  v_issues := public._delivery_issues(p_id, public.service_day(), p_auto);
  update public.deliveries set issues = v_issues where id = p_id;

  -- Le gérant est prévenu d'un problème, d'un écart ou d'un nouveau produit.
  select count(*) filter (where i ->> 'kind' <> 'new'), count(*) filter (where i ->> 'kind' = 'new') into n_gap, n_new
    from jsonb_array_elements(v_issues) i;
  select * into m from public.email_settings;
  if (p_ok is not true or jsonb_array_length(v_issues) > 0) and m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
    v_who := coalesce((select first_name from public.profiles where id = p_by), 'l''équipe');
    select string_agg('- ' || case when i ->> 'product' <> '' then (i ->> 'product') || ' : ' else '' end || (i ->> 'text'), E'\n') into v_body
      from jsonb_array_elements(v_issues) i;
    select string_agg(case when b.bl_number <> '' then 'n° ' || b.bl_number else 'du ' || to_char(public._doc_day(b), 'DD/MM') end, ', ' order by b.received_at)
      into v_bons from public.deliveries b where b.invoice_id = p_id;
    perform public._email_queue('livraison', m.notify_email,
      case when v_bill then 'Facture ' || coalesce(nullif(d.supplier_name, ''), 'reçue') else 'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'reçue') end || ' : '
      || case when p_ok is not true then 'problème signalé'
              else concat_ws(', ', case when n_gap > 0 or n_new = 0 then n_gap || ' écart(s)' end,
                             case when n_new > 0 then n_new || case when n_new > 1 then ' nouveaux produits' else ' nouveau produit' end end) end,
      case when v_bill and p_auto then 'Facture entrée en stock toute seule, d''après '
             || case when exists (select 1 from public.invoice_files f where f.delivery_id = d.id and f.source = 'app')
                     then 'la facture ajoutée dans Livraisons' else 'le dossier des factures d''achat' end
           when v_bill then 'Facture entrée en stock par ' || v_who
           when p_auto then 'Réception automatique, d''après la photo du bon prise par ' || v_who
           else 'Réception par ' || v_who end
      || case when d.bl_number <> '' then case when v_bill then ', facture n° ' else ', bon n° ' end || d.bl_number else '' end || E'.\n'
      || case when v_bill and v_bons is not null then 'Déjà reçue en partie avec le bon de livraison ' || v_bons || E' : seul ce qui manquait est entré en stock.\n' else '' end
      || E'\n'
      || case when p_ok is not true then 'Problème signalé : ' || coalesce(btrim(p_note), '') || E'\n\n' else '' end
      || coalesce(v_body, '')
      || case when n_new > 0 then E'\n\nLes nouveaux produits partent en bas de PRIX INGREDIENTS (mercuriale Saveurs Nomades) au prochain passage '
           || 'du script Google, avec leur prix dans HISTORIQUE PRIX. Il te reste leurs allergènes à remplir.' else '' end
      || E'\n\n[[Voir ' || case when v_bill then 'la facture' else 'la livraison' end || '|' || m.app_url || '#/livraisons?l=' || p_id || ']]');
  end if;
  return public._delivery_json(p_id);
end $$;

-- =================================================================================================
-- 6. Corriger après coup (comme en 0046) : un produit compté depuis l'arrivée de la livraison ne bouge plus
-- =================================================================================================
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
  v_cancel boolean;
  v_key  text;
  v_old  numeric;
  v_in   numeric;
  v_cnt  boolean;
  v_stocked numeric;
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
  v_cancel := l.new_product and (v_skip or v_new is distinct from l.product_id);

  if d.doc_kind = 'facture' then
    -- Ce que la ligne avait fait entrer sort de son ancien produit ; la facture refait son compte plus bas.
    if coalesce(l.stocked, 0) > 0 and l.product_id is not null and (v_skip or v_new is distinct from l.product_id) then
      select quantity into q from public.products where id = l.product_id;
      perform public._move_stock(l.product_id, q - l.stocked, 'reception',
        left('Facture ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · n° ' || d.bl_number else '' end || ' (correction)', 200), me);
      update public.delivery_lines set stocked = 0 where id = p_line;
    end if;
  else
    v_note := 'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end || ' (correction)';
    -- Ce que la ligne avait fait entrer (rien si le produit était déjà compté à l'inventaire), et ce qu'elle fait entrer
    -- maintenant. Un produit compté à l'inventaire depuis l'arrivée de la livraison ne bouge plus : le compte fait foi.
    v_old := case when l.skip or l.product_id is null then 0 else coalesce(l.stocked, coalesce(l.quantity, 0)) end;
    v_cnt := v_new is not null and public._bon_counted(d, v_new);
    v_in := case when v_skip or v_new is null or v_cnt then 0 else v_qty end;
    if not l.skip and not v_skip and v_new is not distinct from l.product_id then
      if v_new is not null and not v_cnt and v_in <> v_old then
        select quantity into q from public.products where id = v_new;
        perform public._move_stock(v_new, q + v_in - v_old, 'reception', v_note, me);
      end if;
    else
      if v_old > 0 and not public._bon_counted(d, l.product_id) then
        select quantity into q from public.products where id = l.product_id;
        perform public._move_stock(l.product_id, q - v_old, 'reception', v_note, me);
      end if;
      if v_in > 0 then
        select quantity into q from public.products where id = v_new;
        perform public._move_stock(v_new, q + v_in, 'reception', v_note, me);
      end if;
    end if;
    v_stocked := case when not v_skip and v_new is not null and v_cnt then 0 end;
  end if;

  update public.delivery_lines set quantity = v_qty, product_id = v_new, merc_key = case when v_new is null then merc_key end,
      skip = v_skip, unmatched = false, new_product = new_product and not v_cancel,
      stocked = case when d.doc_kind = 'facture' then stocked else v_stocked end
    where id = p_line;
  if v_skip or v_new is distinct from l.product_id then
    perform public._delivery_alias_learn(d.id, l.label, case when v_skip then null else v_new end);
  end if;
  if v_cancel then
    update public.merc_additions set status = 'cancelled', message = 'Ligne corrigée dans l''appli'
      where line_id = l.id and status in ('pending', 'error')
      returning key into v_key;
    if v_key is not null then
      update public.products set active = false
        where merc_key = v_key and quantity = 0 and id is distinct from v_new
          and not exists (select 1 from public.delivery_lines x where x.product_id = products.id and x.id <> l.id and not x.skip);
      delete from public.merc_products where key = v_key;
    end if;
  end if;
  if d.order_id is not null then
    update public.order_lines ol set received_quantity = coalesce((select sum(x.quantity) from public.delivery_lines x
        where x.delivery_id = d.id and x.product_id = ol.product_id and not x.skip), 0)
      where ol.order_id = d.order_id;
  end if;
  if d.doc_kind = 'facture' then
    perform public._invoice_restate(d.id, me, ' (correction)');
  elsif d.invoice_id is not null then
    perform public._invoice_restate(d.invoice_id, me, ' (correction du bon' || case when d.bl_number <> '' then ' n° ' || d.bl_number else '' end || ')');
  end if;
  update public.deliveries set issues = public._delivery_issues(d.id, ((d.received_at at time zone 'Europe/Paris') - interval '5 hours')::date, d.auto)
    where id = d.id;
  return public._delivery_json(d.id);
end $$;

-- =================================================================================================
-- 7. Sorties Mijote et prestations (comme en 0040) : ce qui a déjà été compté ne sort pas une deuxième fois
-- =================================================================================================
create or replace function public._stock_apply(p_source text, p_ref text, p_day date, p_label text, p_on boolean) returns int
language plpgsql security definer set search_path = '' as $$
declare
  x       record;
  n       int := 0;
  q       numeric;
  v_delta numeric;
begin
  for x in
    with t as (
      select s.product_id, sum(s.stock_qty) as qty from public._stock_needs(p_source, p_ref) s
      where p_on and s.state = 'ok' and s.stock_qty is not null group by s.product_id
    ), o as (
      select * from public.stock_out so where so.source = p_source and so.ref = p_ref
    )
    select coalesce(t.product_id, o.product_id) as product_id, coalesce(t.qty, 0) as target, coalesce(o.qty, 0) as done
    from t full join o on o.product_id = t.product_id
  loop
    v_delta := x.target - x.done;
    continue when abs(v_delta) < 0.005;
    -- Compté à l'inventaire depuis le jour de la livraison Mijote (le lendemain d'une prestation) : déjà dans le compte,
    -- la sortie est notée sans bouger le stock.
    if not public._counted_from(x.product_id, case when p_source = 'prestation' then p_day + 1 else p_day end) then
      select quantity into q from public.products where id = x.product_id for update;
      if found then
        perform public._move_stock(x.product_id, q - v_delta, p_source,
          left(p_label || case when x.done <> 0 then ' (correction)' else '' end, 200), null);
      end if;
    end if;
    if x.target = 0 then
      delete from public.stock_out where source = p_source and ref = p_ref and product_id = x.product_id;
    else
      insert into public.stock_out (source, ref, product_id, day, qty, label)
        values (p_source, p_ref, x.product_id, p_day, x.target, left(p_label, 200))
      on conflict (source, ref, product_id) do update set qty = excluded.qty, day = excluded.day, label = excluded.label, updated_at = now();
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- =================================================================================================
-- 8. Réparer les unités (comme en 0046) : une ligne de bon qui n'est pas entrée (comptée à l'inventaire) ne bouge pas le stock
-- =================================================================================================
create or replace function public._stock_repair(p_product uuid default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  l    public.delivery_lines;
  d    public.deliveries;
  c    record;
  q    numeric;
  q2   numeric;
  v_moved numeric;
  v_inv boolean;
  n    int := 0;
begin
  for l in
    select x.* from public.delivery_lines x
      join public.deliveries y on y.id = x.delivery_id
      join public.products p on p.id = x.product_id
    where y.status = 'done' and not x.skip and coalesce(x.quantity, 0) > 0 and btrim(coalesce(x.unit, '')) <> ''
      and public._prod_key(x.unit) <> public._prod_key(p.unit)
      and (p_product is null or x.product_id = p_product)
      and not exists (select 1 from public.stock_repairs s where s.line_id = x.id and s.done)
    order by y.received_at, x.position
  loop
    select * into d from public.deliveries where id = l.delivery_id;
    select * into c from public._line_convert(l);
    if not c.ok then
      insert into public.stock_repairs (line_id, delivery_id, product_id, before_qty, before_unit, done)
        values (l.id, l.delivery_id, l.product_id, l.quantity, l.unit, false)
        on conflict (line_id) do nothing;
      continue;
    end if;
    if abs(c.qty - l.quantity) < 0.0005 then
      update public.delivery_lines set unit = c.unit, unit_price = c.price where id = l.id;
      delete from public.stock_repairs where line_id = l.id;
      continue;
    end if;
    v_moved := 0;
    -- Compté à l'inventaire depuis (l'heure du comptage), ou ligne d'un bon qui n'était pas entrée (compté avant sa validation).
    v_inv := exists (select 1 from public.stock_moves m where m.product_id = l.product_id and m.reason = 'inventaire'
                     and coalesce(m.counted_at, m.done_at) > d.received_at)
             or (d.doc_kind <> 'facture' and l.stocked = 0);
    if d.doc_kind = 'facture' then
      if v_inv then
        -- Le compte a été refait depuis : la ligne est convertie, sans bouger le stock.
        update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price,
            stocked = case when stocked is null then null else round(stocked * c.qty / l.quantity, 3) end
          where id = l.id;
      else
        select quantity into q from public.products where id = l.product_id;
        update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price where id = l.id;
        perform public._invoice_restate(d.id, null, ' (correction d''unité)');
        select quantity into q2 from public.products where id = l.product_id;
        v_moved := q2 - q;
      end if;
    else
      if not v_inv then
        select quantity into q from public.products where id = l.product_id for update;
        q2 := public._move_stock(l.product_id, q + c.qty - l.quantity, 'ajustement',
          left('Correction d''unité · livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur')
            || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end || ' du ' || to_char(coalesce(d.bl_date, d.received_at::date), 'DD/MM')
            || ' : ' || public._qty_fr(l.quantity) || ' ' || l.unit || ' → ' || public._qty_fr(c.qty) || ' ' || c.unit, 200), null);
        v_moved := q2 - q;
      end if;
      update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price where id = l.id;
      if d.invoice_id is not null and not v_inv then
        perform public._invoice_restate(d.invoice_id, null, ' (correction d''unité du bon)');
      end if;
    end if;
    insert into public.stock_repairs (line_id, delivery_id, product_id, before_qty, before_unit, after_qty, after_unit, moved, done, at)
      values (l.id, l.delivery_id, l.product_id, l.quantity, l.unit, c.qty, c.unit, v_moved, true, now())
      on conflict (line_id) do update set after_qty = excluded.after_qty, after_unit = excluded.after_unit, moved = excluded.moved,
        done = true, at = now();
    n := n + 1;
  end loop;
  return n;
end $$;


-- =================================================================================================
-- 9. Droits
-- =================================================================================================
revoke all on function public._counted_since(uuid, timestamptz), public._counted_from(uuid, date),
  public._bon_counted(public.deliveries, uuid), public._invoice_counted(uuid, uuid), public._delivery_issues(uuid, date, boolean),
  public._delivery_validate(uuid, boolean, numeric, text, uuid, boolean), public._stock_apply(text, text, date, text, boolean),
  public._stock_repair(uuid) from public, anon, authenticated;
grant execute on function public.count_stock(jsonb), public.delivery_fix_line(uuid, numeric, uuid, text, boolean) to anon, authenticated;

commit;
