-- Nuba Gestion · 0052 : les ventes Zelty font baisser le stock.
-- À exécuter après la 0051. Se relance sans risque.
--
-- Demande du gérant : « à partir de là, il faut automatiser la mise à jour des stocks théoriques en fonction des ventes
-- et des livraisons reçues ». Les livraisons le font déjà (bons en photo, factures du dossier) ; voici les ventes.
--
-- - La fonction Edge « caisse » (version caisse-3, à recoller une fois) rend les articles vendus de chaque jour lu :
--   plats et boissons (les plats d'un menu un par un), suppléments payants, à la minute du règlement.
--   cash_sync_done les garde dans sale_lines (un jour relu remplace le précédent) ; sale_articles retient chaque article.
-- - Un article est relié à une fiche technique de la carte (une vente = une portion), ou à un produit du stock
--   (« 1 vente = 1 bouteille »), ou marqué « pas suivi ». Relié tout seul quand son nom est celui d'une fiche (plat ou
--   boisson), sinon d'un produit vendu à la pièce ; le gérant ou le responsable des stocks corrige (set_sale_article).
-- - _sales_apply sort du stock ce que demandent les ventes (raison « vente »), produit par produit, en ne comptant que les
--   ventes réglées après le dernier comptage du produit (ou la remise à zéro de la 0051) : un inventaire fait au milieu
--   du service ne retire pas deux fois ce qui était déjà parti. Ce qui est sorti est gardé dans stock_out (source
--   « vente », ref = jour, mark = comptage pris en compte) : une deuxième fois, seule la différence bouge.
-- - count_stock ne rajoute plus les sorties « vente » faites entre le comptage et l'enregistrement : les ventes d'après
--   le comptage sont reprises par _sales_apply.
-- - stock_consume (chaque heure) repasse les ventes des 3 derniers jours, aujourd'hui compris.

begin;

do $$
begin
  if to_regprocedure('public.stock_reset(text)') is null then
    raise exception 'Il manque la mise à jour 0051 (repartir de zéro). Exécute-la d''abord, puis relance celle-ci (0052).';
  end if;
end $$;

-- ---------- Tables -----------------------------------------------------------------------------
create table if not exists public.sale_articles (
  key        text primary key check (key <> '' and length(key) <= 80),
  name       text not null default '',
  kind       text not null default 'dish' check (kind in ('dish', 'menu', 'option')),
  menu_kind  text check (menu_kind in ('plat', 'boisson', 'preparation')),
  menu_name  text,
  product_id uuid references public.products (id) on delete set null,
  per_sale   numeric check (per_sale is null or (per_sale > 0 and per_sale < 100000)),
  ignored    boolean not null default false,
  auto       boolean not null default false,
  by_hand    boolean not null default false,
  first_day  date,
  last_day   date,
  updated_by uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists public.sale_lines (
  day         date not null,
  article_key text not null references public.sale_articles (key) on delete cascade,
  sold_at     timestamptz not null,
  qty         numeric not null check (qty > 0),
  primary key (day, article_key, sold_at)
);
create index if not exists sale_lines_by_article on public.sale_lines (article_key, day);

alter table public.sale_articles enable row level security;
alter table public.sale_lines enable row level security;
revoke all on public.sale_articles, public.sale_lines from anon, authenticated;

alter table public.stock_out add column if not exists mark timestamptz;
alter table public.cash_sync add column if not exists items int;

-- ---------- Ce que demande un article vendu -------------------------------------------------------
-- Le dernier comptage d'un produit (heure où il a été compté).
create or replace function public._last_count(p_product uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select max(coalesce(m.counted_at, m.done_at)) from public.stock_moves m where m.product_id = p_product and m.reason = 'inventaire'
$$;

-- Pour une vente de l'article : chaque produit du stock et sa quantité (state 'ok'), ou ce qui manque.
create or replace function public._sale_needs(p_key text)
returns table (product_id uuid, qty numeric, state text, problem text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  a public.sale_articles;
begin
  select * into a from public.sale_articles x where x.key = p_key;
  if not found or a.ignored then return; end if;
  if a.product_id is not null then
    return query select a.product_id, coalesce(a.per_sale, 1::numeric), 'ok'::text, null::text;
    return;
  end if;
  if a.menu_name is null then
    return query select null::uuid, null::numeric, 'a_relier'::text, format('À relier : « %s »', a.name);
    return;
  end if;
  return query
    with raw as (select * from public._needs_carte(a.menu_kind, a.menu_name, 1)),
    agg as (
      select min(r.ingredient) as ingredient, r.unit, sum(r.qty) as qty
      from raw r where r.problem is null and r.ingredient is not null and r.qty is not null
      group by public._prod_key(r.ingredient), r.unit
    )
    select m.product_id, m.qty, m.state,
           coalesce(m.problem, case when m.state = 'sans_produit' then format('Ingrédient sans produit : « %s »', g.ingredient) end)
    from agg g cross join lateral public._stock_match(g.ingredient, g.unit, g.qty) m
    union all
    select distinct null::uuid, null::numeric, 'fiche'::text, r.problem from raw r where r.problem is not null;
end $$;

-- Relier tout seul un article pas encore relié à la main : une fiche (plat ou boisson) au même nom, sinon un produit
-- du stock vendu à la pièce (bouteille, canette…).
create or replace function public._sale_autolink(p_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  a  public.sale_articles;
  k  text;
  mk text;
  mn text;
  n  int;
  m  record;
begin
  select * into a from public.sale_articles where key = p_key for update;
  if not found or a.by_hand or a.ignored or a.menu_name is not null or a.product_id is not null or a.kind = 'menu' then return; end if;
  k := public._prod_key(a.name);
  if k = '' then return; end if;
  select count(*), min(i.kind), min(i.name) into n, mk, mn from public.menu_items i
    where i.kind in ('plat', 'boisson') and public._prod_key(i.name) = k;
  if n = 1 then
    update public.sale_articles set menu_kind = mk, menu_name = mn, auto = true, updated_at = now() where key = p_key;
    return;
  end if;
  if n > 1 then return; end if;
  select * into m from public._stock_match(a.name, 'piece', 1) s where s.state = 'ok' and s.product_id is not null limit 1;
  if found and m.qty > 0 then
    update public.sale_articles set product_id = m.product_id, per_sale = m.qty, auto = true, updated_at = now() where key = p_key;
  end if;
end $$;

-- ---------- Sortir du stock ce que demandent les ventes d'un jour -------------------------------------
create or replace function public._sales_apply(p_day date) returns int
language plpgsql security definer set search_path = '' as $$
declare
  x       record;
  n       int := 0;
  q       numeric;
  v_base  numeric;
  v_delta numeric;
  v_reset timestamptz;
  v_from  date;
  v_label text := 'Ventes Zelty du ' || to_char(p_day, 'DD/MM');
begin
  perform pg_advisory_xact_lock(hashtext('nuba-stock-out'));
  select out_from, reset_at into v_from, v_reset from public.stock_settings where id;
  if v_from is null or p_day < v_from then return 0; end if;
  for x in
    with per as (
      select a.article_key, u.product_id, sum(u.qty) as unit_qty
      from (select distinct l.article_key from public.sale_lines l where l.day = p_day) a
      cross join lateral public._sale_needs(a.article_key) u
      where u.state = 'ok' and u.product_id is not null and u.qty > 0
      group by a.article_key, u.product_id
    ), prods as (
      select per.product_id from per
      union
      select so.product_id from public.stock_out so where so.source = 'vente' and so.ref = p_day::text
    ), marks as (
      select pp.product_id, coalesce(public._last_count(pp.product_id), v_reset) as mark from prods pp
    ), t as (
      select per.product_id, sum(per.unit_qty * l.qty) as qty
      from per
      join marks mk on mk.product_id = per.product_id
      join public.sale_lines l on l.day = p_day and l.article_key = per.article_key and (mk.mark is null or l.sold_at > mk.mark)
      group by per.product_id
    )
    select mk.product_id, mk.mark, coalesce(t.qty, 0) as target, o.qty as done, o.mark as done_mark
    from marks mk
    left join t on t.product_id = mk.product_id
    left join public.stock_out o on o.source = 'vente' and o.ref = p_day::text and o.product_id = mk.product_id
  loop
    -- Un comptage fait depuis la dernière fois a déjà tout pris en compte : on repart de zéro après lui.
    v_base := case when x.done is not null and x.done_mark is not distinct from x.mark then x.done else 0 end;
    v_delta := round(x.target - v_base, 3);
    if abs(v_delta) >= 0.005 then
      select quantity into q from public.products where id = x.product_id for update;
      if found then
        perform public._move_stock(x.product_id, q - v_delta, 'vente',
          left(v_label || case when v_delta < 0 then ' (correction)' else '' end, 200), null);
        n := n + 1;
      end if;
    end if;
    if x.target = 0 then
      delete from public.stock_out where source = 'vente' and ref = p_day::text and product_id = x.product_id;
    elsif x.done is distinct from x.target or x.done_mark is distinct from x.mark then
      insert into public.stock_out (source, ref, product_id, day, qty, label, mark)
        values ('vente', p_day::text, x.product_id, p_day, x.target, v_label, x.mark)
      on conflict (source, ref, product_id) do update set qty = excluded.qty, day = excluded.day, label = excluded.label,
        mark = excluded.mark, updated_at = now();
    end if;
  end loop;
  return n;
end $$;

-- Garde les articles vendus d'un jour (le jour relu remplace le précédent), relie les nouveaux, puis sort du stock.
create or replace function public._sales_store(p_day date, p_items jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare
  it   jsonb;
  k    text;
  nm   text;
  kd   text;
  at   timestamptz;
  q    numeric;
  n    int := 0;
begin
  if p_day is null or jsonb_typeof(p_items) <> 'array' then return 0; end if;
  create temp table if not exists _sales_in (k text, at timestamptz, q numeric) on commit drop;
  delete from _sales_in where true;
  for it in select x from jsonb_array_elements(p_items) with ordinality e(x, i) where i <= 6000 loop
    continue when jsonb_typeof(it) <> 'object';
    k := left(btrim(coalesce(it ->> 'key', '')), 80);
    continue when k = '';
    nm := left(btrim(coalesce(it ->> 'name', '')), 120);
    kd := case it ->> 'kind' when 'menu' then 'menu' when 'option' then 'option' else 'dish' end;
    begin
      at := (left(it ->> 'at', 19))::timestamp at time zone 'Europe/Paris';
      q := (it ->> 'qty')::numeric;
    exception when others then
      continue;
    end;
    continue when at is null or q is null or q <= 0 or q > 10000;
    insert into public.sale_articles (key, name, kind, first_day, last_day)
      values (k, nm, kd, p_day, p_day)
    on conflict (key) do update set
      name = case when excluded.name <> '' then excluded.name else public.sale_articles.name end,
      first_day = least(public.sale_articles.first_day, excluded.first_day),
      last_day = greatest(public.sale_articles.last_day, excluded.last_day);
    insert into _sales_in values (k, date_trunc('minute', at), q);
    n := n + 1;
  end loop;
  delete from public.sale_lines where day = p_day;
  insert into public.sale_lines (day, article_key, sold_at, qty)
    select p_day, s.k, s.at, sum(s.q) from _sales_in s group by s.k, s.at;
  perform public._sale_autolink(a.key) from public.sale_articles a
    where not a.by_hand and a.menu_name is null and a.product_id is null and not a.ignored
      and exists (select 1 from public.sale_lines l where l.day = p_day and l.article_key = a.key);
  perform public._sales_apply(p_day);
  return n;
end $$;

-- ---------- La caisse rend compte (copie de la 0045, avec les articles) -----------------------------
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
          zelty       = case when zok then (r -> 'zelty') - 'diag' - 'items' else s.zelty end,
          yavin       = case when yok then (r -> 'yavin') - 'diag' else s.yavin end,
          error       = err,
          diag        = jsonb_strip_nulls(jsonb_build_object('zelty', r -> 'zelty' -> 'diag', 'yavin', r -> 'yavin' -> 'diag')),
          items       = case when zok and jsonb_typeof(r -> 'zelty' -> 'items') = 'array' then jsonb_array_length(r -> 'zelty' -> 'items') else s.items end
        where s.day = d;
      update public.cash_auto set
          zelty_ok_at = case when zok then now() else zelty_ok_at end,
          yavin_ok_at = case when yok then now() else yavin_ok_at end,
          zelty_error = case when zok then '' when coalesce(r -> 'zelty' ->> 'error', '') <> '' then left(r -> 'zelty' ->> 'error', 300) else zelty_error end,
          yavin_error = case when yok then '' when coalesce(r -> 'yavin' ->> 'error', '') <> '' then left(r -> 'yavin' ->> 'error', 300) else yavin_error end
        where id;
      perform public._cash_apply(d);
      -- 0052 : les articles vendus sortent du stock (une erreur ici ne touche pas à la caisse).
      if zok and jsonb_typeof(r -> 'zelty' -> 'items') = 'array' then
        begin
          perform public._sales_store(d, r -> 'zelty' -> 'items');
        exception when others then
          null;
        end;
      end if;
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
  -- 0045 : d'autres jours attendent (une lecture en échec n'est pas reprise ici : elle n'est plus « queued »).
  begin
    if exists (select 1 from public.cash_sync where status = 'queued' and tries < 5) then
      perform public._cash_kick();
    end if;
  exception when others then
    null;
  end;
end $$;

-- ---------- Chaque heure (copie de la 0040, avec les ventes) ------------------------------------------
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

  -- 0052 : les ventes des trois derniers jours, aujourd'hui compris (un article relié entre-temps compte aussi).
  v_from := greatest(s.out_from, today - 3);
  for x in
    select distinct l.day from public.sale_lines l where l.day >= v_from
    union
    select distinct so.day from public.stock_out so where so.source = 'vente' and so.day >= v_from
  loop
    n := n + public._sales_apply(x.day);
  end loop;
  return n;
end $$;

-- ---------- Inventaire (copie de la 0050) : les ventes d'après le comptage sont reprises à part ------------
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
    -- Ce qui a bougé depuis le comptage, sauf les ventes : celles d'après le comptage sont sorties à part (0052).
    select coalesce(sum(m.delta), 0) into v_since from public.stock_moves m
      where m.product_id = v_id and m.reason not in ('inventaire', 'vente') and m.done_at > v_at;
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

-- ---------- Pour l'écran -----------------------------------------------------------------------
-- Les ventes des derniers jours, article par article, et à quoi chacun est relié (toute l'équipe, code PIN compris).
create or replace function public.sales_overview(p_days int default 7) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 7), 1), 31);
  v_from date := public.service_day() - v_days;
begin
  if public.my_profile_id() is null then
    raise exception 'Connecte-toi d''abord.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'seen', exists (select 1 from public.cash_sync where items is not null) or exists (select 1 from public.sale_lines),
    'last_read', (select max(finished_at) from public.cash_sync where items is not null),
    'from', v_from,
    'days', coalesce((select jsonb_agg(jsonb_build_object('day', d.day, 'qty', d.qty) order by d.day desc)
                      from (select l.day, sum(l.qty) as qty from public.sale_lines l where l.day >= v_from group by l.day) d), '[]'),
    'articles', coalesce((
      select jsonb_agg(jsonb_build_object(
          'key', a.key, 'name', a.name, 'kind', a.kind, 'qty', s.qty, 'last_day', a.last_day,
          'menu_kind', a.menu_kind, 'menu_name', a.menu_name, 'product_id', a.product_id, 'per_sale', a.per_sale,
          'ignored', a.ignored, 'auto', a.auto,
          'state', case when a.ignored then 'ignore' when a.product_id is not null then 'produit'
                        when a.menu_name is not null then 'fiche' else 'a_relier' end,
          'problems', coalesce((select jsonb_agg(distinct u.problem) from public._sale_needs(a.key) u
                                where u.problem is not null and u.state not in ('a_relier', 'sans_produit')), '[]'))
        order by (a.menu_name is null and a.product_id is null and not a.ignored) desc, s.qty desc, a.name)
      from public.sale_articles a
      join (select l.article_key, sum(l.qty) as qty from public.sale_lines l where l.day >= v_from group by l.article_key) s
        on s.article_key = a.key), '[]'),
    -- Les ingrédients des fiches vendues sans produit du stock : à relier comme pour Mijote et les prestations.
    'unlinked', coalesce((
      select jsonb_agg(jsonb_build_object('ingredient', x.ingredient, 'unit', x.unit, 'labels', x.labels) order by x.ingredient)
      from (
        select min(g.ingredient) as ingredient, g.unit, jsonb_agg(distinct a.name) as labels
        from public.sale_articles a
        join (select distinct l.article_key from public.sale_lines l where l.day >= v_from) s on s.article_key = a.key
        cross join lateral public._needs_carte(a.menu_kind, a.menu_name, 1) g
        cross join lateral public._stock_match(g.ingredient, g.unit, g.qty) m
        where a.menu_name is not null and a.product_id is null and not a.ignored
          and g.problem is null and g.ingredient is not null and g.qty is not null and m.state = 'sans_produit'
        group by public._prod_key(g.ingredient), g.unit) x), '[]'),
    'moved', (select count(*) from public.stock_moves m where m.reason = 'vente' and m.done_at >= now() - make_interval(days => v_days)));
end $$;

-- Relier un article vendu (le gérant et le responsable des stocks) : 'fiche' (une portion par vente), 'produit'
-- (p_per_sale dans l'unité du stock, 1 par défaut), 'ignore' (pas suivi en stock) ou 'aucun' (le relier tout seul).
create or replace function public.set_sale_article(p_key text, p_target text, p_menu_kind text default null, p_menu_name text default null,
  p_product uuid default null, p_per_sale numeric default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  a public.sale_articles;
  n int := 0;
  d date;
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  select * into a from public.sale_articles where key = p_key for update;
  if not found then raise exception 'Article introuvable.' using errcode = 'P0001'; end if;
  if p_target = 'fiche' then
    if not exists (select 1 from public.menu_items i where i.kind = p_menu_kind and i.name = p_menu_name) then
      raise exception 'Fiche introuvable.' using errcode = 'P0001';
    end if;
    update public.sale_articles set menu_kind = p_menu_kind, menu_name = p_menu_name, product_id = null, per_sale = null,
      ignored = false, auto = false, by_hand = true, updated_by = public.my_profile_id(), updated_at = now() where key = p_key;
  elsif p_target = 'produit' then
    if not exists (select 1 from public.products x where x.id = p_product) then
      raise exception 'Produit introuvable.' using errcode = 'P0001';
    end if;
    if p_per_sale is not null and (p_per_sale <= 0 or p_per_sale >= 100000) then
      raise exception 'Indique la quantité du produit sortie à chaque vente.' using errcode = 'P0001';
    end if;
    update public.sale_articles set menu_kind = null, menu_name = null, product_id = p_product, per_sale = coalesce(p_per_sale, 1),
      ignored = false, auto = false, by_hand = true, updated_by = public.my_profile_id(), updated_at = now() where key = p_key;
  elsif p_target = 'ignore' then
    update public.sale_articles set menu_kind = null, menu_name = null, product_id = null, per_sale = null,
      ignored = true, auto = false, by_hand = true, updated_by = public.my_profile_id(), updated_at = now() where key = p_key;
  elsif p_target = 'aucun' then
    update public.sale_articles set menu_kind = null, menu_name = null, product_id = null, per_sale = null,
      ignored = false, auto = false, by_hand = false, updated_by = public.my_profile_id(), updated_at = now() where key = p_key;
    perform public._sale_autolink(p_key);
  else
    raise exception 'Choix inconnu.' using errcode = 'P0001';
  end if;
  -- Les ventes déjà lues de cet article suivent (trois derniers jours, comme chaque heure).
  for d in select distinct l.day from public.sale_lines l
           where l.article_key = p_key and l.day >= greatest((select out_from from public.stock_settings where id), public.service_day() - 3) loop
    n := n + public._sales_apply(d);
  end loop;
  return n;
end $$;

revoke all on function public._last_count(uuid), public._sale_needs(text), public._sale_autolink(text), public._sales_apply(date),
  public._sales_store(date, jsonb) from public, anon, authenticated;
revoke all on function public.cash_sync_done(jsonb) from public, anon, authenticated;
grant execute on function public.cash_sync_done(jsonb) to service_role;
revoke all on function public.stock_consume() from public, anon, authenticated;
grant execute on function public.count_stock(jsonb), public.sales_overview(int) to anon, authenticated;
revoke all on function public.set_sale_article(text, text, text, text, uuid, numeric) from public, anon;
grant execute on function public.set_sale_article(text, text, text, text, uuid, numeric) to authenticated;

commit;
