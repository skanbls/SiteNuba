-- Nuba Gestion · 0040 : sorties de stock (commandes Mijote, prestations) et prévision des commandes.
-- À exécuter après la 0039. Se relance sans risque.
--
-- Choix du gérant : suivre au plus près ce qui entre et ce qui sort du stock, pour savoir ce qu'il manque
-- et ce qu'il y a à commander.
-- - Les livraisons validées font déjà entrer la marchandise (0029).
-- - Une commande Mijote (onglet PRESTATIONS de Saveurs Nomades ou du Comptoir) sort ses ingrédients du stock
--   le jour de livraison, une fois ce jour terminé (5 h le lendemain). Le fichier fait foi : une commande
--   corrigée ou retirée dans les trois jours suivants corrige le stock.
-- - Une prestation (privatisation, traiteur, soirée…) a un menu facultatif sur sa fiche : fiches de la carte
--   Nuba ou recettes Mijote, avec le nombre de portions. Ses ingrédients sortent le jour de la prestation,
--   si elle a eu lieu (acompte, confirmée ou terminée) ; annulée ou corrigée dans les trente jours, le stock suit.
-- - Les ventes Zelty viendront ensuite (sorte « vente »).
-- Chaque ingrédient des fiches est relié à un produit suivi en stock : par la mercuriale Nuba (PRIX INGREDIENTS),
-- par le nom, ou à la main (stock_links). Les quantités des fiches (g, ml, pièces, pertes comprises) sont
-- converties dans l'unité du produit. Rien n'est compté avant le jour où cette mise à jour est passée.
-- stock_outlook() donne ce qui sortira dans les prochains jours, pour « À commander ».

begin;

do $$
begin
  if to_regclass('public.products') is null or to_regclass('public.stock_moves') is null
     or to_regprocedure('public._move_stock(uuid, numeric, text, text, uuid)') is null then
    raise exception 'Il manque la mise à jour 0006 (stocks). Exécute-la d''abord, puis relance celle-ci (0040).';
  end if;
  if to_regclass('public.merc_orders') is null or to_regclass('public.menu_lines') is null or to_regprocedure('public.can(text)') is null then
    raise exception 'Il manque les mises à jour 0010, 0011 et 0017 (production et carte). Exécute-les d''abord, puis relance celle-ci (0040).';
  end if;
  if to_regclass('public.merc_products') is null or to_regprocedure('public._prod_key(text)') is null then
    raise exception 'Il manque la mise à jour 0029 (stocks et livraisons). Exécute-la d''abord, puis relance celle-ci (0040).';
  end if;
end $$;

-- ---------- Les sortes de mouvement ---------------------------------------------------------
alter table public.stock_moves drop constraint if exists stock_moves_reason_check;
alter table public.stock_moves add constraint stock_moves_reason_check
  check (reason in ('ajustement', 'inventaire', 'reception', 'perte', 'mijote', 'prestation', 'vente'));

-- ---------- Tables ---------------------------------------------------------------------------
-- Le jour à partir duquel les sorties sont comptées : celui où la mise à jour est passée.
create table if not exists public.stock_settings (
  id       boolean primary key default true check (id),
  out_from date not null
);
insert into public.stock_settings (id, out_from) values (true, public.service_day()) on conflict (id) do nothing;

-- Un ingrédient des fiches (clé _prod_key du nom) et le produit du stock qui le suit.
-- product_id vide : l'ingrédient n'est pas suivi en stock. Sans ligne : on cherche tout seul.
-- per_unit : une unité du produit vaut per_unit g, ml ou pièces (per_base) ; ex. un fût de 30 L = 30000 ml.
create table if not exists public.stock_links (
  ingredient_key text primary key check (ingredient_key <> ''),
  ingredient     text not null,
  product_id     uuid references public.products (id) on delete cascade,
  per_unit       numeric check (per_unit is null or per_unit > 0),
  per_base       text not null default '' check (per_base in ('', 'g', 'ml', 'piece')),
  updated_by     uuid references public.profiles (id) on delete set null,
  updated_at     timestamptz not null default now()
);

-- Ce qui est déjà sorti, par commande Mijote (marque|jour) ou prestation (id de l'événement) et par produit.
create table if not exists public.stock_out (
  source     text not null check (source in ('mijote', 'prestation', 'vente')),
  ref        text not null,
  product_id uuid not null references public.products (id) on delete cascade,
  day        date not null,
  qty        numeric not null,
  label      text not null default '',
  updated_at timestamptz not null default now(),
  primary key (source, ref, product_id)
);
create index if not exists stock_out_by_day on public.stock_out (source, day);

-- Le menu servi lors d'une prestation. source : carte (fiche Nuba : plat, boisson ou préparation)
-- ou une mercuriale Mijote (recette). qty : portions, ou unité du rendement pour une préparation.
create table if not exists public.event_menu (
  id       uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  position int not null default 0,
  source   text not null check (source in ('carte', 'saveurs_nomades', 'comptoir')),
  kind     text not null default '' check (kind in ('', 'plat', 'boisson', 'preparation')),
  name     text not null check (btrim(name) <> '' and length(name) <= 120),
  qty      numeric not null check (qty > 0 and qty <= 100000)
);
create index if not exists event_menu_by_event on public.event_menu (event_id, position);

alter table public.stock_settings enable row level security;
alter table public.stock_links enable row level security;
alter table public.stock_out enable row level security;
alter table public.event_menu enable row level security;
revoke all on public.stock_settings, public.stock_links, public.stock_out, public.event_menu from anon, authenticated;
grant select on public.stock_settings, public.stock_links, public.stock_out, public.event_menu to anon, authenticated;
drop policy if exists "sorties: reglage" on public.stock_settings;
create policy "sorties: reglage" on public.stock_settings
  for select to anon, authenticated using ((select public.my_profile_id()) is not null);
drop policy if exists "sorties: ingredients relies" on public.stock_links;
create policy "sorties: ingredients relies" on public.stock_links
  for select to anon, authenticated using ((select public.my_profile_id()) is not null);
drop policy if exists "sorties: deja sorti" on public.stock_out;
create policy "sorties: deja sorti" on public.stock_out
  for select to anon, authenticated using ((select public.my_profile_id()) is not null);
drop policy if exists "prestations: menu" on public.event_menu;
create policy "prestations: menu" on public.event_menu
  for select to anon, authenticated using ((select public.my_profile_id()) is not null);

-- ---------- Unités -------------------------------------------------------------------------
-- Unité de base d'une unité des fiches ou du stock : g, ml ou piece ; vide si on ne la connaît pas.
create or replace function public._ubase(p_unit text) returns text
language sql immutable set search_path = '' as $$
  select case regexp_replace(public._prod_key(p_unit), 's$', '')
    when 'g' then 'g' when 'gr' then 'g' when 'gramme' then 'g' when 'kg' then 'g' when 'kilo' then 'g' when 'mg' then 'g'
    when 'ml' then 'ml' when 'cl' then 'ml' when 'dl' then 'ml' when 'l' then 'ml' when 'litre' then 'ml'
    when 'piece' then 'piece' when 'pc' then 'piece' when 'u' then 'piece' when 'unite' then 'piece' when 'portion' then 'piece'
    else '' end
$$;
-- Combien de g, ml ou pièces dans une unité (kg : 1000, cl : 10…).
create or replace function public._ufactor(p_unit text) returns numeric
language sql immutable set search_path = '' as $$
  select (case regexp_replace(public._prod_key(p_unit), 's$', '')
    when 'kg' then 1000 when 'kilo' then 1000 when 'mg' then 0.001
    when 'cl' then 10 when 'dl' then 100 when 'l' then 1000 when 'litre' then 1000
    else 1 end)::numeric
$$;

-- ---------- Ce que demandent les fiches -----------------------------------------------------
-- Toutes ces fonctions rendent des lignes (ingrédient, unité de base, quantité brute) ou un problème.

-- Une recette Mijote pour un nombre de portions : quantité ÷ portions de la fiche × portions, pertes comprises.
create or replace function public._needs_recipe(p_brand text, p_name text, p_portions numeric)
returns table (ingredient text, unit text, qty numeric, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  r public.merc_recipes;
begin
  select * into r from public.merc_recipes x
    where x.brand = p_brand and public._prod_key(x.name) = public._prod_key(p_name) order by x.name limit 1;
  if not found then
    return query select null::text, null::text, null::numeric, format('Pas de fiche « %s »', btrim(p_name));
    return;
  end if;
  if not exists (select 1 from public.merc_lines l where l.brand = r.brand and l.recipe = r.name) then
    return query select null::text, null::text, null::numeric, format('Fiche vide « %s »', r.name);
    return;
  end if;
  return query
    select l.ingredient, public._ubase(l.unit),
           l.quantity / r.portions * p_portions * (1 + coalesce(l.loss, 0)) * public._ufactor(l.unit),
           null::text
    from public.merc_lines l where l.brand = r.brand and l.recipe = r.name;
end $$;

-- Les commandes Mijote d'une marque pour un jour, comme la production (src/lib/production.ts) :
-- un plat est une fiche, sinon un plat sur mesure « Base + Protéine + … » avec le facteur de chaque rôle.
create or replace function public._needs_mijote(p_brand text, p_day date)
returns table (ingredient text, unit text, qty numeric, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  o    record;
  part text;
  rr   public.merc_recipes;
  f    numeric;
begin
  for o in select * from public.merc_orders x where x.brand = p_brand and x.day = p_day order by x.position loop
    if exists (select 1 from public.merc_recipes x where x.brand = o.brand and public._prod_key(x.name) = public._prod_key(o.dish)) then
      return query select * from public._needs_recipe(o.brand, o.dish, o.portions);
      continue;
    end if;
    foreach part in array regexp_split_to_array(o.dish, '\s+\+\s+') loop
      part := btrim(part);
      continue when part = '';
      f := 1;
      select * into rr from public.merc_recipes x
        where x.brand = o.brand and public._prod_key(x.name) = public._prod_key(part) order by x.name limit 1;
      if found and rr.role <> '' and jsonb_typeof(o.factors -> rr.role) = 'number' then
        f := (o.factors ->> rr.role)::numeric;
      end if;
      continue when f <= 0;
      return query select * from public._needs_recipe(o.brand, part, o.portions * f);
    end loop;
  end loop;
end $$;

-- Une fiche de la carte Nuba : portions (plat, boisson) ou unités du rendement (préparation), comme plan()
-- dans src/lib/carte.ts. Une ligne qui nomme une préparation maison descend dans sa fiche selon son rendement.
create or replace function public._needs_carte(p_kind text, p_name text, p_qty numeric)
returns table (ingredient text, unit text, qty numeric, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  i public.menu_items;
begin
  select * into i from public.menu_items x
    where x.kind = p_kind and public._prod_key(x.name) = public._prod_key(p_name) order by x.position limit 1;
  if not found then
    return query select null::text, null::text, null::numeric, format('Fiche introuvable : « %s »', btrim(p_name));
    return;
  end if;
  if i.kind = 'preparation' and not coalesce(i.yield_qty, 0) > 0 then
    return query select null::text, null::text, null::numeric, format('Rendement à saisir : « %s »', i.name);
    return;
  end if;
  if not exists (select 1 from public.menu_lines l where l.kind = i.kind and l.recipe = i.name) then
    return query select null::text, null::text, null::numeric, format('Fiche sans ingrédient : « %s »', i.name);
    return;
  end if;
  return query
  with recursive w (kind, name, factor, depth) as (
    select i.kind, i.name,
           case when i.kind = 'preparation' then p_qty / i.yield_qty else p_qty / i.portions end,
           0
    union all
    select p.kind, p.name,
           coalesce(l.gross, l.quantity * (1 + coalesce(l.loss, 0))) * w.factor * public._ufactor(l.unit)
             / (p.yield_qty * public._ufactor(p.yield_unit)),
           w.depth + 1
    from w
    join public.menu_lines l on l.kind = w.kind and l.recipe = w.name
    join public.menu_items p on p.kind = 'preparation' and public._prod_key(p.name) = public._prod_key(l.ingredient)
    where w.depth < 6
      and coalesce(l.gross, l.quantity) is not null
      and p.yield_qty > 0
      and public._ubase(p.yield_unit) <> '' and public._ubase(p.yield_unit) = public._ubase(l.unit)
      and not (w.kind = 'preparation' and public._prod_key(w.name) = public._prod_key(p.name))
  ),
  rows as (
    select l.ingredient, l.unit, w.name as recipe, w.depth, w.factor, pr.name as prep, pr.yield_qty, pr.yield_unit,
           coalesce(l.gross, l.quantity * (1 + coalesce(l.loss, 0))) as g
    from w
    join public.menu_lines l on l.kind = w.kind and l.recipe = w.name
    left join lateral (
      select p.name, p.yield_qty, p.yield_unit from public.menu_items p
      where p.kind = 'preparation' and public._prod_key(p.name) = public._prod_key(l.ingredient)
        and not (w.kind = 'preparation' and public._prod_key(w.name) = public._prod_key(p.name))
      order by p.position limit 1
    ) pr on true
  )
  select case when x.prep is null and x.g is not null then x.ingredient end,
         case when x.prep is null and x.g is not null then public._ubase(x.unit) end,
         case when x.prep is null and x.g is not null then x.g * x.factor * public._ufactor(x.unit) end,
         case
           when x.g is null then format('Quantité à saisir : « %s », %s', x.recipe, x.ingredient)
           when x.prep is null then null
           when not coalesce(x.yield_qty, 0) > 0 then format('Rendement à saisir : « %s »', x.prep)
           when public._ubase(x.yield_unit) = '' or public._ubase(x.yield_unit) <> public._ubase(x.unit)
             then format('Unités à vérifier : « %s » est en %s dans « %s », son rendement en %s', x.prep, x.unit, x.recipe, x.yield_unit)
           when x.depth >= 6 then format('Préparations imbriquées trop loin : « %s »', x.prep)
         end
  from rows x
  where not (x.prep is not null and x.g is not null and coalesce(x.yield_qty, 0) > 0
             and public._ubase(x.yield_unit) <> '' and public._ubase(x.yield_unit) = public._ubase(x.unit) and x.depth < 6);
end $$;

-- Le menu d'une prestation.
create or replace function public._needs_event(p_event uuid)
returns table (ingredient text, unit text, qty numeric, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  m record;
begin
  for m in select * from public.event_menu x where x.event_id = p_event order by x.position loop
    if m.source = 'carte' then
      return query select * from public._needs_carte(m.kind, m.name, m.qty);
    else
      return query select * from public._needs_recipe(m.source, m.name, m.qty);
    end if;
  end loop;
end $$;

-- Une sortie : 'mijote' (ref = marque|jour) ou 'prestation' (ref = id de l'événement).
create or replace function public._needs_of(p_source text, p_ref text)
returns table (ingredient text, unit text, qty numeric, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
begin
  if p_source = 'mijote' then
    return query select * from public._needs_mijote(split_part(p_ref, '|', 1), split_part(p_ref, '|', 2)::date);
  elsif p_source = 'prestation' then
    return query select * from public._needs_event(p_ref::uuid);
  end if;
end $$;

-- ---------- Du besoin au produit du stock -----------------------------------------------------
-- state : ok (produit et quantité dans son unité), ignore (ingrédient pas suivi en stock),
-- sans_produit (aucun produit trouvé : à relier), unite (unités impossibles à convertir : à régler).
create or replace function public._stock_match(p_ingredient text, p_unit text, p_qty numeric)
returns table (product_id uuid, qty numeric, state text, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  k     text := public._prod_key(p_ingredient);
  lk    public.stock_links;
  p     public.products;
  pb    text;
  pf    numeric;
  piece numeric;
  ul    text := case p_unit when 'g' then 'g' when 'ml' then 'ml' when 'piece' then 'pièces' else 'unité inconnue' end;
begin
  select * into lk from public.stock_links x where x.ingredient_key = k;
  if found then
    if lk.product_id is null then
      return query select null::uuid, null::numeric, 'ignore'::text, null::text;
      return;
    end if;
    select * into p from public.products x where x.id = lk.product_id and x.active;
    if not found then
      return query select null::uuid, null::numeric, 'ignore'::text, null::text;
      return;
    end if;
  else
    select x.* into p from public.products x
      where x.active and (
        x.merc_key in (select m.key from public.merc_products m
                       where public._prod_key(m.name) = k or (m.label <> '' and public._prod_key(m.label) = k))
        or x.merc_key = k or public._prod_key(x.name) = k)
      order by (x.merc_key is not null) desc, x.name limit 1;
    if not found then
      return query select null::uuid, null::numeric, 'sans_produit'::text, null::text;
      return;
    end if;
  end if;

  if lk.per_unit is not null and lk.per_base = p_unit then
    return query select p.id, p_qty / lk.per_unit, 'ok'::text, null::text;
    return;
  end if;
  pb := public._ubase(p.unit);
  pf := public._ufactor(p.unit);
  if pb <> '' and pb = p_unit then
    return query select p.id, p_qty / pf, 'ok'::text, null::text;
    return;
  end if;
  piece := coalesce((select m.piece_g from public.merc_products m where m.key = p.merc_key and m.piece_g > 0),
                    (select i.piece_weight from public.merc_ingredients i where public._prod_key(i.name) = k and i.piece_weight > 0 limit 1));
  if p_unit = 'g' and pb = 'piece' and piece > 0 then
    return query select p.id, p_qty / piece, 'ok'::text, null::text;
    return;
  end if;
  if p_unit = 'piece' and pb = 'g' and piece > 0 then
    return query select p.id, p_qty * piece / pf, 'ok'::text, null::text;
    return;
  end if;
  -- Une pièce des fiches = une bouteille, une canette… du stock.
  if p_unit = 'piece' and pb = '' and (btrim(p.unit) = '' or public._prod_key(p.unit) ~
       '^(bouteille|canette|can|boite|pot|sachet|brique|bocal|flacon|tube|barquette|botte|bouquet|poche)s?( .*)?$') then
    return query select p.id, p_qty, 'ok'::text, null::text;
    return;
  end if;
  return query select p.id, null::numeric, 'unite'::text,
    format('%s : %s dans les fiches, « %s » en stock', p.name, ul, coalesce(nullif(btrim(p.unit), ''), 'sans unité'));
end $$;

-- Ce que demande une sortie, ingrédient par ingrédient, avec le produit du stock.
create or replace function public._stock_needs(p_source text, p_ref text)
returns table (ingredient text, unit text, qty numeric, product_id uuid, stock_qty numeric, state text, problem text)
language sql stable security definer set search_path = '' as $$
  with raw as (select * from public._needs_of(p_source, p_ref)),
  agg as (
    select min(r.ingredient) as ingredient, r.unit, sum(r.qty) as qty
    from raw r where r.problem is null and r.ingredient is not null and r.qty is not null
    group by public._prod_key(r.ingredient), r.unit
  )
  select a.ingredient, a.unit, a.qty, m.product_id, m.qty, m.state, m.problem
  from agg a cross join lateral public._stock_match(a.ingredient, a.unit, a.qty) m
  union all
  select distinct null::text, null::text, null::numeric, null::uuid, null::numeric, 'fiche'::text, r.problem
  from raw r where r.problem is not null
$$;

-- ---------- Sortir du stock -------------------------------------------------------------------
-- Met le stock d'accord avec ce que demande la sortie (rien si p_on est faux : prestation annulée) et
-- garde ce qui est sorti dans stock_out. Une deuxième fois, seule la différence bouge.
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
    select quantity into q from public.products where id = x.product_id for update;
    if found then
      perform public._move_stock(x.product_id, q - v_delta, p_source,
        left(p_label || case when x.done <> 0 then ' (correction)' else '' end, 200), null);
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

create or replace function public._mijote_label(p_brand text) returns text
language sql immutable set search_path = '' as $$
  select case p_brand when 'saveurs_nomades' then 'Saveurs Nomades' when 'comptoir' then 'Comptoir Méditerranéen' else p_brand end
$$;

-- Les jours terminés : commandes Mijote (trois jours en arrière) et prestations (trente jours).
-- Lancée chaque heure (nuba-stock) et à chaque ouverture de Stocks ou de Commandes.
create or replace function public.stock_consume() returns int
language plpgsql security definer set search_path = '' as $$
declare
  s      public.stock_settings;
  today  date := public.service_day();
  v_from date;
  n      int := 0;
  x      record;
begin
  select * into s from public.stock_settings where id;
  if not found then return 0; end if;
  perform pg_advisory_xact_lock(hashtext('nuba-stock-out'));

  v_from := greatest(s.out_from, today - 3);
  for x in
    select o.brand, o.day from public.merc_orders o where o.day >= v_from and o.day < today
    union
    select split_part(so.ref, '|', 1), so.day from public.stock_out so where so.source = 'mijote' and so.day >= v_from and so.day < today
  loop
    n := n + public._stock_apply('mijote', x.brand || '|' || x.day::text, x.day,
      'Mijote · ' || public._mijote_label(x.brand) || ', livraison du ' || to_char(x.day, 'DD/MM'), true);
  end loop;

  v_from := greatest(s.out_from, today - 30);
  for x in
    select e.id, e.title, e.day, coalesce(e.end_day, e.day) as last_day, e.status from public.events e
    where coalesce(e.end_day, e.day) >= v_from and coalesce(e.end_day, e.day) < today
      and (exists (select 1 from public.event_menu m where m.event_id = e.id)
           or exists (select 1 from public.stock_out so where so.source = 'prestation' and so.ref = e.id::text))
  loop
    n := n + public._stock_apply('prestation', x.id::text, x.last_day,
      'Prestation · ' || left(x.title, 120) || ' (' || to_char(x.day, 'DD/MM') || ')', x.status in ('acompte', 'confirme', 'termine'));
  end loop;
  return n;
end $$;

-- ---------- Ce qui va sortir ----------------------------------------------------------------
-- Pour Stocks et Commandes (toute l'équipe, code PIN compris) : commandes Mijote et prestations
-- (acompte ou confirmée, avec un menu) d'aujourd'hui à p_days jours, produit par produit ; ingrédients
-- sans produit du stock, unités à régler et fiches incomplètes. Pas de prix.
create or replace function public.stock_outlook(p_days int default 7) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  today date := public.service_day();
  v_to  date;
  v     jsonb;
  moved int := 0;
begin
  perform public._member();
  begin
    moved := public.stock_consume();
  exception when others then
    null;
  end;
  v_to := today + least(greatest(coalesce(p_days, 7), 1), 31);

  with src as (
    select 'mijote'::text as source, o.brand || '|' || o.day::text as ref, o.day,
           'Mijote ' || public._mijote_label(o.brand) as label
    from (select distinct x.brand, x.day from public.merc_orders x where x.day >= today and x.day <= v_to) o
    union all
    select 'prestation', e.id::text, e.day, e.title
    from public.events e
    where e.day >= today and e.day <= v_to and e.status in ('acompte', 'confirme')
      and exists (select 1 from public.event_menu m where m.event_id = e.id)
  ),
  needs as (
    select s.source, s.ref, s.day, s.label, n.* from src s cross join lateral public._stock_needs(s.source, s.ref) n
  ),
  per as (
    select n.product_id, n.source, n.ref, n.day, n.label, sum(n.stock_qty) as qty
    from needs n where n.state = 'ok' and n.stock_qty is not null group by n.product_id, n.source, n.ref, n.day, n.label
  )
  select jsonb_build_object(
    'from', today, 'to', v_to, 'moved', moved,
    'out_from', (select out_from from public.stock_settings where id),
    'sources', coalesce((select jsonb_agg(jsonb_build_object('source', s.source, 'ref', s.ref, 'day', s.day, 'label', s.label) order by s.day, s.label) from src s), '[]'::jsonb),
    'products', coalesce((
      select jsonb_agg(jsonb_build_object('id', g.product_id, 'qty', round(g.qty, 3), 'by', g.by))
      from (select p.product_id, sum(p.qty) as qty,
                   jsonb_agg(jsonb_build_object('label', p.label, 'day', p.day, 'source', p.source, 'qty', round(p.qty, 3)) order by p.day, p.label) as by
            from per p group by p.product_id) g), '[]'::jsonb),
    'unlinked', coalesce((
      select jsonb_agg(jsonb_build_object('ingredient', u.ingredient, 'unit', u.unit, 'qty', round(u.qty, 1), 'labels', u.labels) order by u.ingredient)
      from (select min(n.ingredient) as ingredient, min(n.unit) as unit, sum(n.qty) as qty, jsonb_agg(distinct n.label) as labels
            from needs n where n.state = 'sans_produit' group by public._prod_key(n.ingredient)) u), '[]'::jsonb),
    'problems', coalesce((
      select jsonb_agg(jsonb_build_object('ingredient', pb.ingredient, 'unit', pb.unit, 'text', pb.problem, 'labels', pb.labels) order by pb.problem)
      from (select min(n.ingredient) as ingredient, min(n.unit) as unit, n.problem, jsonb_agg(distinct n.label) as labels
            from needs n where n.state in ('unite', 'fiche') group by n.problem) pb), '[]'::jsonb)
  ) into v;
  return v;
end $$;

-- Ce que sortira le menu d'une prestation (fiche de l'événement), ingrédient par ingrédient.
create or replace function public.event_stock_needs(p_event uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public._member();
  return coalesce((
    select jsonb_agg(jsonb_build_object('ingredient', n.ingredient, 'unit', n.unit, 'qty', round(n.qty, 3),
             'product_id', n.product_id, 'stock_qty', round(n.stock_qty, 3), 'state', n.state, 'problem', n.problem)
           order by n.state <> 'fiche', n.ingredient)
    from public._stock_needs('prestation', p_event::text) n), '[]'::jsonb);
end $$;

-- ---------- Écritures --------------------------------------------------------------------------
-- Relier un ingrédient des fiches à un produit du stock (ou dire qu'il n'est pas suivi).
-- p_product vide et p_ignore faux : on revient à la recherche automatique.
create or replace function public.set_stock_link(p_ingredient text, p_product uuid, p_per_unit numeric default null,
  p_per_base text default '', p_ignore boolean default false) returns void
language plpgsql security definer set search_path = '' as $$
declare
  k text := public._prod_key(p_ingredient);
  b text := coalesce(nullif(btrim(p_per_base), ''), '');
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  if k = '' then raise exception 'Indique l''ingrédient.' using errcode = 'P0001'; end if;
  if p_product is null and not coalesce(p_ignore, false) then
    delete from public.stock_links where ingredient_key = k;
    return;
  end if;
  if p_product is not null and not exists (select 1 from public.products where id = p_product) then
    raise exception 'Produit introuvable.' using errcode = 'P0001';
  end if;
  if p_per_unit is not null and (p_per_unit <= 0 or p_per_unit > 10000000 or b not in ('g', 'ml', 'piece')) then
    raise exception 'Équivalence impossible : indique combien de g, ml ou pièces vaut une unité du stock.' using errcode = 'P0001';
  end if;
  insert into public.stock_links (ingredient_key, ingredient, product_id, per_unit, per_base, updated_by, updated_at)
  values (k, left(btrim(p_ingredient), 120), case when coalesce(p_ignore, false) then null else p_product end,
          case when coalesce(p_ignore, false) or p_per_unit is null then null else p_per_unit end,
          case when coalesce(p_ignore, false) or p_per_unit is null then '' else b end,
          public.my_profile_id(), now())
  on conflict (ingredient_key) do update set ingredient = excluded.ingredient, product_id = excluded.product_id,
    per_unit = excluded.per_unit, per_base = excluded.per_base, updated_by = excluded.updated_by, updated_at = now();
end $$;

-- Le menu d'une prestation, remplacé en entier. p_lines : [{source, kind, name, qty}].
create or replace function public.save_event_menu(p_event uuid, p_lines jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare
  l   record;
  src text;
  knd text;
  nm  text;
  q   numeric;
  n   int := 0;
begin
  if not public.can('evenements') then
    raise exception 'Réservé au gérant et aux responsables des événements.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.events where id = p_event) then
    raise exception 'Événement introuvable.' using errcode = 'P0001';
  end if;
  if coalesce(jsonb_typeof(p_lines), '') <> 'array' or jsonb_array_length(p_lines) > 80 then
    raise exception 'Menu illisible (80 lignes au plus).' using errcode = 'P0001';
  end if;
  delete from public.event_menu where event_id = p_event;
  for l in select e.value as v, e.ordinality as pos from jsonb_array_elements(p_lines) with ordinality e loop
    src := coalesce(l.v ->> 'source', '');
    knd := case when src = 'carte' then coalesce(l.v ->> 'kind', '') else '' end;
    nm := btrim(coalesce(l.v ->> 'name', ''));
    q := public._mnum(l.v -> 'qty');
    if src not in ('carte', 'saveurs_nomades', 'comptoir') or (src = 'carte' and knd not in ('plat', 'boisson', 'preparation')) then
      raise exception 'Fiche inconnue dans le menu.' using errcode = 'P0001';
    end if;
    if nm = '' or length(nm) > 120 then raise exception 'Nom de fiche manquant ou trop long.' using errcode = 'P0001'; end if;
    if q is null or q <= 0 or q > 100000 then
      raise exception 'Quantité impossible pour « % ».', nm using errcode = 'P0001';
    end if;
    insert into public.event_menu (event_id, position, source, kind, name, qty) values (p_event, l.pos, src, knd, nm, q);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------- Tâche planifiée ---------------------------------------------------------------------
-- nuba-stock rejoint les autres (bouton de la section E-mails d'Administration).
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
  return true;
exception when others then
  return false;
end $$;

do $$ begin
  if to_regclass('cron.job') is not null then
    execute 'select cron.schedule($1, $2, $3)' using 'nuba-stock', '17 * * * *', 'select public.stock_consume()';
  end if;
exception when others then null;
end $$;

-- ---------- Droits ------------------------------------------------------------------------------
revoke all on function
  public._ubase(text), public._ufactor(text), public._needs_recipe(text, text, numeric), public._needs_mijote(text, date),
  public._needs_carte(text, text, numeric), public._needs_event(uuid), public._needs_of(text, text),
  public._stock_match(text, text, numeric), public._stock_needs(text, text), public._stock_apply(text, text, date, text, boolean),
  public._mijote_label(text), public.stock_consume(), public.stock_outlook(int), public.event_stock_needs(uuid),
  public.set_stock_link(text, uuid, numeric, text, boolean), public.save_event_menu(uuid, jsonb)
  from public, anon, authenticated;
revoke all on function public._schedule_booking_reminders() from public, anon, authenticated;
grant execute on function public.stock_outlook(int), public.event_stock_needs(uuid) to anon, authenticated;
grant execute on function public.set_stock_link(text, uuid, numeric, text, boolean), public.save_event_menu(uuid, jsonb) to authenticated;

commit;
