-- Nuba Gestion · 0043 : le contenu des colis, retenu pour chaque produit, et les unités vérifiées à la réception.
-- À exécuter après la 0042. Se relance sans risque.
--
-- Question du gérant : « les quantités ou les poids sont-ils calculés par rapport au contenant, comme les burgers
-- qui sont à 4 par paquet ? ». Son choix : retenir le contenu des colis, et ne pas valider seule une réception
-- dont l'unité ne colle pas.
-- - Chaque produit suivi peut garder le contenu d'un colis (products.pack_size, pack_name) : « 1 paquet = 4 pièces ».
--   Il se remplit tout seul la première fois qu'un bon l'écrit, ou qu'une personne le donne en vérifiant une ligne ;
--   il se corrige dans Stocks (set_product_pack, can('stocks')).
-- - La lecture du bon reçoit ce contenu avec la mercuriale (« colis : paquet de 4 pièce »), et rend pour chaque ligne
--   le nombre de colis (packs), leur nom (pack_name) et leur contenu s'il est écrit (pack_size).
-- - La base convertit elle-même chaque ligne lue (_delivery_line_units) : g en kg, cl en L, colis dans l'unité du stock,
--   kg en pièces (et l'inverse) avec le poids d'une pièce de la mercuriale. Le prix suit.
-- - Une ligne dont l'unité ne colle toujours pas avec celle du stock (_delivery_unit_issue) : la réception ne se valide
--   pas toute seule (auto_error, le gérant est prévenu au bout d'un quart d'heure comme en 0041), et la validation à la
--   main la refuse tant qu'une personne n'a pas indiqué la quantité (unit_ok).

begin;

do $$
begin
  if to_regprocedure('public._delivery_new_products(uuid, uuid)') is null or to_regclass('public.merc_additions') is null then
    raise exception 'Il manque la mise à jour 0042 (nouveaux produits des bons). Exécute-la d''abord, puis relance celle-ci (0043).';
  end if;
end $$;

-- ---------- Colonnes ------------------------------------------------------------------------
alter table public.products add column if not exists pack_size numeric(12, 3);                       -- contenu d'un colis, dans l'unité du stock
alter table public.products add column if not exists pack_name text not null default '';             -- paquet, carton, sac…
do $$ begin
  alter table public.products add constraint products_pack_size_check check (pack_size is null or pack_size > 0);
exception when duplicate_object then null;
end $$;
alter table public.delivery_lines add column if not exists packs numeric(12, 3);                    -- nombre de colis écrit sur le bon
alter table public.delivery_lines add column if not exists pack_name text not null default '';      -- leur nom
alter table public.delivery_lines add column if not exists pack_size numeric(12, 3);                -- contenu d'un colis (bon, ou personne)
alter table public.delivery_lines add column if not exists unit_ok boolean not null default false;  -- quantité vérifiée par une personne

-- ---------- Unités ------------------------------------------------------------------------------
-- La famille d'une unité : 'kg' (g, kg…), 'L' (ml, cl, L…), 'pièce' (pièce, unité, bouteille…), 'colis' (paquet, carton,
-- sac, caisse…), '' sans unité, sinon l'unité elle-même. factor : combien de kg ou de L dans une unité (g : 0,001).
create or replace function public._unit_class(p_unit text, out cls text, out factor numeric)
language sql immutable set search_path = '' as $$
  select case when x.k = '' then ''
              when x.k in ('kg', 'kgs', 'kilo', 'kilos', 'kilogramme', 'kilogrammes', 'g', 'gr', 'grs', 'gramme', 'grammes') then 'kg'
              when x.k in ('l', 'lt', 'lts', 'ltr', 'litre', 'litres', 'cl', 'ml') then 'L'
              when x.k in ('piece', 'pieces', 'pce', 'pces', 'pc', 'pcs', 'u', 'un', 'unite', 'unites', 'unit', 'units',
                           'bouteille', 'bouteilles', 'btl', 'btle', 'btlle', 'canette', 'canettes') then 'pièce'
              when x.k ~ '^(paquet|paquets|pqt|paq|carton|cartons|crt|ctn|colis|caisse|caisses|cs|sac|sacs|boite|boites|bte|btes|barquette|barquettes|pack|packs|lot|lots|fardeau|fardeaux|filet|filets|plateau|plateaux|sachet|sachets|seau|seaux|bidon|bidons|bac|bacs|poche|poches|bocal|bocaux|pot|pots|botte|bottes|cagette|cagettes|palette|palettes)$' then 'colis'
              else x.k end,
         case when x.k in ('g', 'gr', 'grs', 'gramme', 'grammes', 'ml') then 0.001
              when x.k = 'cl' then 0.01
              else 1 end
  from (select public._prod_key(coalesce(p_unit, '')) as k) x
$$;

-- « 1,5 » : une quantité à la française, sans zéros inutiles.
create or replace function public._qty_fr(p numeric) returns text
language sql immutable set search_path = '' as $$
  select replace(trim_scale(round(coalesce(p, 0), 3))::text, '.', ',')
$$;

-- Un mot au pluriel s'il y en a plusieurs (paquets, colis, plateaux) ; kg, g, L, cl et ml ne changent pas.
create or replace function public._plural(p_word text, p_n numeric) returns text
language sql immutable set search_path = '' as $$
  select case when coalesce(p_n, 0) <= 1 or lower(p_word) in ('kg', 'g', 'l', 'cl', 'ml') or p_word ~ '[sxz]$' then p_word
              when p_word ~ 'eau$' then p_word || 'x'
              else p_word || 's' end
$$;

-- L'unité du stock pour une ligne (produit suivi, sinon produit de la mercuriale), le contenu d'un colis et le poids d'une pièce.
create or replace function public._delivery_line_target(l public.delivery_lines, out unit text, out pack numeric, out piece_g numeric)
language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(p.unit, ''), nullif(m.unit, '')),
         coalesce(p.pack_size, (select x.pack_size from public.products x where l.product_id is null and x.merc_key = l.merc_key)),
         m.piece_g
  from (select 1) one
  left join public.products p on p.id = l.product_id
  left join public.merc_products m on m.key = coalesce(l.merc_key, p.merc_key)
$$;

-- ---------- Convertir une ligne lue dans l'unité du stock ------------------------------------------
-- g en kg, cl en L ; des colis avec leur contenu (celui retenu pour le produit d'abord, sinon celui écrit sur le bon) ;
-- des colis comptés comme des pièces (« 2 PAQ STEAK » lu 2 pièces) ; kg en pièces et pièces en kg avec le poids d'une
-- pièce. Ce qui ne se convertit pas reste dans l'unité du bon : la ligne est alors à vérifier.
create or replace function public._delivery_line_units(p_line uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  l      public.delivery_lines;
  t      record;
  cl     text;
  fl     numeric;
  cu     text;
  fu     numeric;
  v_size numeric;
  q      numeric;
  pr     numeric;
begin
  select * into l from public.delivery_lines where id = p_line;
  if not found or l.unit_ok or l.skip or l.quantity is null then return; end if;
  select * into t from public._delivery_line_target(l);
  if t.unit is null then return; end if;   -- pas encore de produit (nouveau produit, ou à choisir)
  select c.cls, c.factor into cl, fl from public._unit_class(l.unit) c;
  select c.cls, c.factor into cu, fu from public._unit_class(t.unit) c;
  if cl = '' then cl := cu; fl := fu; end if;   -- pas d'unité écrite : celle du stock
  v_size := coalesce(t.pack, l.pack_size);
  q := l.quantity;
  pr := l.unit_price;
  if cl = cu then
    q := q * fl / fu;
    pr := pr * fu / fl;
    if cu <> 'colis' and l.packs is not null and v_size is not null and v_size <> 1 and abs(q - l.packs) < 0.0005 then
      q := q * v_size;
      pr := pr / v_size;
    end if;
  elsif cl = 'colis' and v_size is not null then
    q := q * v_size;
    pr := pr / v_size;
  elsif cl = 'kg' and cu = 'pièce' and t.piece_g > 0 then
    q := q * fl * 1000 / t.piece_g;
    pr := pr / fl * t.piece_g / 1000;
    if abs(q - round(q)) < 0.15 then q := round(q); end if;
  elsif cl = 'pièce' and cu = 'kg' and t.piece_g > 0 then
    q := q * t.piece_g / 1000 / fu;
    pr := pr * 1000 / t.piece_g * fu;
  else
    return;
  end if;
  update public.delivery_lines set quantity = round(q, 3), unit = left(t.unit, 20), unit_price = round(pr, 4) where id = p_line;
end $$;

-- ---------- Ce qui reste à vérifier sur une ligne (vide : rien) -------------------------------------
create or replace function public._delivery_unit_issue(p_line uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  l   public.delivery_lines;
  t   record;
  cl  text;
  cu  text;
  v_w text;
  v_n numeric;
begin
  select * into l from public.delivery_lines where id = p_line;
  if not found or l.unit_ok or l.skip or coalesce(l.quantity, 0) <= 0 then return ''; end if;
  select * into t from public._delivery_line_target(l);
  cl := (select c.cls from public._unit_class(l.unit) c);
  v_w := coalesce(nullif(lower(btrim(l.pack_name)), ''), case when cl = 'colis' then nullif(lower(btrim(l.unit)), '') end, 'colis');
  v_n := coalesce(l.packs, l.quantity);
  if t.unit is null then
    -- Un nouveau produit entre dans la mercuriale en kg, L ou pièce.
    if not l.new_product or l.product_id is not null or l.merc_key is not null or cl in ('', 'kg', 'L', 'pièce') then return ''; end if;
    if cl = 'colis' then
      return 'Le bon compte ' || public._qty_fr(v_n) || ' ' || public._plural(v_w, v_n) || '. Combien de pièces, de kg ou de litres par ' || v_w || ' ?';
    end if;
    return 'Le bon compte en « ' || l.unit || ' ». Choisis l''unité d''achat (kg, L ou pièce) et indique la quantité.';
  end if;
  cu := (select c.cls from public._unit_class(t.unit) c);
  if cl <> '' and cl <> cu then
    if cl = 'colis' then
      return 'Le bon compte ' || public._qty_fr(v_n) || ' ' || public._plural(v_w, v_n) || '. Combien de ' || public._plural(t.unit, 2) || ' par ' || v_w || ' ?';
    end if;
    return 'Le bon compte en ' || public._plural(l.unit, 2) || ' (' || public._qty_fr(l.quantity) || ' ' || public._plural(l.unit, l.quantity) || '), le stock en ' || public._plural(t.unit, 2)
      || '. Indique la quantité reçue en ' || public._plural(t.unit, 2) || '.';
  end if;
  if cu <> 'colis' and l.packs is not null then
    if coalesce(t.pack, l.pack_size) is null and abs(l.quantity - l.packs) < 0.0005 then
      return 'Le bon compte ' || public._qty_fr(l.packs) || ' ' || public._plural(v_w, l.packs) || '. Combien de ' || public._plural(t.unit, 2) || ' par ' || v_w || ' ?';
    end if;
    if t.pack is not null and t.pack <> 1 and l.pack_size is not null and abs(l.pack_size - t.pack) >= 0.0005 then
      return 'Le bon dit ' || public._qty_fr(l.pack_size) || ' ' || public._plural(t.unit, l.pack_size) || ' par ' || v_w
        || ', d''habitude ' || public._qty_fr(t.pack) || '. Vérifie la quantité.';
    end if;
  end if;
  return '';
end $$;

-- Toutes les lignes à vérifier d'une réception, en une phrase (vide : rien).
create or replace function public._delivery_units_check(p_id uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce('Unité à vérifier. ' || string_agg(x.pname || ' : ' || lower(left(x.issue, 1)) || substr(x.issue, 2), ' ' order by x.position), '')
  from (select l.position, coalesce(p.name, m.name, nullif(btrim(l.new_name), ''), nullif(btrim(l.label), ''), 'Produit') as pname,
               public._delivery_unit_issue(l.id) as issue
        from public.delivery_lines l
        left join public.products p on p.id = l.product_id
        left join public.merc_products m on m.key = l.merc_key
        where l.delivery_id = p_id and not l.skip and coalesce(l.quantity, 0) > 0) x
  where x.issue <> ''
$$;

-- ---------- La lecture : le nombre de colis, leur nom et leur contenu ---------------------------------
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
        "required": ["label", "product", "quantity", "unit", "unit_price", "lot", "use_by", "new_name", "category", "piece_g", "packs", "pack_name", "pack_size"],
        "properties": {
          "label": {"type": "string", "description": "Désignation telle qu''écrite sur le bon"},
          "product": {"type": "string", "description": "Nom exact du produit de référence correspondant, copié de la liste ; vide si aucun ne correspond"},
          "quantity": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Quantité livrée dans l''unité d''achat du produit de référence (nouveau produit : kg, L ou pièce), convertie avec le contenu d''un colis s''il est écrit sur le bon ou donné dans la liste ; sinon la quantité écrite sur le bon"},
          "unit": {"type": "string", "description": "Unité de cette quantité : celle du produit de référence (kg, L ou pièce) ; sinon l''unité écrite sur le bon (paquet, carton…)"},
          "unit_price": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Prix unitaire HT pour cette unité, null s''il n''est pas écrit"},
          "lot": {"type": "string", "description": "Numéro de lot s''il est écrit, vide sinon"},
          "use_by": {"type": "string", "description": "Date limite (DLC ou DDM) au format AAAA-MM-JJ, vide sinon"},
          "new_name": {"type": "string", "description": "Marchandise absente de la liste : son nom, court et clair, écrit comme ceux de la liste ; vide sinon"},
          "category": {"type": "string", "description": "Marchandise absente de la liste : sa catégorie, copiée de la liste des catégories ; vide sinon"},
          "piece_g": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Marchandise absente de la liste, vendue à la pièce : poids d''une pièce en grammes s''il est écrit ; null sinon"},
          "packs": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Nombre de colis (paquets, cartons, sacs, caisses…) écrit sur le bon pour cette ligne ; null si le bon compte directement en kg, L ou pièces"},
          "pack_name": {"type": "string", "description": "Nom de ce colis au singulier (paquet, carton, sac…) ; vide si packs est null"},
          "pack_size": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Contenu d''un colis dans l''unité d''achat (4 pour un paquet de 4 steaks vendus à la pièce, 5 pour un colis de 5 kg vendu au kg), seulement s''il est écrit sur le bon ; null sinon"}}}}}}'::jsonb
$$;

create or replace function public._delivery_prompt(p_supplier text) returns text
language sql stable security definer set search_path = '' as $$
  select 'Tu lis la photo d''un bon de livraison (ou d''une facture) reçu par la Nuba, un restaurant-bar de Toulouse. '
    || 'Relève chaque ligne de produit livré. Pour chacune, choisis le produit de référence correspondant dans la liste ci-dessous '
    || '(copie son nom exactement) ou laisse « product » vide si aucun ne correspond vraiment. '
    || 'Convertis la quantité dans l''unité d''achat du produit de référence quand le contenu d''un colis est écrit sur le bon, ou donné '
    || 'dans la liste (« colis : carton de 6 L ») : par exemple 2 colis de 5 kg font 10 kg, un carton de 24 bouteilles fait 24 pièces, '
    || 'un bidon de 5 L fait 5 L, 2 paquets de 4 steaks font 8 pièces. Le prix unitaire HT suit la même unité. '
    || 'Si le contenu d''un colis n''est écrit nulle part, ne le devine pas : garde la quantité et l''unité du bon (par exemple 2 et « paquet »). '
    || 'Pour chaque ligne, « packs » est le nombre de colis (paquets, cartons, sacs…) écrit sur le bon, « pack_name » leur nom au singulier, '
    || 'et « pack_size » le contenu d''un colis dans l''unité d''achat, seulement s''il est écrit sur le bon. '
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
                   || case when m.label <> '' and public._prod_key(m.label) <> m.key then ' | aussi appelé : ' || m.label else '' end
                   || case when p.pack_size is not null then ' | colis : ' || coalesce(nullif(p.pack_name, ''), 'colis') || ' de '
                             || public._qty_fr(p.pack_size) || ' ' || public._plural(coalesce(nullif(p.unit, ''), m.unit), p.pack_size) else '' end, E'\n' order by m.position)
                 from public.merc_products m left join public.products p on p.merc_key = m.key), '(liste vide)')
    || E'\n\nCatégories : '
    || coalesce((select string_agg(c, ' ; ' order by c) from (select distinct m.category as c from public.merc_products m where m.category <> '') x), '(aucune)')
$$;

-- Ce que Claude a lu, appliqué à la réception (comme en 0042), avec les colis ; chaque ligne passe dans l'unité du stock.
-- Une ligne à vérifier empêche la réception de se valider toute seule.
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
  v_packs numeric;
  v_psize numeric;
  v_pname text;
  v_check text;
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
  update public.delivery_lines set quantity = null, lot = '', use_by = null,
      unit = coalesce((select nullif(p.unit, '') from public.products p where p.id = product_id), unit),
      packs = null, pack_name = '', pack_size = null, unit_ok = false
    where delivery_id = p_id and source = 'order';
  select coalesce(max(position), 0) into n from public.delivery_lines where delivery_id = p_id;
  for l in select value from jsonb_array_elements(coalesce(p_result -> 'lines', '[]')) loop
    v_key := public._prod_key(public._mtext(l -> 'product', 120));
    v_lab := public._prod_key(public._mtext(l -> 'label', 120));
    v_new := btrim(regexp_replace(public._mtext(l -> 'new_name', 120), '\s+', ' ', 'g'));
    v_cat := public._mtext(l -> 'category', 60);
    v_packs := round(public._mnum(l -> 'packs'), 3);
    v_psize := round(public._mnum(l -> 'pack_size'), 3);
    if v_packs is not null and (v_packs <= 0 or v_packs > 100000) then v_packs := null; end if;
    if v_psize is not null and (v_psize <= 0 or v_psize > 100000) then v_psize := null; end if;
    v_pname := case when v_packs is not null then lower(public._mtext(l -> 'pack_name', 30)) else '' end;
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
          unit = coalesce(nullif(public._mtext(l -> 'unit', 20), ''), unit),
          unit_price = coalesce(round(public._mnum(l -> 'unit_price'), 4), unit_price),
          lot = public._mtext(l -> 'lot', 60), use_by = public._mdate(l -> 'use_by'),
          label = coalesce(nullif(public._mtext(l -> 'label', 160), ''), label),
          packs = v_packs, pack_name = v_pname, pack_size = v_psize
        where id = v_line;
    else
      n := n + 1;
      insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, lot, use_by, source,
                                         new_name, new_category, new_piece_g, new_product, packs, pack_name, pack_size)
        values (p_id, n, public._mtext(l -> 'label', 160), v_prod, case when v_prod is null then v_mk end,
                round(public._mnum(l -> 'quantity'), 3), public._mtext(l -> 'unit', 20), round(public._mnum(l -> 'unit_price'), 4),
                public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), 'scan',
                case when v_prod is null and v_mk is null then v_new else '' end,
                case when v_prod is null and v_mk is null then v_cat else '' end,
                case when v_prod is null and v_mk is null then round(public._mnum(l -> 'piece_g'), 1) end,
                -- Une marchandise (pas des frais de transport, sauf un emballage acheté comme tel) sans produit connu.
                v_prod is null and v_mk is null and public._prod_key(v_new) <> ''
                  and not (public._delivery_fee(v_new) and public._prod_key(v_cat) !~ 'emballage'),
                v_packs, v_pname, v_psize)
        returning id into v_line;
    end if;
    perform public._delivery_line_units(v_line);
  end loop;

  -- Une unité qui ne colle pas : personne ne valide à l'aveugle, la réception attend qu'on vérifie.
  v_check := public._delivery_units_check(p_id);
  if v_check <> '' then
    update public.deliveries set auto_after = null, auto_error = left(v_check, 300) where id = p_id and status = 'draft' and not auto_off;
  end if;
end $$;

-- Une réception, avec ses lignes (et ce qu'il faut y vérifier), le nombre de pages et les secondes avant la validation automatique.
create or replace function public._delivery_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select to_jsonb(d) - 'scan_request'
    || jsonb_build_object(
      'pages', (select count(*) from public.delivery_photos ph where ph.delivery_id = d.id),
      'received_by_name', (select first_name from public.profiles where id = d.received_by),
      'auto_in', case when d.status = 'draft' and not d.auto_off and d.auto_after is not null
                      then greatest(0, ceil(extract(epoch from d.auto_after - now())))::int end,
      'lines', coalesce((select jsonb_agg(to_jsonb(l) || jsonb_build_object(
          'product_name', p.name, 'product_unit', p.unit, 'merc_name', m.name, 'merc_unit', m.unit,
          'product_pack', coalesce(p.pack_size, mp.pack_size), 'product_pack_name', coalesce(p.pack_name, mp.pack_name),
          'unit_issue', case when d.status = 'draft' then public._delivery_unit_issue(l.id) else '' end)
          order by l.position, l.label)
        from public.delivery_lines l
        left join public.products p on p.id = l.product_id
        left join public.merc_products m on m.key = l.merc_key
        left join public.products mp on l.product_id is null and mp.merc_key = l.merc_key
        where l.delivery_id = d.id), '[]'::jsonb))
  from public.deliveries d where d.id = p_id
$$;

-- ---------- Valider : les unités d'abord, et le contenu des colis retenu -------------------------------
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
  v_check text;
  n_gap  int;
  n_new  int;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status <> 'draft' then raise exception 'Cette livraison est déjà réceptionnée.' using errcode = 'P0001'; end if;
  if p_ok is not true and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'Décris le problème constaté à la réception.' using errcode = 'P0001';
  end if;
  -- Une quantité dont l'unité n'est pas celle du stock fausserait le stock : une personne doit l'indiquer.
  v_check := public._delivery_units_check(p_id);
  if v_check <> '' then
    raise exception '%', v_check || case when p_auto then '' else ' Touche « Vérifier » sur la ligne pour indiquer la quantité reçue.' end
      using errcode = 'P0001';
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
    -- Le contenu d'un colis, écrit sur le bon ou donné par la personne, est retenu pour la prochaine fois
    -- (s'il colle avec la quantité : colis × contenu). Celui d'un produit déjà connu ne change que vérifié.
    if l.pack_size > 0 and l.packs > 0 and abs(l.packs * l.pack_size - l.quantity) <= greatest(0.001, l.quantity * 0.01)
       and (select c.cls from public._unit_class(p.unit) c) <> 'colis'
       and (p.pack_size is null or (l.unit_ok and p.pack_size <> l.pack_size)) then
      update public.products set pack_size = l.pack_size, pack_name = left(coalesce(nullif(lower(btrim(l.pack_name)), ''), 'colis'), 30)
        where id = v_prod;
    end if;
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

-- ---------- Les lignes vérifiées à la main : en plus, les colis et la quantité vérifiée -------------------
create or replace function public.delivery_save(p_id uuid, p_lines jsonb, p_meta jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  l  jsonb;
  n  int := 0;
  v_packs numeric;
  v_psize numeric;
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
    v_packs := round(public._mnum(l -> 'packs'), 3);
    v_psize := round(public._mnum(l -> 'pack_size'), 3);
    if v_packs is not null and (v_packs <= 0 or v_packs > 100000) then v_packs := null; end if;
    if v_psize is not null and (v_psize <= 0 or v_psize > 100000) then v_psize := null; end if;
    insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, lot, use_by, ordered, skip, source,
                                       new_name, new_category, new_piece_g, new_product, packs, pack_name, pack_size, unit_ok)
      values (p_id, n, public._mtext(l -> 'label', 160),
              (select id from public.products where id = case when (l ->> 'product_id') ~ '^[0-9a-f-]{36}$' then (l ->> 'product_id')::uuid end),
              (select key from public.merc_products where key = l ->> 'merc_key'),
              round(public._mnum(l -> 'quantity'), 3), public._mtext(l -> 'unit', 20), round(public._mnum(l -> 'unit_price'), 4),
              public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), round(public._mnum(l -> 'ordered'), 2),
              coalesce((l ->> 'skip')::boolean, false),
              case when l ->> 'source' in ('scan', 'order', 'manual') then l ->> 'source' else 'manual' end,
              btrim(public._mtext(l -> 'new_name', 120)), public._mtext(l -> 'new_category', 60),
              round(public._mnum(l -> 'new_piece_g'), 1), coalesce((l ->> 'new_product')::boolean, false),
              v_packs, case when v_packs is not null then lower(public._mtext(l -> 'pack_name', 30)) else '' end, v_psize,
              coalesce((l ->> 'unit_ok')::boolean, false));
  end loop;
  -- Une ligne reliée à un produit n'est plus un nouveau produit.
  update public.delivery_lines set new_product = false
    where delivery_id = p_id and new_product and (product_id is not null or merc_key is not null or skip);
  return public._delivery_json(p_id);
end $$;

-- ---------- Stocks : corriger le contenu d'un colis ----------------------------------------------
-- p_size vide : plus de contenu retenu (la prochaine fois, le bon ou une personne le redonne).
create or replace function public.set_product_pack(p_product uuid, p_size numeric, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  if p_size is not null and (p_size <= 0 or p_size > 100000) then
    raise exception 'Vérifie le contenu du colis.' using errcode = 'P0001';
  end if;
  update public.products set pack_size = round(p_size, 3),
      pack_name = case when p_size is null then '' else left(coalesce(nullif(lower(btrim(p_name)), ''), 'colis'), 30) end
    where id = p_product;
  if not found then raise exception 'Produit introuvable.' using errcode = 'P0001'; end if;
end $$;

-- ---------- Droits ------------------------------------------------------------------------------
revoke all on function public._unit_class(text), public._qty_fr(numeric), public._plural(text, numeric),
  public._delivery_line_target(public.delivery_lines), public._delivery_line_units(uuid), public._delivery_unit_issue(uuid),
  public._delivery_units_check(uuid), public.set_product_pack(uuid, numeric, text)
  from public, anon, authenticated;
-- Le contenu des colis se corrige avec un compte (gérant, ou responsable des stocks) ; jamais par code PIN.
grant execute on function public.set_product_pack(uuid, numeric, text) to authenticated;

commit;
