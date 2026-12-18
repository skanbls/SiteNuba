-- Nuba Gestion · 0044 : un stock juste. Les unités des réceptions réparées, des contrôles à la lecture des bons,
-- le dernier prix payé, les produits reliés une fois pour toutes, l'inventaire en bouteilles. À exécuter après la 0043.
-- Se relance sans risque.
--
-- Constat du gérant : « l'application m'affiche un stock de plus de 400 000 euros, ce qui est faux » ; « il y a des
-- annonces d'écart fausses, comme pour les frites : le prix est toujours de 1,25 € le kg ».
-- - Réceptions passées : une ligne entrée dans une autre unité que celle du stock (2 500 g entrés comme 2 500 kg,
--   3 cartons comme 3 kg…) est convertie (_line_convert) et le stock corrigé de la différence (_stock_repair), sauf si un
--   inventaire a eu lieu depuis (il a déjà remis le compte juste). Ce qui ne se convertit pas reste à vérifier.
--   Tout est noté dans stock_repairs ; stock_check (can('stocks')) le montre avec la valeur du stock, produit par
--   produit, et les quantités qui paraissent fausses ; stock_correct les corrige.
-- - Lecture d'un bon : en plus des unités (0043), une ligne ne se valide pas toute seule si quantité × prix ne fait pas
--   le montant de la ligne écrit sur le bon (line_total), si le prix lu est très loin du prix habituel (× 2,5), ou si la
--   quantité dépasse de très loin ce qui a déjà été reçu (× 10). Le prix d'une ligne sans prix unitaire vient de son montant.
-- - Prix de référence (_price_ref) : le dernier prix payé (bon validé, 180 jours), sinon la mercuriale (la plus récente
--   des deux si la mercuriale a une date de facture). Les écarts de prix comparent à lui ; la valeur du stock aussi
--   (products.last_price, oublié quand la mercuriale a une facture plus récente).
-- - Produits reliés : la désignation d'un fournisseur reste reliée au produit validé la dernière fois (delivery_aliases),
--   et passe avant le choix de la lecture ; une correction après coup (delivery_fix_line) la change.
-- - Contenant (products.unit_size, unit_name) : 1 bouteille = 0,7 L, 1 fût = 30 L. Deviné pour les produits en litres
--   d'après le nom ou la source du prix de la mercuriale (unit_size_guess), corrigé dans Stocks (set_product_unit_size).
--   Il sert à compter l'inventaire en bouteilles et à convertir les bouteilles d'un bon.

begin;

do $$
begin
  if to_regprocedure('public._delivery_line_units(uuid)') is null or to_regprocedure('public.set_product_pack(uuid, numeric, text)') is null then
    raise exception 'Il manque la mise à jour 0043 (colis et unités). Exécute-la d''abord, puis relance celle-ci (0044).';
  end if;
end $$;

-- ---------- Colonnes et tables -------------------------------------------------------------------
alter table public.products add column if not exists last_price numeric(12, 4);           -- dernier prix payé (unité du stock)
alter table public.products add column if not exists last_price_at date;
alter table public.products add column if not exists unit_size numeric(12, 3);            -- contenant : 0,7 (L) pour une bouteille de 70 cl
alter table public.products add column if not exists unit_name text not null default '';  -- bouteille, fût, BIB…
alter table public.products add column if not exists unit_size_guess boolean not null default false;
do $$ begin
  alter table public.products add constraint products_unit_size_check check (unit_size is null or unit_size > 0);
exception when duplicate_object then null;
end $$;
alter table public.delivery_lines add column if not exists line_total numeric(12, 2);      -- montant HT de la ligne écrit sur le bon

-- La désignation d'un fournisseur et le produit validé pour elle la dernière fois.
create table if not exists public.delivery_aliases (
  supplier_key text not null,
  label_key    text not null,
  product_id   uuid not null references public.products (id) on delete cascade,
  uses         int not null default 1,
  updated_at   timestamptz not null default now(),
  primary key (supplier_key, label_key)
);
alter table public.delivery_aliases enable row level security;
revoke all on public.delivery_aliases from anon, authenticated;

-- Les lignes de réception passées, converties dans l'unité du stock (done), ou à vérifier (pas converties).
create table if not exists public.stock_repairs (
  line_id     uuid primary key references public.delivery_lines (id) on delete cascade,
  delivery_id uuid references public.deliveries (id) on delete cascade,
  product_id  uuid references public.products (id) on delete cascade,
  before_qty  numeric(12, 3),
  before_unit text not null default '',
  after_qty   numeric(12, 3),
  after_unit  text not null default '',
  moved       numeric(12, 3) not null default 0,   -- ce qui a été retiré (ou ajouté) au stock
  done        boolean not null default true,
  at          timestamptz not null default now()
);
alter table public.stock_repairs enable row level security;
revoke all on public.stock_repairs from anon, authenticated;
grant select on public.stock_repairs to authenticated;
drop policy if exists "corrections de stock: stocks" on public.stock_repairs;
create policy "corrections de stock: stocks" on public.stock_repairs
  for select to authenticated using ((select public.can('stocks')));

-- ---------- Contenant d'un produit en litres -----------------------------------------------------------
-- « Pago orange 20 cl » : bouteille de 0,2 L ; « fût 30 L » dans la source du prix : fût de 30 L. Le nom d'abord,
-- puis la source du prix de la mercuriale. Rien si aucune contenance n'est écrite.
create or replace function public._unit_size_guess(p_name text, p_source text, out size numeric, out word text)
language plpgsql immutable set search_path = '' as $$
declare
  t text;
  m text[];
  v numeric;
begin
  foreach t in array array[lower(coalesce(p_name, '')), lower(coalesce(p_source, ''))] loop
    m := regexp_match(t, '(\d+(?:[.,]\d+)?)\s*(cl|ml|l|litres?)(?![a-z])');
    continue when m is null;
    v := replace(m[1], ',', '.')::numeric * case m[2] when 'cl' then 0.01 when 'ml' then 0.001 else 1 end;
    continue when v <= 0 or v > 1000;
    size := round(v, 3);
    word := case when t ~ '\mf[uû]ts?\M' then 'fût' when t ~ '\mbib\M' then 'BIB' when t ~ '\mbombes?\M' then 'bombe'
                 when t ~ '\mbidons?\M' then 'bidon' when t ~ '\mcanettes?\M' then 'canette' when t ~ '\mbriques?\M' then 'brique'
                 else 'bouteille' end;
    return;
  end loop;
end $$;

-- Un produit suivi reprend ce que dit la mercuriale (comme en 0029) ; en plus, son contenant deviné s'il est en litres,
-- et le dernier prix payé oublié quand la mercuriale a une facture plus récente.
create or replace function public._product_from_merc(p_product uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  m public.merc_products;
  v_price numeric;
  v_date date;
  v_src text;
  v_sup uuid;
  g record;
begin
  select mp.* into m from public.merc_products mp join public.products p on p.merc_key = mp.key where p.id = p_product;
  if not found then return; end if;
  select price_ht, invoice_date, source into v_price, v_date, v_src from public.merc_product_prices where key = m.key;
  v_sup := public._supplier_by_name(m.supplier);
  update public.products set
      name = left(m.name, 80), category = coalesce(nullif(m.category, ''), category), unit = coalesce(nullif(m.unit, ''), unit),
      unit_price = case when v_price is not null and v_price >= 0 then round(v_price, 2) else unit_price end,
      supplier_id = coalesce(v_sup, supplier_id),
      last_price = case when v_date is not null and last_price_at is not null and v_date > last_price_at then null else last_price end,
      last_price_at = case when v_date is not null and last_price_at is not null and v_date > last_price_at then null else last_price_at end
    where id = p_product;
  if (select c.cls from public._unit_class(coalesce(nullif(m.unit, ''), '')) c) = 'L' then
    select * into g from public._unit_size_guess(m.name, v_src);
    update public.products set unit_size = g.size, unit_name = g.word, unit_size_guess = true
      where id = p_product and g.size is not null and (unit_size is null or (unit_size_guess and (unit_size <> g.size or unit_name <> g.word)));
  end if;
end $$;

-- Stocks : le contenant d'un produit (« bouteille » de 0,7 L). p_size vide : plus de contenant.
create or replace function public.set_product_unit_size(p_product uuid, p_size numeric, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  if p_size is not null and (p_size <= 0 or p_size > 100000) then
    raise exception 'Vérifie la contenance.' using errcode = 'P0001';
  end if;
  update public.products set unit_size = round(p_size, 3), unit_size_guess = false,
      unit_name = case when p_size is null then '' else left(coalesce(nullif(btrim(p_name), ''), 'bouteille'), 30) end
    where id = p_product;
  if not found then raise exception 'Produit introuvable.' using errcode = 'P0001'; end if;
  perform public._stock_repair(p_product);
end $$;

-- ---------- Convertir une ligne dans l'unité du stock -------------------------------------------------------
-- Comme en 0043 (g en kg, cl en L, colis, colis lus comme des pièces, kg ↔ pièces par le poids d'une pièce), et en plus
-- avec le contenant du produit : 6 bouteilles de Baileys (0,7 L) font 4,2 L, 2 fûts (30 L) font 60 L.
-- ok = false : ça ne se convertit pas, la ligne garde l'unité du bon.
create or replace function public._line_convert(l public.delivery_lines, out ok boolean, out qty numeric, out price numeric, out unit text)
language plpgsql stable security definer set search_path = '' as $$
declare
  t      record;
  cl     text;
  fl     numeric;
  cu     text;
  fu     numeric;
  v_size numeric;
  v_us   numeric;
  v_un   text;
  q      numeric;
  pr     numeric;
  k      text;
begin
  ok := false; qty := l.quantity; price := l.unit_price; unit := l.unit;
  if l.quantity is null then return; end if;
  select * into t from public._delivery_line_target(l);
  if t.unit is null then return; end if;
  select p.unit_size, p.unit_name into v_us, v_un from public.products p
    where p.id = l.product_id or (l.product_id is null and l.merc_key is not null and p.merc_key = l.merc_key)
    order by p.id = l.product_id desc nulls last limit 1;
  select c.cls, c.factor into cl, fl from public._unit_class(l.unit) c;
  select c.cls, c.factor into cu, fu from public._unit_class(t.unit) c;
  if cl = '' then cl := cu; fl := fu; end if;
  k := public._prod_key(coalesce(l.unit, ''));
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
  elsif v_us > 0 and cu in ('kg', 'L') and k <> '' and (k = public._prod_key(v_un) or k = public._prod_key(v_un) || 's'
        or (cl = 'pièce' and coalesce(t.piece_g, 0) <= 0)) then
    q := q * v_us;
    pr := pr / v_us;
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
  ok := true;
  qty := round(q, 3);
  price := round(pr, 4);
  unit := left(t.unit, 20);
end $$;

create or replace function public._delivery_line_units(p_line uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  l public.delivery_lines;
  c record;
begin
  select * into l from public.delivery_lines where id = p_line;
  if not found or l.unit_ok or l.skip or l.quantity is null then return; end if;
  select * into c from public._line_convert(l);
  if c.ok and (c.qty is distinct from l.quantity or c.unit is distinct from l.unit or c.price is distinct from l.unit_price) then
    update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price where id = p_line;
  end if;
end $$;

-- ---------- Le prix de référence d'un produit ---------------------------------------------------------
-- Le dernier prix payé (bon validé dans les 180 jours, dans l'unité du stock, avant p_before, sans la réception
-- p_skip), ou la mercuriale si sa facture est plus récente ; sinon le prix de la fiche (produit hors mercuriale).
create or replace function public._price_ref(p_product uuid, p_merc_key text, p_before timestamptz, p_skip uuid,
  out price numeric, out src text, out at date)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_unit text;
  v_mk   text;
  v_up   numeric;
  b_p    numeric;
  b_at   date;
  m_p    numeric;
  m_at   date;
begin
  select p.unit, p.merc_key, p.unit_price into v_unit, v_mk, v_up from public.products p where p.id = p_product;
  v_mk := coalesce(v_mk, p_merc_key);
  if p_product is not null then
    select x.unit_price, coalesce(y.bl_date, (y.received_at at time zone 'Europe/Paris')::date) into b_p, b_at
      from public.delivery_lines x join public.deliveries y on y.id = x.delivery_id
      where x.product_id = p_product and y.status = 'done' and y.id is distinct from p_skip and not x.skip
        and x.unit_price > 0 and x.quantity > 0 and public._prod_key(coalesce(x.unit, '')) = public._prod_key(coalesce(v_unit, ''))
        and y.received_at < coalesce(p_before, now()) and y.received_at > coalesce(p_before, now()) - interval '180 days'
      order by y.received_at desc, x.position desc limit 1;
  end if;
  if v_mk is not null then
    select pp.price_ht, pp.invoice_date into m_p, m_at from public.merc_product_prices pp where pp.key = v_mk and pp.price_ht > 0;
  end if;
  if b_p is not null and not (m_p is not null and m_at is not null and m_at > b_at) then
    price := b_p; src := 'bon'; at := b_at;
  elsif m_p is not null then
    price := m_p; src := 'mercuriale'; at := m_at;
  elsif v_up > 0 then
    price := v_up; src := 'fiche';
  end if;
end $$;

-- ---------- Ce qui reste à vérifier sur une ligne (vide : rien) -------------------------------------------
-- Les unités, comme en 0043 ; puis, une fois la ligne dans l'unité du stock : le montant de la ligne, le prix habituel
-- et la quantité habituelle. Une ligne vérifiée par une personne (unit_ok) passe.
create or replace function public._delivery_unit_issue(p_line uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  l     public.delivery_lines;
  t     record;
  r     record;
  cl    text;
  cu    text;
  v_w   text;
  v_n   numeric;
  v_prod uuid;
  v_r   numeric;
  v_max numeric;
  v_many text;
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
  v_many := public._plural(t.unit, 2);
  if cl <> '' and cl <> cu then
    if (select c.ok from public._line_convert(l) c) then return ''; end if;   -- se convertit : rien à demander
    if cl = 'colis' then
      return 'Le bon compte ' || public._qty_fr(v_n) || ' ' || public._plural(v_w, v_n) || '. Combien de ' || v_many || ' par ' || v_w || ' ?';
    end if;
    return 'Le bon compte en ' || public._plural(l.unit, 2) || ' (' || public._qty_fr(l.quantity) || ' ' || public._plural(l.unit, l.quantity) || '), le stock en ' || v_many
      || '. Indique la quantité reçue en ' || v_many || '.';
  end if;
  if cu <> 'colis' and l.packs is not null then
    if coalesce(t.pack, l.pack_size) is null and abs(l.quantity - l.packs) < 0.0005 then
      return 'Le bon compte ' || public._qty_fr(l.packs) || ' ' || public._plural(v_w, l.packs) || '. Combien de ' || v_many || ' par ' || v_w || ' ?';
    end if;
    if t.pack is not null and t.pack <> 1 and l.pack_size is not null and abs(l.pack_size - t.pack) >= 0.0005 then
      return 'Le bon dit ' || public._qty_fr(l.pack_size) || ' ' || public._plural(t.unit, l.pack_size) || ' par ' || v_w
        || ', d''habitude ' || public._qty_fr(t.pack) || '. Vérifie la quantité.';
    end if;
  end if;

  -- La ligne est dans l'unité du stock : ses chiffres tiennent-ils debout ?
  v_prod := coalesce(l.product_id, (select x.id from public.products x where x.merc_key = l.merc_key));
  if l.line_total > 0 and l.unit_price > 0 then
    v_r := l.quantity * l.unit_price / l.line_total;
    if v_r > 1.5 or v_r < 0.67 then
      return 'Quantité × prix = ' || public._eur(l.quantity * l.unit_price) || ', le bon dit ' || public._eur(l.line_total)
        || ' pour cette ligne. Indique la quantité reçue en ' || v_many || '.';
    end if;
  end if;
  select * into r from public._price_ref(v_prod, l.merc_key, now(), l.delivery_id);
  if l.unit_price > 0 and r.price > 0 and (l.unit_price > r.price * 2.5 or l.unit_price < r.price * 0.4) then
    return 'Prix lu : ' || public._eur(l.unit_price) || ' / ' || t.unit || ', d''habitude ' || public._eur(r.price) || ' / ' || t.unit
      || '. Indique la quantité reçue en ' || v_many || '.';
  end if;
  if v_prod is not null then
    select max(x.quantity) into v_max from public.delivery_lines x join public.deliveries y on y.id = x.delivery_id
      where x.product_id = v_prod and y.status = 'done' and y.id <> l.delivery_id and not x.skip
        and public._prod_key(coalesce(x.unit, '')) = public._prod_key(t.unit) and y.received_at > now() - interval '180 days';
    if v_max > 0 and l.quantity > v_max * 10
       and (case when coalesce(l.unit_price, r.price, 0) > 0 then l.quantity * coalesce(nullif(l.unit_price, 0), r.price) >= 100 else l.quantity >= 50 end) then
      return 'Quantité inhabituelle : ' || public._qty_fr(l.quantity) || ' ' || public._plural(t.unit, l.quantity) || ' (au plus '
        || public._qty_fr(v_max) || ' reçus d''un coup jusqu''ici). Indique la quantité reçue en ' || v_many || '.';
    end if;
  end if;
  return '';
end $$;

-- ---------- La lecture : le montant de chaque ligne, et un choix de produit plus strict -----------------------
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
        "required": ["label", "product", "quantity", "unit", "unit_price", "line_total", "lot", "use_by", "new_name", "category", "piece_g", "packs", "pack_name", "pack_size"],
        "properties": {
          "label": {"type": "string", "description": "Désignation telle qu''écrite sur le bon"},
          "product": {"type": "string", "description": "Nom exact du produit de référence correspondant, copié de la liste ; vide si aucun n''est exactement ce produit"},
          "quantity": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Quantité livrée dans l''unité d''achat du produit de référence (nouveau produit : kg, L ou pièce), convertie avec le contenu d''un colis s''il est écrit sur le bon ou donné dans la liste ; sinon la quantité écrite sur le bon"},
          "unit": {"type": "string", "description": "Unité de cette quantité : celle du produit de référence (kg, L ou pièce) ; sinon l''unité écrite sur le bon (paquet, carton…)"},
          "unit_price": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Prix HT d''une unité de cette quantité (montant de la ligne divisé par la quantité), null s''il n''est pas écrit"},
          "line_total": {"anyOf": [{"type": "number"}, {"type": "null"}], "description": "Montant HT de la ligne tel qu''écrit sur le bon, null s''il n''est pas écrit"},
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
    || '(copie son nom exactement) ou laisse « product » vide si aucun ne correspond vraiment. Ne relie une ligne qu''à un produit '
    || 'qui est bien le même : même produit, même forme (frais, surgelé, cuit, en conserve) et même format quand le nom en donne un '
    || '(par exemple des légumes surgelés ne sont pas des légumes frais, un filet de poulet n''est pas un poulet entier, '
    || 'une bouteille de 33 cl n''est pas une bouteille de 50 cl). Dans le doute, laisse « product » vide. '
    || 'Convertis la quantité dans l''unité d''achat du produit de référence quand le contenu d''un colis est écrit sur le bon, ou donné '
    || 'dans la liste (« colis : carton de 6 L ») : par exemple 2 colis de 5 kg font 10 kg, un carton de 24 bouteilles fait 24 pièces, '
    || 'un bidon de 5 L fait 5 L, 2 paquets de 4 steaks font 8 pièces, 500 g font 0,5 kg. Le prix unitaire HT suit la même unité : '
    || 'c''est le montant de la ligne divisé par la quantité. Recopie aussi ce montant dans « line_total ». '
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
                             || public._qty_fr(p.pack_size) || ' ' || public._plural(coalesce(nullif(p.unit, ''), m.unit), p.pack_size) else '' end
                   || case when p.unit_size is not null and not p.unit_size_guess then ' | ' || coalesce(nullif(p.unit_name, ''), 'bouteille') || ' de '
                             || public._qty_fr(p.unit_size) || ' ' || coalesce(nullif(p.unit, ''), m.unit) else '' end, E'\n' order by m.position)
                 from public.merc_products m left join public.products p on p.merc_key = m.key), '(liste vide)')
    || E'\n\nCatégories : '
    || coalesce((select string_agg(c, ' ; ' order by c) from (select distinct m.category as c from public.merc_products m where m.category <> '') x), '(aucune)')
$$;

-- La clé d'un fournisseur pour retenir ses désignations : sa fiche, sinon son nom ; vide si inconnu.
create or replace function public._delivery_supplier_key(p_id uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select case when d.supplier_id is not null then d.supplier_id::text
                               when public._prod_key(d.supplier_name) <> '' then 'nom:' || public._prod_key(d.supplier_name) else '' end
                   from public.deliveries d where d.id = p_id), '')
$$;

-- Retenir (ou oublier, p_product vide) le produit d'une désignation de ce fournisseur.
create or replace function public._delivery_alias_learn(p_id uuid, p_label text, p_product uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_s text := public._delivery_supplier_key(p_id);
  v_l text := public._prod_key(p_label);
begin
  if v_s = '' or v_l = '' or public._delivery_fee(p_label) then return; end if;
  if p_product is null then
    delete from public.delivery_aliases where supplier_key = v_s and label_key = v_l;
    return;
  end if;
  insert into public.delivery_aliases (supplier_key, label_key, product_id) values (v_s, v_l, p_product)
    on conflict (supplier_key, label_key) do update
      set uses = case when public.delivery_aliases.product_id = excluded.product_id then public.delivery_aliases.uses + 1 else 1 end,
          product_id = excluded.product_id, updated_at = now();
end $$;

-- Ce que Claude a lu, appliqué à la réception (comme en 0043), avec le montant de chaque ligne ; une désignation déjà
-- validée pour ce fournisseur garde son produit.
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
  v_qty  numeric;
  v_price numeric;
  v_total numeric;
  v_alias uuid;
  v_skey text;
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
  v_skey := public._delivery_supplier_key(p_id);

  -- Une nouvelle lecture remplace la précédente ; les lignes attendues gardent leur place.
  delete from public.delivery_lines where delivery_id = p_id and source = 'scan';
  update public.delivery_lines set quantity = null, lot = '', use_by = null, line_total = null,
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
    v_qty := round(public._mnum(l -> 'quantity'), 3);
    v_total := round(public._mnum(l -> 'line_total'), 2);
    if v_total is not null and (v_total <= 0 or v_total > 1000000) then v_total := null; end if;
    v_price := round(public._mnum(l -> 'unit_price'), 4);
    -- Pas de prix unitaire écrit : celui du montant de la ligne.
    if v_price is null and v_total is not null and v_qty > 0 then v_price := round(v_total / v_qty, 4); end if;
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
    -- Cette désignation a déjà été validée chez ce fournisseur : son produit passe avant le choix de la lecture.
    v_alias := null;
    if v_skey <> '' and v_lab <> '' then
      select a.product_id into v_alias from public.delivery_aliases a join public.products p on p.id = a.product_id and p.active
        where a.supplier_key = v_skey and a.label_key = v_lab;
      if v_alias is not null then v_prod := v_alias; v_mk := null; end if;
    end if;
    -- Une ligne attendue (commande) pour ce produit : elle reçoit ce qui est livré.
    v_line := null;
    if v_prod is not null then
      select id into v_line from public.delivery_lines where delivery_id = p_id and product_id = v_prod and source = 'order' and quantity is null limit 1;
    end if;
    if v_line is not null then
      update public.delivery_lines set quantity = v_qty,
          unit = coalesce(nullif(public._mtext(l -> 'unit', 20), ''), unit),
          unit_price = coalesce(v_price, unit_price), line_total = v_total,
          lot = public._mtext(l -> 'lot', 60), use_by = public._mdate(l -> 'use_by'),
          label = coalesce(nullif(public._mtext(l -> 'label', 160), ''), label),
          packs = v_packs, pack_name = v_pname, pack_size = v_psize
        where id = v_line;
    else
      n := n + 1;
      insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, line_total, lot, use_by, source,
                                         new_name, new_category, new_piece_g, new_product, packs, pack_name, pack_size)
        values (p_id, n, public._mtext(l -> 'label', 160), v_prod, case when v_prod is null then v_mk end,
                v_qty, public._mtext(l -> 'unit', 20), v_price, v_total,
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

  -- Une unité ou un chiffre qui ne colle pas : personne ne valide à l'aveugle, la réception attend qu'on vérifie.
  v_check := public._delivery_units_check(p_id);
  if v_check <> '' then
    update public.deliveries set auto_after = null, auto_error = left(v_check, 300) where id = p_id and status = 'draft' and not auto_off;
  end if;
end $$;

-- Une réception, avec ses lignes : en plus de la 0043, le prix de référence de chaque ligne et le contenant du produit.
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
          'product_unit_size', coalesce(p.unit_size, mp.unit_size), 'product_unit_name', coalesce(p.unit_name, mp.unit_name),
          'ref_price', rp.price, 'ref_from', rp.src,
          'unit_issue', case when d.status = 'draft' then public._delivery_unit_issue(l.id) else '' end)
          order by l.position, l.label)
        from public.delivery_lines l
        left join public.products p on p.id = l.product_id
        left join public.merc_products m on m.key = l.merc_key
        left join public.products mp on l.product_id is null and mp.merc_key = l.merc_key
        left join lateral public._price_ref(coalesce(l.product_id, mp.id), coalesce(l.merc_key, p.merc_key), coalesce(d.received_at, now()), d.id) rp on true
        where l.delivery_id = d.id), '[]'::jsonb))
  from public.deliveries d where d.id = p_id
$$;

-- ---------- Les écarts : le prix comparé au dernier prix payé -----------------------------------------------
create or replace function public._delivery_issues(p_id uuid, p_day date, p_reading boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d     public.deliveries;
  l     record;
  r     record;
  v_sum numeric := 0;
  v_out jsonb := '[]';
begin
  select * into d from public.deliveries where id = p_id;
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
    -- Prix du bon et prix de référence : le dernier payé, sinon la mercuriale (la plus récente des deux).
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

-- ---------- Valider : comme en 0043, puis le produit de chaque désignation retenu et le dernier prix payé ----------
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
    -- Cette désignation, chez ce fournisseur, c'est ce produit.
    perform public._delivery_alias_learn(p_id, l.label, v_prod);
  end loop;
  v_issues := public._delivery_issues(p_id, public.service_day(), p_auto);

  -- Le dernier prix payé (dans l'unité du stock) : pour les écarts suivants et la valeur du stock.
  update public.products pr set last_price = x.unit_price, last_price_at = coalesce(d.bl_date, public.service_day())
    from (select distinct on (l2.product_id) l2.product_id, l2.unit_price
          from public.delivery_lines l2 join public.products q on q.id = l2.product_id
          where l2.delivery_id = p_id and not l2.skip and coalesce(l2.quantity, 0) > 0 and l2.unit_price > 0
            and public._prod_key(coalesce(l2.unit, '')) = public._prod_key(coalesce(q.unit, ''))
          order by l2.product_id, l2.position desc) x
    where pr.id = x.product_id;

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

-- ---------- Les lignes vérifiées à la main : le montant de la ligne, et la conversion des unités ---------------
create or replace function public.delivery_save(p_id uuid, p_lines jsonb, p_meta jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  l  jsonb;
  n  int := 0;
  v_packs numeric;
  v_psize numeric;
  v_total numeric;
  v_line uuid;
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
    v_total := round(public._mnum(l -> 'line_total'), 2);
    if v_packs is not null and (v_packs <= 0 or v_packs > 100000) then v_packs := null; end if;
    if v_psize is not null and (v_psize <= 0 or v_psize > 100000) then v_psize := null; end if;
    if v_total is not null and (v_total <= 0 or v_total > 1000000) then v_total := null; end if;
    insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, line_total, lot, use_by, ordered, skip, source,
                                       new_name, new_category, new_piece_g, new_product, packs, pack_name, pack_size, unit_ok)
      values (p_id, n, public._mtext(l -> 'label', 160),
              (select id from public.products where id = case when (l ->> 'product_id') ~ '^[0-9a-f-]{36}$' then (l ->> 'product_id')::uuid end),
              (select key from public.merc_products where key = l ->> 'merc_key'),
              round(public._mnum(l -> 'quantity'), 3), public._mtext(l -> 'unit', 20), round(public._mnum(l -> 'unit_price'), 4), v_total,
              public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), round(public._mnum(l -> 'ordered'), 2),
              coalesce((l ->> 'skip')::boolean, false),
              case when l ->> 'source' in ('scan', 'order', 'manual') then l ->> 'source' else 'manual' end,
              btrim(public._mtext(l -> 'new_name', 120)), public._mtext(l -> 'new_category', 60),
              round(public._mnum(l -> 'new_piece_g'), 1), coalesce((l ->> 'new_product')::boolean, false),
              v_packs, case when v_packs is not null then lower(public._mtext(l -> 'pack_name', 30)) else '' end, v_psize,
              coalesce((l ->> 'unit_ok')::boolean, false))
      returning id into v_line;
    -- Une quantité en g, en cl ou en bouteilles passe dans l'unité du stock (une ligne vérifiée reste telle quelle).
    perform public._delivery_line_units(v_line);
  end loop;
  -- Une ligne reliée à un produit n'est plus un nouveau produit.
  update public.delivery_lines set new_product = false
    where delivery_id = p_id and new_product and (product_id is not null or merc_key is not null or skip);
  return public._delivery_json(p_id);
end $$;

-- ---------- Corriger après coup : le produit choisi devient celui de la désignation (comme en 0042, en plus) ----------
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
  -- La prochaine fois, cette désignation de ce fournisseur ira à ce produit (ou n'ira à aucun).
  if v_skip or v_new is distinct from l.product_id then
    perform public._delivery_alias_learn(d.id, l.label, case when v_skip then null else v_new end);
  end if;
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

-- ---------- Réparer les réceptions passées ------------------------------------------------------------
-- Une ligne validée dont l'unité n'est pas celle du stock avait fait entrer sa quantité telle quelle. Elle est convertie
-- et le stock corrigé de la différence, sauf si un inventaire a été fait depuis (il a remis le compte juste). Ce qui ne
-- se convertit pas (colis sans contenu connu) reste « à vérifier » et sera repris quand le contenu sera donné.
-- p_product : seulement ce produit (après un contenu de colis ou un contenant donné).
create or replace function public._stock_repair(p_product uuid default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  l    public.delivery_lines;
  d    public.deliveries;
  c    record;
  q    numeric;
  q2   numeric;
  v_moved numeric;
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
    -- Même quantité (« kgs » pour « kg ») : seule l'écriture de l'unité change.
    if abs(c.qty - l.quantity) < 0.0005 then
      update public.delivery_lines set unit = c.unit, unit_price = c.price where id = l.id;
      delete from public.stock_repairs where line_id = l.id;
      continue;
    end if;
    v_moved := 0;
    if not exists (
         select 1 from public.stock_moves m where m.product_id = l.product_id and m.reason = 'inventaire' and m.done_at > d.received_at) then
      select quantity into q from public.products where id = l.product_id for update;
      q2 := public._move_stock(l.product_id, q + c.qty - l.quantity, 'ajustement',
        left('Correction d''unité · livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur')
          || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end || ' du ' || to_char(coalesce(d.bl_date, d.received_at::date), 'DD/MM')
          || ' : ' || public._qty_fr(l.quantity) || ' ' || l.unit || ' → ' || public._qty_fr(c.qty) || ' ' || c.unit, 200), null);
      v_moved := q2 - q;
    end if;
    update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price where id = l.id;
    insert into public.stock_repairs (line_id, delivery_id, product_id, before_qty, before_unit, after_qty, after_unit, moved, done, at)
      values (l.id, l.delivery_id, l.product_id, l.quantity, l.unit, c.qty, c.unit, v_moved, true, now())
      on conflict (line_id) do update set after_qty = excluded.after_qty, after_unit = excluded.after_unit, moved = excluded.moved,
        done = true, at = now();
    n := n + 1;
  end loop;
  return n;
end $$;

-- Le contenu d'un colis (0043) : en plus, les réceptions passées de ce produit restées « à vérifier » sont reprises.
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
  perform public._stock_repair(p_product);
end $$;

-- ---------- La valeur du stock, produit par produit, et ce qui paraît faux ------------------------------------
-- Pour le gérant et les responsables des stocks. Prix : le dernier payé (last_price), sinon la mercuriale ou la fiche.
-- Une quantité paraît fausse si elle vaut plus de 1 000 €, si elle est en kg ou en L et ressemble à des grammes
-- (200 et plus, plus de 300 €), ou si elle dépasse de dix fois ce qui a été reçu d'un coup, le seuil ou l'objectif.
create or replace function public.stock_check() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  return (
    with p as (
      select x.id, x.name, x.unit, x.quantity, x.threshold, x.target, x.unit_size, x.unit_name, x.pack_size, x.pack_name,
             coalesce(x.last_price, nullif(x.unit_price, 0), 0) as price,
             case when x.last_price is not null then 'bon' when x.merc_key is not null then 'mercuriale' else 'fiche' end as price_from,
             x.last_price_at as price_at,
             (select c.cls from public._unit_class(x.unit) c) as cls,
             (select max(l.quantity) from public.delivery_lines l join public.deliveries y on y.id = l.delivery_id
               where l.product_id = x.id and y.status = 'done' and not l.skip and y.received_at > now() - interval '180 days'
                 and public._prod_key(coalesce(l.unit, '')) = public._prod_key(x.unit)) as max_in
      from public.products x where x.active and x.quantity > 0
    ), v as (
      select p.*, round(p.quantity * p.price, 2) as value,
             greatest(coalesce(p.max_in, 0), coalesce(p.target, 0), p.threshold, coalesce(p.pack_size, 0), coalesce(p.unit_size, 0)) as usual
      from p
    ), f as (
      select v.*,
        case when v.cls in ('kg', 'L') and v.quantity >= 200 and v.value >= 300 then 'grams'
             when v.value >= 1000 then 'high'
             when v.usual > 0 and v.quantity > v.usual * 10 and v.value >= 150 then 'usual' end as flag
      from v
    )
    select jsonb_build_object(
      'total', coalesce((select round(sum(f.value), 2) from f), 0),
      'products', coalesce((select jsonb_agg(jsonb_build_object(
          'id', f.id, 'name', f.name, 'unit', f.unit, 'quantity', f.quantity, 'price', f.price, 'price_from', f.price_from,
          'price_at', f.price_at, 'value', f.value, 'flag', f.flag, 'usual', nullif(f.usual, 0),
          'unit_size', f.unit_size, 'unit_name', f.unit_name, 'pack_size', f.pack_size, 'pack_name', f.pack_name,
          'suggest', case when f.flag = 'grams' then round(f.quantity / 1000, 3) end,
          'move', (select jsonb_build_object('delta', m.delta, 'reason', m.reason, 'note', m.note, 'at', m.done_at,
                                             'by', (select first_name from public.profiles where id = m.done_by))
                   from public.stock_moves m where m.product_id = f.id and m.delta > 0
                   order by m.delta desc, m.done_at desc limit 1))
          order by f.flag is null, f.value desc, f.name) from f), '[]'::jsonb),
      'repairs', coalesce((select jsonb_agg(jsonb_build_object(
          'product_id', s.product_id, 'product', p2.name, 'unit', p2.unit, 'before_qty', s.before_qty, 'before_unit', s.before_unit, 'after_qty', s.after_qty,
          'after_unit', s.after_unit, 'moved', s.moved, 'done', s.done, 'supplier', y.supplier_name, 'bl_number', y.bl_number,
          'day', coalesce(y.bl_date, (y.received_at at time zone 'Europe/Paris')::date))
          order by s.done, y.received_at desc)
        from public.stock_repairs s join public.products p2 on p2.id = s.product_id join public.deliveries y on y.id = s.delivery_id
        where not s.done or s.at > now() - interval '60 days'), '[]'::jsonb)));
end $$;

-- Corriger la quantité d'un produit depuis la valeur du stock (gérant, responsables des stocks), avec une note.
create or replace function public.stock_correct(p_product uuid, p_quantity numeric, p_note text) returns numeric
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  if p_quantity is null or p_quantity < 0 or p_quantity > 10000000 then
    raise exception 'Vérifie la quantité.' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.products where id = p_product) then
    raise exception 'Produit introuvable.' using errcode = 'P0001';
  end if;
  return public._move_stock(p_product, p_quantity, 'ajustement',
    left(coalesce(nullif(btrim(p_note), ''), 'Quantité corrigée'), 200), public.my_profile_id());
end $$;

-- ---------- Droits ------------------------------------------------------------------------------------
revoke all on function public._unit_size_guess(text, text), public._product_from_merc(uuid), public.set_product_unit_size(uuid, numeric, text),
  public._line_convert(public.delivery_lines), public._delivery_line_units(uuid), public._price_ref(uuid, text, timestamptz, uuid),
  public._delivery_unit_issue(uuid), public._delivery_supplier_key(uuid), public._delivery_alias_learn(uuid, text, uuid),
  public._stock_repair(uuid), public.set_product_pack(uuid, numeric, text), public.stock_check(), public.stock_correct(uuid, numeric, text)
  from public, anon, authenticated;
-- Avec un compte seulement (gérant, ou responsable des stocks) ; jamais par code PIN.
grant execute on function public.set_product_unit_size(uuid, numeric, text), public.set_product_pack(uuid, numeric, text),
  public.stock_check(), public.stock_correct(uuid, numeric, text) to authenticated;

-- ---------- Une fois : contenants devinés, réceptions réparées, dernier prix payé -------------------------------
do $$
declare
  pid uuid;
begin
  for pid in select id from public.products where merc_key is not null loop
    perform public._product_from_merc(pid);
  end loop;
end $$;

select public._stock_repair();

-- Le dernier prix payé, d'après les bons déjà validés ; un prix très loin de la mercuriale (unité douteuse) n'est pas pris.
update public.products pr set last_price = x.unit_price, last_price_at = x.at
  from (select distinct on (l.product_id) l.product_id, l.unit_price,
               coalesce(d.bl_date, (d.received_at at time zone 'Europe/Paris')::date) as at
        from public.delivery_lines l join public.deliveries d on d.id = l.delivery_id join public.products q on q.id = l.product_id
        where d.status = 'done' and not l.skip and coalesce(l.quantity, 0) > 0 and l.unit_price > 0
          and public._prod_key(coalesce(l.unit, '')) = public._prod_key(coalesce(q.unit, ''))
          and (q.unit_price <= 0 or l.unit_price between q.unit_price * 0.4 and q.unit_price * 2.5)
          and not exists (select 1 from public.merc_product_prices pp where pp.key = q.merc_key
                          and pp.invoice_date > coalesce(d.bl_date, (d.received_at at time zone 'Europe/Paris')::date))
        order by l.product_id, d.received_at desc, l.position desc) x
  where pr.id = x.product_id and pr.last_price is null;

-- Les désignations déjà validées, chacune avec le produit de sa dernière réception.
insert into public.delivery_aliases (supplier_key, label_key, product_id, updated_at)
select distinct on (k.s, k.lab) k.s, k.lab, k.product_id, k.at
from (select case when d.supplier_id is not null then d.supplier_id::text
                  when public._prod_key(d.supplier_name) <> '' then 'nom:' || public._prod_key(d.supplier_name) else '' end as s,
             public._prod_key(l.label) as lab, l.product_id, d.received_at as at
      from public.delivery_lines l join public.deliveries d on d.id = l.delivery_id join public.products p on p.id = l.product_id
      where d.status = 'done' and not l.skip and l.product_id is not null and not public._delivery_fee(l.label)) k
where k.s <> '' and k.lab <> ''
order by k.s, k.lab, k.at desc
on conflict (supplier_key, label_key) do nothing;

commit;
