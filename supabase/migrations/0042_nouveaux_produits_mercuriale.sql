-- Nuba Gestion · 0042 : les nouveaux produits lus sur les bons de livraison entrent dans la mercuriale.
-- À exécuter après la 0041. Se relance sans risque.
--
-- Demande du gérant : « ajoute automatiquement les nouveaux produits scannés sur les bons de livraison à la
-- mercuriale Nuba, avec tous les détails ». Son choix : on écrit dans la mercuriale Saveurs Nomades (l'onglet
-- PRIX INGREDIENTS de la mercuriale Nuba en est la copie), seulement les nouveaux produits.
-- - La lecture du bon donne, pour une marchandise absente de la mercuriale, un nom propre (« new_name »), une
--   catégorie parmi celles de la mercuriale et le poids d'une pièce s'il est écrit.
-- - À la réception (toute seule ou à la main), le produit est créé dans le catalogue de l'appli (merc_products,
--   avec le prix du bon), suivi en stock, et mis en file (merc_additions). Un nom déjà connu est simplement relié.
-- - Le script Google prend la file (merc_additions_pending) : il ajoute une ligne en bas de PRIX INGREDIENTS
--   (catégorie, ingrédient, unité d'achat, poids d'une pièce) et le prix dans HISTORIQUE PRIX (date du bon, prix,
--   fournisseur, document), puis le dit (merc_additions_done). Il n'efface ni ne change jamais une ligne existante ;
--   les formules de la feuille font le reste. Les allergènes restent à remplir par le gérant.
-- - Tant que le produit n'est pas revenu par la mercuriale Nuba, l'envoi du catalogue (sync_merc_products) le garde.
-- - Un écart « nouveau produit » prévient le gérant par e-mail. Corrigé après coup vers un autre produit avant
--   d'être écrit, l'ajout est annulé.

begin;

do $$
begin
  if to_regprocedure('public._delivery_validate(uuid, boolean, numeric, text, uuid, boolean)') is null
     or to_regprocedure('public.delivery_fix_line(uuid, numeric, uuid, text, boolean)') is null then
    raise exception 'Il manque la mise à jour 0041 (réception automatique). Exécute-la d''abord, puis relance celle-ci (0042).';
  end if;
end $$;

-- ---------- Colonnes et file d'attente ------------------------------------------------------------
alter table public.delivery_lines add column if not exists new_name text not null default '';         -- nom proposé par la lecture
alter table public.delivery_lines add column if not exists new_category text not null default '';     -- catégorie proposée
alter table public.delivery_lines add column if not exists new_piece_g numeric;                       -- poids d'une pièce (g)
alter table public.delivery_lines add column if not exists new_product boolean not null default false; -- à ajouter à la mercuriale

-- Les produits à écrire dans la mercuriale Saveurs Nomades (par le script Google).
create table if not exists public.merc_additions (
  id          uuid primary key default gen_random_uuid(),
  key         text not null unique,                 -- _prod_key(name), comme merc_products
  name        text not null,
  category    text not null default '',
  unit        text not null default '',
  piece_g     numeric,
  price_ht    numeric,
  supplier    text not null default '',
  invoice_date date,
  bl_number   text not null default '',
  bl_label    text not null default '',             -- la désignation telle qu'écrite sur le bon
  delivery_id uuid references public.deliveries (id) on delete set null,
  line_id     uuid,
  created_by  uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now(),
  status      text not null default 'pending' check (status in ('pending', 'written', 'exists', 'error', 'cancelled')),
  sheet_row   int,
  message     text not null default '',
  tries       int not null default 0,
  written_at  timestamptz,
  seen_at     timestamptz                           -- revenu par la mercuriale Nuba (sync_merc_products)
);
create index if not exists merc_additions_recent on public.merc_additions (created_at desc);
alter table public.merc_additions enable row level security;
-- Aucun accès direct : le script passe par merc_additions_pending / _done, l'appli par merc_additions_list.
revoke all on public.merc_additions from anon, authenticated;

-- ---------- Unités de la mercuriale : kg, L ou pièce ----------------------------------------------
-- Une quantité lue en g, cl ou ml est ramenée au kg ou au litre (factor : multiplier la quantité, diviser le prix).
create or replace function public._merc_unit(p_unit text, out unit text, out factor numeric)
language sql immutable set search_path = '' as $$
  select case when x.k in ('kg', 'kgs', 'kilo', 'kilos', 'kilogramme', 'kilogrammes', 'g', 'gr', 'grs', 'gramme', 'grammes') then 'kg'
              when x.k in ('l', 'lt', 'lts', 'ltr', 'litre', 'litres', 'cl', 'ml') then 'L'
              else 'pièce' end,
         case when x.k in ('g', 'gr', 'grs', 'gramme', 'grammes', 'ml') then 0.001
              when x.k = 'cl' then 0.01
              else 1 end
  from (select public._prod_key(p_unit) as k) x
$$;

-- ---------- La lecture : un nom et une catégorie pour un produit absent de la liste ----------------
create or replace function public._delivery_schema() returns jsonb
language sql immutable set search_path = '' as $$
  select '{
    "type": "object", "additionalProperties": false,
    "required": ["readable", "supplier", "bl_number", "bl_date", "total_ht", "remarks", "lines"],
    "properties": {
      "readable": {"type": "boolean", "description": "false si la photo ne montre pas un bon de livraison ou une facture lisible"},
      "supplier": {"type": "string", "description": "Nom du fournisseur tel qu''écrit sur le bon"},
      "bl_number": {"type": "string", "description": "Numéro du bon de livraison ou de la facture, vide s''il n''y en a pas"},
      "bl_date": {"type": "string", "description": "Date du bon au format AAAA-MM-JJ, vide si absente"},
      "total_ht": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Total hors taxes du bon, null s''il n''est pas écrit"},
      "remarks": {"type": "string", "description": "Ce qui est illisible ou douteux, en une phrase simple en français ; vide sinon"},
      "lines": {"type": "array", "items": {"type": "object", "additionalProperties": false,
        "required": ["label", "product", "quantity", "unit", "unit_price", "lot", "use_by", "new_name", "category", "piece_g"],
        "properties": {
          "label": {"type": "string", "description": "Désignation telle qu''écrite sur le bon"},
          "product": {"type": "string", "description": "Nom exact du produit de référence correspondant, copié de la liste ; vide si aucun ne correspond"},
          "quantity": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Quantité livrée, convertie dans l''unité d''achat du produit de référence quand il y en a un, sinon en kg, L ou pièce"},
          "unit": {"type": "string", "description": "Unité de cette quantité : kg, L ou pièce de préférence"},
          "unit_price": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Prix unitaire HT pour cette unité, null s''il n''est pas écrit"},
          "lot": {"type": "string", "description": "Numéro de lot s''il est écrit, vide sinon"},
          "use_by": {"type": "string", "description": "Date limite (DLC ou DDM) au format AAAA-MM-JJ, vide sinon"},
          "new_name": {"type": "string", "description": "Marchandise absente de la liste : son nom, court et clair, écrit comme ceux de la liste ; vide sinon"},
          "category": {"type": "string", "description": "Marchandise absente de la liste : sa catégorie, copiée de la liste des catégories ; vide sinon"},
          "piece_g": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Marchandise absente de la liste, vendue à la pièce : poids d''une pièce en grammes s''il est écrit ; null sinon"}}}}}}'::jsonb
$$;

create or replace function public._delivery_prompt(p_supplier text) returns text
language sql stable security definer set search_path = '' as $$
  select 'Tu lis la photo d''un bon de livraison (ou d''une facture) reçu par la Nuba, un restaurant-bar de Toulouse. '
    || 'Relève chaque ligne de produit livré. Pour chacune, choisis le produit de référence correspondant dans la liste ci-dessous '
    || '(copie son nom exactement) ou laisse « product » vide si aucun ne correspond vraiment. '
    || 'Convertis la quantité dans l''unité d''achat du produit de référence : par exemple 2 colis de 5 kg font 10 kg, '
    || 'un carton de 24 bouteilles fait 24 pièces, un bidon de 5 L fait 5 L. Le prix unitaire HT suit la même unité. '
    || 'N''invente rien : une valeur absente ou illisible reste vide (ou null), et tu le signales dans « remarks ». '
    || 'Ignore les lignes de transport, de consigne ou de remise.'
    || E'\n\nUne marchandise qui ne correspond à aucun produit de la liste est un nouveau produit : laisse « product » vide, '
    || 'et remplis « new_name » avec son nom, court et clair, écrit comme ceux de la liste (par exemple « Burrata 125 g » ou '
    || '« Sirop de grenadine ») : sans code article, en gardant le poids ou le format seulement s''il distingue le produit. '
    || 'Choisis sa « category » dans la liste des catégories en bas. Donne sa quantité en kg, L ou pièce, avec le prix unitaire HT '
    || 'pour cette unité, et « piece_g », le poids d''une pièce en grammes, s''il est vendu à la pièce et que ce poids est écrit. '
    || 'Pour une ligne reliée à un produit de la liste, « new_name » et « category » restent vides et « piece_g » à null.'
    || case when coalesce(p_supplier, '') <> '' then E'\n\nFournisseur attendu : ' || p_supplier || '.' else '' end
    || E'\n\nProduits de référence (nom | unité d''achat | fournisseur habituel) :\n'
    || coalesce((select string_agg(m.name || ' | ' || m.unit || ' | ' || m.supplier
                   || case when m.label <> '' and public._prod_key(m.label) <> m.key then ' | aussi appelé : ' || m.label else '' end, E'\n' order by m.position)
                 from public.merc_products m), '(liste vide)')
    || E'\n\nCatégories : '
    || coalesce((select string_agg(c, ' ; ' order by c) from (select distinct m.category as c from public.merc_products m where m.category <> '') x), '(aucune)')
$$;

-- Ce que Claude a lu, appliqué à la réception (comme en 0029), avec le nom et la catégorie d'un nouveau produit.
create or replace function public._delivery_apply_scan(p_id uuid, p_result jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  l      jsonb;
  v_key  text;
  v_mk   text;
  v_prod uuid;
  v_line uuid;
  v_lab  text;
  v_new  text;
  v_cat  text;
  n      int;
  v_sup  uuid;
begin
  select * into d from public.deliveries where id = p_id;
  if not (coalesce(p_result ->> 'readable', 'true'))::boolean then
    update public.deliveries set scan_status = 'error', scan_error = 'Le bon n''est pas lisible sur la photo : reprends-le en photo, bien à plat et éclairé.' where id = p_id;
    return;
  end if;
  if d.supplier_id is null then
    v_sup := public._supplier_by_name(public._mtext(p_result -> 'supplier', 80));
    if v_sup is not null then
      update public.deliveries set supplier_id = v_sup, supplier_name = (select name from public.suppliers where id = v_sup) where id = p_id;
      if d.order_id is null then
        perform public._delivery_attach_order(p_id, o.id) from public.orders o
          where o.supplier_id = v_sup and o.status = 'sent'
            and not exists (select 1 from public.deliveries x where x.order_id = o.id and x.status = 'draft' and x.id <> p_id)
          order by o.sent_at desc nulls last limit 1;
      end if;
    elsif d.supplier_name = '' then
      update public.deliveries set supplier_name = public._mtext(p_result -> 'supplier', 80) where id = p_id;
    end if;
  end if;
  update public.deliveries set
      bl_number = public._mtext(p_result -> 'bl_number', 60),
      bl_date = public._mdate(p_result -> 'bl_date'),
      bl_total_ht = round(public._mnum(p_result -> 'total_ht'), 2),
      scan_note = public._mtext(p_result -> 'remarks', 400),
      scan_status = 'done', scan_error = ''
    where id = p_id;

  -- Une nouvelle lecture remplace la précédente ; les lignes attendues gardent leur place.
  delete from public.delivery_lines where delivery_id = p_id and source = 'scan';
  update public.delivery_lines set quantity = null, lot = '', use_by = null where delivery_id = p_id and source = 'order';
  select coalesce(max(position), 0) into n from public.delivery_lines where delivery_id = p_id;
  for l in select value from jsonb_array_elements(coalesce(p_result -> 'lines', '[]')) loop
    v_key := public._prod_key(public._mtext(l -> 'product', 120));
    v_lab := public._prod_key(public._mtext(l -> 'label', 120));
    v_new := btrim(regexp_replace(public._mtext(l -> 'new_name', 120), '\s+', ' ', 'g'));
    v_cat := public._mtext(l -> 'category', 60);
    v_mk := null;
    v_prod := null;
    if v_key <> '' then
      select key into v_mk from public.merc_products where key = v_key;
    end if;
    -- Sans produit de référence reconnu : la désignation elle-même, le nom sur l'étiquette, ou le nom proposé.
    if v_mk is null and v_lab <> '' then
      select key into v_mk from public.merc_products where key = v_lab or (label <> '' and public._prod_key(label) = v_lab)
        order by key = v_lab desc limit 1;
    end if;
    if v_mk is null and public._prod_key(v_new) <> '' then
      select key into v_mk from public.merc_products where key = public._prod_key(v_new);
    end if;
    if v_mk is not null then select id into v_prod from public.products where merc_key = v_mk; end if;
    if v_prod is null and v_mk is null then
      select id into v_prod from public.products
        where active and public._prod_key(name) <> '' and public._prod_key(name) in (v_key, v_lab, public._prod_key(v_new)) limit 1;
    end if;
    -- Une ligne attendue (commande) pour ce produit : elle reçoit ce qui est livré.
    v_line := null;
    if v_prod is not null then
      select id into v_line from public.delivery_lines where delivery_id = p_id and product_id = v_prod and source = 'order' and quantity is null limit 1;
    end if;
    if v_line is not null then
      update public.delivery_lines set quantity = round(public._mnum(l -> 'quantity'), 3),
          unit_price = coalesce(round(public._mnum(l -> 'unit_price'), 4), unit_price),
          lot = public._mtext(l -> 'lot', 60), use_by = public._mdate(l -> 'use_by'),
          label = coalesce(nullif(public._mtext(l -> 'label', 160), ''), label)
        where id = v_line;
    else
      n := n + 1;
      insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, lot, use_by, source,
                                         new_name, new_category, new_piece_g, new_product)
        values (p_id, n, public._mtext(l -> 'label', 160), v_prod, case when v_prod is null then v_mk end,
                round(public._mnum(l -> 'quantity'), 3), public._mtext(l -> 'unit', 20), round(public._mnum(l -> 'unit_price'), 4),
                public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), 'scan',
                case when v_prod is null and v_mk is null then v_new else '' end,
                case when v_prod is null and v_mk is null then v_cat else '' end,
                case when v_prod is null and v_mk is null then round(public._mnum(l -> 'piece_g'), 1) end,
                -- Une marchandise (pas des frais de transport, sauf un emballage acheté comme tel) sans produit connu.
                v_prod is null and v_mk is null and public._prod_key(v_new) <> ''
                  and not (public._delivery_fee(v_new) and public._prod_key(v_cat) !~ 'emballage'));
    end if;
  end loop;
end $$;

-- ---------- Créer les nouveaux produits d'une réception ---------------------------------------------
-- Chaque ligne « nouveau produit » encore sans produit : reliée à un produit déjà connu sous ce nom, sinon ajoutée au
-- catalogue (merc_products, prix du bon) et mise en file pour la mercuriale Saveurs Nomades. La quantité et le prix
-- passent dans l'unité de la mercuriale (kg, L ou pièce). Renvoie le nombre de produits ajoutés.
create or replace function public._delivery_new_products(p_id uuid, p_by uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  l      public.delivery_lines;
  v_name text;
  v_key  text;
  v_mk   text;
  v_prod uuid;
  v_cat  text;
  v_unit text;
  v_f    numeric;
  v_sup  text;
  v_pos  int;
  v_price numeric;
  n      int := 0;
begin
  select * into d from public.deliveries where id = p_id;
  v_sup := left(coalesce((select name from public.suppliers where id = d.supplier_id), nullif(btrim(d.supplier_name), ''), ''), 80);
  for l in select * from public.delivery_lines where delivery_id = p_id and new_product and not skip
             and product_id is null and merc_key is null and coalesce(quantity, 0) > 0 order by position loop
    v_name := left(btrim(regexp_replace(coalesce(nullif(btrim(l.new_name), ''), btrim(l.label)), '\s+', ' ', 'g')), 120);
    -- Une majuscule au début, comme dans la mercuriale (« CAROTTES » reste tel quel).
    v_name := upper(left(v_name, 1)) || substr(v_name, 2);
    v_key := public._prod_key(v_name);
    if v_key = '' then
      update public.delivery_lines set new_product = false where id = l.id;
      continue;
    end if;
    -- Déjà dans la mercuriale, ou déjà suivi en stock sous ce nom : on le relie au lieu de l'ajouter.
    select key into v_mk from public.merc_products where key = v_key or (label <> '' and public._prod_key(label) = v_key)
      order by key = v_key desc limit 1;
    if v_mk is not null then
      update public.delivery_lines set merc_key = v_mk, new_product = false where id = l.id;
      continue;
    end if;
    select id into v_prod from public.products where active and public._prod_key(name) = v_key limit 1;
    if v_prod is not null then
      update public.delivery_lines set product_id = v_prod, new_product = false where id = l.id;
      continue;
    end if;
    exit when n >= 30;   -- garde-fou : un bon mal lu n'ajoute pas cent produits
    select u.unit, u.factor into v_unit, v_f from public._merc_unit(l.unit) u;
    v_cat := coalesce((select m.category from public.merc_products m
                       where m.category <> '' and public._prod_key(m.category) = public._prod_key(l.new_category) limit 1), '');
    v_price := case when l.unit_price is not null and l.unit_price >= 0 then round(l.unit_price / v_f, 4) end;
    select coalesce(max(position), 0) + 1 into v_pos from public.merc_products;
    insert into public.merc_products (key, name, category, supplier, unit, piece_g, position, synced_at)
      values (v_key, v_name, v_cat, v_sup, v_unit,
              case when v_unit = 'pièce' and l.new_piece_g > 0 and l.new_piece_g < 100000 then round(l.new_piece_g, 1) end, v_pos, now())
      on conflict (key) do nothing;
    insert into public.merc_product_prices (key, price_ht, invoice_date, source)
      values (v_key, v_price, coalesce(d.bl_date, public.service_day()),
              left('Bon de livraison' || case when v_sup <> '' then ' ' || v_sup else '' end || case when d.bl_number <> '' then ' n°' || d.bl_number else '' end, 200))
      on conflict (key) do nothing;
    insert into public.merc_additions (key, name, category, unit, piece_g, price_ht, supplier, invoice_date, bl_number, bl_label,
                                       delivery_id, line_id, created_by)
      values (v_key, v_name, v_cat, v_unit, case when v_unit = 'pièce' and l.new_piece_g > 0 and l.new_piece_g < 100000 then round(l.new_piece_g, 1) end,
              v_price, v_sup, coalesce(d.bl_date, public.service_day()), d.bl_number, left(btrim(l.label), 160), p_id, l.id, p_by)
      on conflict (key) do update set name = excluded.name, category = excluded.category, unit = excluded.unit, piece_g = excluded.piece_g,
          price_ht = excluded.price_ht, supplier = excluded.supplier, invoice_date = excluded.invoice_date, bl_number = excluded.bl_number,
          bl_label = excluded.bl_label, delivery_id = excluded.delivery_id, line_id = excluded.line_id, created_by = excluded.created_by,
          created_at = now(), status = 'pending', sheet_row = null, message = '', tries = 0, written_at = null, seen_at = null
        where public.merc_additions.status = 'cancelled';
    update public.delivery_lines set merc_key = v_key, unit = v_unit, new_name = v_name, new_category = v_cat,
        quantity = round(l.quantity * v_f, 3), unit_price = v_price
      where id = l.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------- Les écarts : en plus, « nouveau produit » ------------------------------------------------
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
    select x.*, coalesce(p.name, m.name, nullif(btrim(x.new_name), ''), nullif(btrim(x.label), ''), 'Produit') as pname,
           coalesce(nullif(p.unit, ''), nullif(m.unit, ''), x.unit, '') as punit, p.merc_key as pmerc, p.unit_price as pprice,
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
    -- Un produit ajouté à la mercuriale d'après ce bon.
    if l.new_product and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'new', 'product', l.pname,
        'text', 'Nouveau produit ajouté à la mercuriale (' || coalesce(nullif(l.mcat, ''), nullif(l.new_category, ''), 'catégorie à choisir')
          || case when l.unit_price is not null then ', ' || public._eur(l.unit_price) || ' HT / ' || l.punit else '' end
          || ') : allergènes à compléter');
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

-- ---------- Valider une réception : les nouveaux produits d'abord ------------------------------------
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
  n_gap  int;
  n_new  int;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status <> 'draft' then raise exception 'Cette livraison est déjà réceptionnée.' using errcode = 'P0001'; end if;
  if p_ok is not true and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'Décris le problème constaté à la réception.' using errcode = 'P0001';
  end if;
  -- Les nouveaux produits entrent dans la mercuriale (et en stock, plus bas, comme les autres).
  perform public._delivery_new_products(p_id, p_by);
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

  -- Le gérant est prévenu d'un problème, d'un écart ou d'un nouveau produit.
  select count(*) filter (where i ->> 'kind' <> 'new'), count(*) filter (where i ->> 'kind' = 'new') into n_gap, n_new
    from jsonb_array_elements(v_issues) i;
  select * into m from public.email_settings;
  if (p_ok is not true or jsonb_array_length(v_issues) > 0) and m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
    v_who := coalesce((select first_name from public.profiles where id = p_by), 'l''équipe');
    select string_agg('- ' || case when i ->> 'product' <> '' then (i ->> 'product') || ' : ' else '' end || (i ->> 'text'), E'\n') into v_body
      from jsonb_array_elements(v_issues) i;
    perform public._email_queue('livraison', m.notify_email,
      'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'reçue') || ' : '
      || case when p_ok is not true then 'problème signalé'
              else concat_ws(', ', case when n_gap > 0 or n_new = 0 then n_gap || ' écart(s)' end,
                             case when n_new > 0 then n_new || case when n_new > 1 then ' nouveaux produits' else ' nouveau produit' end end) end,
      case when p_auto then 'Réception automatique, d''après la photo du bon prise par ' || v_who else 'Réception par ' || v_who end
      || case when d.bl_number <> '' then ', bon n° ' || d.bl_number else '' end || E'.\n\n'
      || case when p_ok is not true then 'Problème signalé : ' || coalesce(btrim(p_note), '') || E'\n\n' else '' end
      || coalesce(v_body, '')
      || case when n_new > 0 then E'\n\nLes nouveaux produits partent en bas de PRIX INGREDIENTS (mercuriale Saveurs Nomades) au prochain passage '
           || 'du script Google, avec leur prix dans HISTORIQUE PRIX. Il te reste leurs allergènes à remplir.' else '' end
      || E'\n\n[[Voir la livraison|' || m.app_url || '#/livraisons?l=' || p_id || ']]');
  end if;
  return public._delivery_json(p_id);
end $$;

-- ---------- Les lignes vérifiées à la main : le nouveau produit, son nom et sa catégorie ---------------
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
    insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, lot, use_by, ordered, skip, source,
                                       new_name, new_category, new_piece_g, new_product)
      values (p_id, n, public._mtext(l -> 'label', 160),
              (select id from public.products where id = case when (l ->> 'product_id') ~ '^[0-9a-f-]{36}$' then (l ->> 'product_id')::uuid end),
              (select key from public.merc_products where key = l ->> 'merc_key'),
              round(public._mnum(l -> 'quantity'), 3), public._mtext(l -> 'unit', 20), round(public._mnum(l -> 'unit_price'), 4),
              public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), round(public._mnum(l -> 'ordered'), 2),
              coalesce((l ->> 'skip')::boolean, false),
              case when l ->> 'source' in ('scan', 'order', 'manual') then l ->> 'source' else 'manual' end,
              btrim(public._mtext(l -> 'new_name', 120)), public._mtext(l -> 'new_category', 60),
              round(public._mnum(l -> 'new_piece_g'), 1), coalesce((l ->> 'new_product')::boolean, false));
  end loop;
  -- Une ligne reliée à un produit n'est plus un nouveau produit.
  update public.delivery_lines set new_product = false
    where delivery_id = p_id and new_product and (product_id is not null or merc_key is not null or skip);
  return public._delivery_json(p_id);
end $$;

-- ---------- Corriger après coup : un nouveau produit mal lu est retiré de la file -----------------------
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
  -- Le nouveau produit de cette ligne n'en était pas un (autre produit, ou pas de la marchandise).
  v_cancel := l.new_product and (v_skip or v_new is distinct from l.product_id);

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
      skip = v_skip, unmatched = false, new_product = new_product and not v_cancel
    where id = p_line;
  -- Pas encore écrit dans la mercuriale : l'ajout est annulé, et le produit créé pour lui disparaît s'il est vide.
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
  update public.deliveries set issues = public._delivery_issues(d.id, ((d.received_at at time zone 'Europe/Paris') - interval '5 hours')::date, d.auto)
    where id = d.id;
  return public._delivery_json(d.id);
end $$;

-- ---------- Le catalogue reçu de la mercuriale Nuba garde les produits pas encore revenus -------------
-- Comme en 0029, plus : un produit ajouté d'après un bon (merc_additions) n'est pas retiré tant qu'il n'est pas
-- revenu par la mercuriale Nuba (14 jours au plus) ; quand il revient, l'ajout est noté « vu ».
create or replace function public.sync_merc_products(p_key text, p_payload jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s      public.merc_sync;
  r      jsonb;
  v_key  text;
  keys   text[] := '{}';
  dups   text[] := '{}';
  n_pos  int := 0;
  n_link int := 0;
  pid    uuid;
begin
  select * into s from public.merc_sync;
  if s.key_hash is null or coalesce(p_key, '') = '' or sha256(convert_to(p_key, 'UTF8')) <> s.key_hash then
    if (select count(*) from public.merc_sync_log where not ok and at > now() - interval '1 hour') < 50 then
      insert into public.merc_sync_log (brand, ok, message) values ('produits', false, 'Clé refusée');
    end if;
    return jsonb_build_object('ok', false, 'error', 'key');
  end if;
  if p_payload ->> 'brand' is distinct from 'produits' or coalesce(jsonb_typeof(p_payload -> 'products'), '') <> 'array'
     or jsonb_array_length(p_payload -> 'products') > 3000 then
    return jsonb_build_object('ok', false, 'error', 'payload');
  end if;
  if jsonb_array_length(p_payload -> 'products') = 0 and (select count(*) from public.merc_products) > 10 then
    insert into public.merc_sync_log (brand, ok, message) values ('produits', false, 'Liste vide : rien n''a été retiré.');
    return jsonb_build_object('ok', false, 'error', 'empty');
  end if;

  begin
    for r in select value from jsonb_array_elements(p_payload -> 'products') loop
      v_key := public._prod_key(public._mtext(r -> 'name', 120));
      continue when v_key = '';
      if v_key = any (keys) then
        dups := dups || public._mtext(r -> 'name', 80);
        continue;
      end if;
      keys := keys || v_key;
      n_pos := n_pos + 1;
      insert into public.merc_products (key, name, category, supplier, unit, piece_g, label, allergens, position, synced_at)
        values (v_key, public._mtext(r -> 'name', 120), public._mtext(r -> 'category', 60), public._mtext(r -> 'supplier', 80),
                public._mtext(r -> 'unit', 20), public._mnum(r -> 'piece_g'), public._mtext(r -> 'label', 120),
                public._mtext(r -> 'allergens', 300), n_pos, now())
        on conflict (key) do update set name = excluded.name, category = excluded.category, supplier = excluded.supplier,
          unit = excluded.unit, piece_g = excluded.piece_g, label = excluded.label, allergens = excluded.allergens,
          position = excluded.position, synced_at = excluded.synced_at;
      insert into public.merc_product_prices (key, price_ht, invoice_date, source)
        values (v_key, public._mnum(r -> 'price'), public._mdate(r -> 'invoice_date'), public._mtext(r -> 'source', 200))
        on conflict (key) do update set price_ht = excluded.price_ht, invoice_date = excluded.invoice_date, source = excluded.source;
    end loop;
    delete from public.merc_products mp where not (mp.key = any (keys))
      and not exists (select 1 from public.merc_additions a where a.key = mp.key and a.status <> 'cancelled'
                        and a.seen_at is null and a.created_at > now() - interval '14 days');
    update public.merc_additions set seen_at = now() where seen_at is null and key = any (keys);

    -- Les produits déjà suivis sous le même nom sont reliés d'eux-mêmes.
    update public.products p set merc_key = public._prod_key(p.name)
      where p.merc_key is null and public._prod_key(p.name) = any (keys)
        and not exists (select 1 from public.products q where q.merc_key = public._prod_key(p.name));
    get diagnostics n_link = row_count;
    for pid in select id from public.products where merc_key is not null loop
      perform public._product_from_merc(pid);
    end loop;

    delete from public.merc_sync_log where at < now() - interval '30 days';
    insert into public.merc_sync_log (brand, ok, message)
      values ('produits', true, cardinality(keys) || ' produit(s)'
        || case when n_link > 0 then ', ' || n_link || ' produit(s) du stock relié(s)' else '' end
        || case when cardinality(dups) > 0 then ' · en double : ' || array_to_string(dups[1:5], ', ') else '' end);
    return jsonb_build_object('ok', true, 'counts', jsonb_build_object('products', cardinality(keys), 'linked', n_link, 'duplicates', cardinality(dups)));
  exception when others then
    insert into public.merc_sync_log (brand, ok, message) values ('produits', false, left('Envoi refusé par la base : ' || sqlerrm, 300));
    return jsonb_build_object('ok', false, 'error', 'db', 'message', sqlerrm);
  end;
end $$;

-- ---------- Le script Google : ce qu'il faut écrire dans Saveurs Nomades, puis ce qu'il a fait ---------
create or replace function public.merc_additions_pending(p_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.merc_sync;
begin
  select * into s from public.merc_sync;
  if s.key_hash is null or coalesce(p_key, '') = '' or sha256(convert_to(p_key, 'UTF8')) <> s.key_hash then
    return jsonb_build_object('ok', false, 'error', 'key');
  end if;
  return jsonb_build_object('ok', true, 'additions', coalesce((
    select jsonb_agg(jsonb_build_object(
        'id', a.id, 'name', a.name, 'category', a.category, 'unit', a.unit, 'piece_g', a.piece_g, 'price', a.price_ht,
        'supplier', a.supplier, 'date', a.invoice_date,
        'document', 'Bon de livraison' || case when a.supplier <> '' then ' ' || a.supplier else '' end
          || case when a.bl_number <> '' then ' n°' || a.bl_number else '' end
          || case when a.bl_label <> '' then ' (« ' || a.bl_label || ' »)' else '' end || ', lu par l''appli Nuba')
      order by a.created_at)
    from public.merc_additions a
    where a.status in ('pending', 'error') and a.tries < 30 and a.created_at > now() - interval '30 days'), '[]'::jsonb));
end $$;

-- p_done : [{id, status: 'written' | 'exists' | 'error', row, message}].
create or replace function public.merc_additions_done(p_key text, p_done jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s public.merc_sync;
  r jsonb;
  n int := 0;
  e int := 0;
begin
  select * into s from public.merc_sync;
  if s.key_hash is null or coalesce(p_key, '') = '' or sha256(convert_to(p_key, 'UTF8')) <> s.key_hash then
    return jsonb_build_object('ok', false, 'error', 'key');
  end if;
  if coalesce(jsonb_typeof(p_done), '') <> 'array' or jsonb_array_length(p_done) > 500 then
    return jsonb_build_object('ok', false, 'error', 'payload');
  end if;
  for r in select value from jsonb_array_elements(p_done) loop
    continue when coalesce(r ->> 'id', '') !~ '^[0-9a-f-]{36}$' or r ->> 'status' not in ('written', 'exists', 'error');
    update public.merc_additions set
        status = r ->> 'status',
        sheet_row = case when (r ->> 'row') ~ '^[0-9]{1,6}$' then (r ->> 'row')::int else sheet_row end,
        message = public._mtext(r -> 'message', 300),
        tries = tries + case when r ->> 'status' = 'error' then 1 else 0 end,
        written_at = case when r ->> 'status' in ('written', 'exists') then now() else written_at end
      where id = (r ->> 'id')::uuid and status in ('pending', 'error');
    if found then
      if r ->> 'status' = 'error' then e := e + 1; else n := n + 1; end if;
    end if;
  end loop;
  if n + e > 0 then
    insert into public.merc_sync_log (brand, ok, message)
      values ('ajouts', e = 0, n || ' nouveau(x) produit(s) écrit(s) dans Saveurs Nomades' || case when e > 0 then ', ' || e || ' en erreur' else '' end);
  end if;
  return jsonb_build_object('ok', true, 'counts', jsonb_build_object('written', n, 'errors', e));
end $$;

-- ---------- Pour l'appli : les produits ajoutés d'après les bons (avec leur prix) -------------------
create or replace function public.merc_additions_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (public.can('stocks') or public.can('fiches')) then
    raise exception 'Réservé au gérant et aux responsables des stocks ou des fiches.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'category', a.category, 'unit', a.unit, 'piece_g', a.piece_g,
        'price_ht', a.price_ht, 'supplier', a.supplier, 'invoice_date', a.invoice_date, 'bl_number', a.bl_number, 'bl_label', a.bl_label,
        'delivery_id', a.delivery_id, 'status', a.status, 'sheet_row', a.sheet_row, 'message', a.message, 'created_at', a.created_at,
        'written_at', a.written_at, 'seen_at', a.seen_at,
        'by', (select first_name from public.profiles where id = a.created_by)) order by a.created_at desc)
    from (select * from public.merc_additions where created_at > now() - interval '60 days' order by created_at desc limit 100) a), '[]'::jsonb);
end $$;

-- ---------- Droits ------------------------------------------------------------------------------
revoke all on function public._merc_unit(text), public._delivery_new_products(uuid, uuid), public.merc_additions_pending(text),
  public.merc_additions_done(text, jsonb), public.merc_additions_list()
  from public, anon, authenticated;
-- Le script Google, avec la clé publique de l'appli (rôle anon) puis la clé de synchronisation.
grant execute on function public.merc_additions_pending(text), public.merc_additions_done(text, jsonb) to anon, authenticated;
grant execute on function public.merc_additions_list() to authenticated;

commit;
