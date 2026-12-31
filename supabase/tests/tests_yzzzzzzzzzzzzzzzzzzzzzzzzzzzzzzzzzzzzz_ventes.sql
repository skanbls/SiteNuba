-- Tests de la migration 0052 : les ventes Zelty font baisser le stock. Données inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
\ir ../migrations/0052_ventes_stock.sql
\ir ../migrations/0052_ventes_stock.sql

update public.profiles set active = true, role = 'responsable' where email = 'theo@nuba.fr';
insert into public.profile_rights (profile_id, area) select id, 'stocks' from public.profiles where email = 'theo@nuba.fr' on conflict do nothing;
update public.stock_settings set out_from = public.service_day() - 3, reset_at = null where id;
insert into public.products (name, category, unit, quantity, threshold) values
  ('Pain vente test', 'Cuisine', 'pièce', 100, 0), ('Steak vente test', 'Cuisine', 'kg', 10, 0), ('Soda vente test', 'Bar', 'bouteille', 48, 0);
insert into public.menu_items (kind, name, position, portions) values ('plat', 'Burger vente test', 9001, 1);
insert into public.menu_lines (kind, recipe, position, ingredient, quantity, unit) values
  ('plat', 'Burger vente test', 1, 'Pain vente test', 1, 'pièce'),
  ('plat', 'Burger vente test', 2, 'Steak vente test', 150, 'g');

create function pg_temp.q(p text) returns numeric language sql as $$ select quantity from public.products where name = p $$;
create function pg_temp.at(p_day date, p_hm text) returns text language sql as $$ select p_day::text || ' ' || p_hm $$;
create function pg_temp.item(p_key text, p_name text, p_at text, p_qty numeric, p_kind text default 'dish') returns jsonb language sql as $$
  select jsonb_build_object('key', p_key, 'name', p_name, 'kind', p_kind, 'at', p_at, 'qty', p_qty) $$;

-- Hier : 3 burgers et 2 sodas à midi, un article inconnu, une formule sans détail.
do $$
declare d date := public.service_day() - 1;
begin
  perform public._sales_store(d, jsonb_build_array(
    pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(d, '12:10'), 2),
    pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(d, '13:05'), 1),
    pg_temp.item('z:d:102', 'Soda vente test', pg_temp.at(d, '12:10'), 2),
    pg_temp.item('z:d:103', 'Article inconnu test', pg_temp.at(d, '12:30'), 1),
    pg_temp.item('z:m:104', 'Formule vente test', pg_temp.at(d, '12:30'), 1, 'menu'),
    jsonb_build_object('key', '', 'qty', 1), jsonb_build_object('key', 'z:d:105', 'at', 'pas une date', 'qty', 1)));
  assert (select menu_kind = 'plat' and menu_name = 'Burger vente test' and auto from public.sale_articles where key = 'z:d:101'), 'burger relié à sa fiche';
  assert (select product_id = (select id from public.products where name = 'Soda vente test') and per_sale = 1 and auto
          from public.sale_articles where key = 'z:d:102'), 'soda relié au produit, une bouteille par vente';
  assert (select menu_name is null and product_id is null and not ignored from public.sale_articles where key = 'z:d:103'), 'inconnu : à relier';
  assert (select menu_name is null and product_id is null from public.sale_articles where key = 'z:m:104'), 'une formule n''est pas reliée toute seule';
  assert not exists (select 1 from public.sale_articles where key = 'z:d:105'), 'ligne illisible laissée';
  assert pg_temp.q('Pain vente test') = 97 and pg_temp.q('Steak vente test') = 9.55 and pg_temp.q('Soda vente test') = 46,
    format('sorties : pain %s, steak %s, soda %s', pg_temp.q('Pain vente test'), pg_temp.q('Steak vente test'), pg_temp.q('Soda vente test'));
  assert (select count(*) from public.stock_moves m join public.products p on p.id = m.product_id
          where p.name like '% vente test' and m.reason = 'vente' and m.note = 'Ventes Zelty du ' || to_char(d, 'DD/MM')) = 3, 'trois sorties « vente »';
  -- Relire le même jour ne change rien ; un burger de plus ne sort que la différence.
  perform public._sales_store(d, jsonb_build_array(
    pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(d, '12:10'), 2),
    pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(d, '13:05'), 1),
    pg_temp.item('z:d:102', 'Soda vente test', pg_temp.at(d, '12:10'), 2),
    pg_temp.item('z:d:103', 'Article inconnu test', pg_temp.at(d, '12:30'), 1),
    pg_temp.item('z:m:104', 'Formule vente test', pg_temp.at(d, '12:30'), 1, 'menu')));
  assert pg_temp.q('Pain vente test') = 97 and pg_temp.q('Soda vente test') = 46, 'relu : rien ne bouge';
  perform public._sales_store(d, jsonb_build_array(
    pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(d, '12:10'), 3),
    pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(d, '13:05'), 1),
    pg_temp.item('z:d:102', 'Soda vente test', pg_temp.at(d, '12:10'), 2),
    pg_temp.item('z:d:103', 'Article inconnu test', pg_temp.at(d, '12:30'), 1),
    pg_temp.item('z:m:104', 'Formule vente test', pg_temp.at(d, '12:30'), 1, 'menu')));
  assert pg_temp.q('Pain vente test') = 96 and pg_temp.q('Steak vente test') = 9.4, 'un burger de plus';
  assert (select qty from public.stock_out so join public.products p on p.id = so.product_id
          where so.source = 'vente' and so.ref = d::text and p.name = 'Pain vente test') = 4, 'gardé dans stock_out';
  -- Avant le début des sorties : rien.
  perform public._sales_store(public.service_day() - 10, jsonb_build_array(pg_temp.item('z:d:101', 'Burger vente test', pg_temp.at(public.service_day() - 10, '12:00'), 5)));
  assert pg_temp.q('Pain vente test') = 96, 'avant out_from : rien ne sort';
end $$;

-- Aujourd'hui : le pain est compté au milieu du service ; seules les ventes d'après le comptage sortent.
do $$
declare
  d    date := public.service_day();
  bef  text := to_char((now() - interval '30 minutes') at time zone 'Europe/Paris', 'YYYY-MM-DD HH24:MI');
  aft  text := to_char((now() + interval '3 minutes') at time zone 'Europe/Paris', 'YYYY-MM-DD HH24:MI');
  pain uuid := (select id from public.products where name = 'Pain vente test');
begin
  perform public._sales_store(d, jsonb_build_array(pg_temp.item('z:d:101', 'Burger vente test', bef, 2)));
  assert pg_temp.q('Pain vente test') = 94, 'deux burgers avant le comptage';
  -- Une vente sortie entre le comptage et l'enregistrement n'est pas rajoutée par l'inventaire.
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000002"}', true);
  perform public.count_stock(jsonb_build_array(jsonb_build_object('id', pain, 'quantity', 50, 'at', now() - interval '10 minutes')));
  assert pg_temp.q('Pain vente test') = 50, 'compté 50 : ' || pg_temp.q('Pain vente test');
  -- Relecture : les ventes d'avant le comptage ne ressortent pas ; une vente d'après sort.
  perform public._sales_store(d, jsonb_build_array(pg_temp.item('z:d:101', 'Burger vente test', bef, 2), pg_temp.item('z:d:101', 'Burger vente test', aft, 1)));
  assert pg_temp.q('Pain vente test') = 49, 'après le comptage : une seule sortie, ' || pg_temp.q('Pain vente test');
  assert pg_temp.q('Steak vente test') = 8.95, 'le steak (pas compté) suit toutes les ventes du jour : ' || pg_temp.q('Steak vente test');
  perform public._sales_store(d, jsonb_build_array(pg_temp.item('z:d:101', 'Burger vente test', bef, 2), pg_temp.item('z:d:101', 'Burger vente test', aft, 1)));
  assert pg_temp.q('Pain vente test') = 49 and pg_temp.q('Steak vente test') = 8.95, 'relu : rien ne bouge';
  -- Une sortie « vente » notée après l'heure du comptage n'est pas rajoutée par l'inventaire.
  perform public.count_stock(jsonb_build_array(jsonb_build_object('id', pain, 'quantity', 40, 'at', now() - interval '1 second')));
  assert pg_temp.q('Pain vente test') = 40, 'recompté 40 : ' || pg_temp.q('Pain vente test');
end $$;

-- La caisse rend compte avec les articles : gardés à part, pas dans la fermeture.
do $$
declare d date := public.service_day() - 2;
begin
  insert into public.cash_sync (day, status) values (d, 'running') on conflict (day) do update set status = 'running';
  perform public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(jsonb_build_object('day', d,
    'zelty', jsonb_build_object('ok', true, 'ca_ttc', 12, 'payments', '[]'::jsonb,
                                'items', jsonb_build_array(pg_temp.item('z:d:102', 'Soda vente test', pg_temp.at(d, '19:00'), 4))),
    'yavin', jsonb_build_object('ok', false, 'skipped', true)))));
  assert (select items = 1 and not (zelty ? 'items') from public.cash_sync where day = d), 'articles comptés, pas gardés dans la caisse';
  assert (select sum(qty) from public.sale_lines where day = d) = 4, 'ventes gardées';
  assert pg_temp.q('Soda vente test') = 42, 'soda : ' || pg_temp.q('Soda vente test');
end $$;

-- Relier un article : le responsable des stocks, pas l'équipe ni le code PIN.
set role anon;
do $$ begin
  begin perform public.set_sale_article('z:d:103', 'ignore'); raise exception 'TEST: anon a relié un article';
  exception when insufficient_privilege then null; end;
  begin perform public.sales_overview(7); raise exception 'TEST: anon sans code a lu les ventes';
  exception when insufficient_privilege then null; end;
end $$;
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.sales_overview(7);
  assert (r ->> 'seen')::boolean, 'la fonction rend les articles';
  assert (select a ->> 'state' from jsonb_array_elements(r -> 'articles') a where a ->> 'key' = 'z:d:103') = 'a_relier', 'à relier';
  assert (select a ->> 'key' from jsonb_array_elements(r -> 'articles') a limit 1) in ('z:d:103', 'z:m:104'), 'les articles à relier d''abord';
  assert (select a ->> 'state' from jsonb_array_elements(r -> 'articles') a where a ->> 'key' = 'z:d:101') = 'fiche', 'burger : fiche';
  -- L'inconnu est un demi-soda : la vente d'hier sort.
  perform public.set_sale_article('z:d:103', 'produit', null, null, (select id from public.products where name = 'Soda vente test'), 0.5);
end $$;
reset role;
do $$ begin
  assert pg_temp.q('Soda vente test') = 41.5, 'demi-soda sorti : ' || pg_temp.q('Soda vente test');
  assert (select by_hand and not auto from public.sale_articles where key = 'z:d:103'), 'relié à la main';
end $$;
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  -- Pas suivi : la sortie est rendue ; une fiche inconnue est refusée.
  perform public.set_sale_article('z:d:103', 'ignore');
  begin perform public.set_sale_article('z:d:103', 'fiche', 'plat', 'Fiche qui n''existe pas'); raise exception 'TEST: fiche inconnue acceptée';
  exception when sqlstate 'P0001' then null; end;
  perform public.set_sale_article('z:m:104', 'fiche', 'plat', 'Burger vente test');
end $$;
reset role;
do $$ begin
  assert pg_temp.q('Soda vente test') = 42, 'pas suivi : rendu (correction), ' || pg_temp.q('Soda vente test');
  assert exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id
                 where p.name = 'Soda vente test' and m.reason = 'vente' and m.note like '%(correction)'), 'noté « correction »';
  assert pg_temp.q('Steak vente test') = 8.8, 'la formule reliée au burger sort : ' || pg_temp.q('Steak vente test');
end $$;
-- Un membre de l'équipe sans les stocks ne relie pas.
delete from public.profile_rights where area = 'stocks' and profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.set_sale_article('z:d:103', 'aucun'); raise exception 'TEST: sans droit, a relié un article';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
-- Chaque heure : stock_consume repasse les ventes sans rien changer quand rien n'a bougé.
do $$
declare before numeric := pg_temp.q('Steak vente test');
begin
  perform public.stock_consume();
  assert pg_temp.q('Steak vente test') = before, 'stock_consume : rien ne bouge';
  assert not has_function_privilege('anon', 'public._sales_apply(date)', 'execute'), 'fonctions internes fermées';
  assert has_function_privilege('anon', 'public.sales_overview(integer)', 'execute'), 'ventes lisibles sur l''iPad (code PIN)';
  assert not has_function_privilege('anon', 'public.set_sale_article(text, text, text, text, uuid, numeric)', 'execute'), 'pas relié par code PIN';
  assert not has_function_privilege('authenticated', 'public.cash_sync_done(jsonb)', 'execute'), 'cash_sync_done : clé de service';
end $$;

-- Nettoyage
delete from public.cash_sync where day = public.service_day() - 2;
delete from public.cash_closings where day = public.service_day() - 2 and status = 'draft';
delete from public.stock_out where source = 'vente';
delete from public.sale_articles where key like 'z:%:10_';
delete from public.stock_moves where product_id in (select id from public.products where name like '% vente test');
delete from public.menu_items where name = 'Burger vente test';
delete from public.products where name like '% vente test';
