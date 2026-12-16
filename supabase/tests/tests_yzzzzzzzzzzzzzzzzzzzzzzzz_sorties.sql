-- Tests de la migration 0040 : sorties de stock (commandes Mijote, prestations) et prévision. Données inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
\set ines '''{"sub":"00000000-0000-0000-0000-000000000005"}'''
reset role;
reset request.headers;
-- Des tests plus haut ont relancé la 0035 (tâches planifiées) : on repasse la 0040, ce qui teste aussi la relance.
\ir ../migrations/0040_sorties_stock.sql
update public.profiles set active = true where email in ('theo@nuba.fr', 'ines@nuba.fr');
delete from public.profile_rights where area in ('stocks', 'evenements');
delete from public.stock_links where true;
delete from public.stock_out where true;
update public.stock_settings set out_from = public.service_day() - 1 where id;

create temp table t_out as select
  public.service_day() as today,
  null::uuid as p_semoule, null::uuid as p_citron, null::uuid as p_huile, null::uuid as p_fut, null::uuid as p_pois,
  null::uuid as e_past, null::uuid as e_next, null::uuid as e_devis, null::text as ticket;
grant select, update on t_out to anon, authenticated;

-- Le catalogue : produits suivis en stock, mercuriale Nuba, recettes Mijote et fiches de la carte.
insert into public.merc_products (key, name, category, supplier, unit, label)
  values ('pois chiches test sorties', 'Pois chiches test sorties', 'EPICERIE', 'Épicerie test', 'kg', 'PC test cuits')
  on conflict (key) do nothing;
insert into public.products (name, category, unit, quantity, threshold, target) values
  ('Semoule test sorties', 'Cuisine', 'kg', 20, 5, 25),
  ('Citron test sorties', 'Cuisine', 'pièce', 30, 0, null),
  ('Huile test sorties', 'Cuisine', 'bidon 5 L', 4, 1, null),
  ('Bière test sorties (fût)', 'Bar', 'fût', 3, 1, null),
  ('Pois chiches en boîte', 'Cuisine', 'kg', 10, 2, null);
update public.products set merc_key = 'pois chiches test sorties' where name = 'Pois chiches en boîte';
update t_out set
  p_semoule = (select id from public.products where name = 'Semoule test sorties'),
  p_citron = (select id from public.products where name = 'Citron test sorties'),
  p_huile = (select id from public.products where name = 'Huile test sorties'),
  p_fut = (select id from public.products where name = 'Bière test sorties (fût)'),
  p_pois = (select id from public.products where name = 'Pois chiches en boîte');

insert into public.merc_recipes (brand, name, category, portions, role) values
  ('comptoir', 'Taboulé test sorties', 'ENTREE', 10, ''),
  ('comptoir', 'Riz test sorties', 'BASE', 10, 'BASE'),
  ('comptoir', 'Poulet test sorties', 'PROTEINE', 10, 'PROTEINE');
insert into public.merc_lines (brand, recipe, position, ingredient, quantity, unit, loss) values
  ('comptoir', 'Taboulé test sorties', 1, 'Semoule test sorties', 800, 'g', 0.05),
  ('comptoir', 'Taboulé test sorties', 2, 'Citron test sorties', 5, 'pièce', 0),
  ('comptoir', 'Riz test sorties', 1, 'Semoule test sorties', 1000, 'g', 0),
  ('comptoir', 'Poulet test sorties', 1, 'Haut de cuisse test sorties', 1500, 'g', 0);
insert into public.merc_orders (brand, position, day, formula, dish, portions, factors) values
  ('comptoir', 901, (select today - 2 from t_out), 'Avant', 'Taboulé test sorties', 100, '{}'),
  ('comptoir', 902, (select today - 1 from t_out), 'Midi', 'Taboulé test sorties', 20, '{}'),
  ('comptoir', 903, (select today - 1 from t_out), 'Sur mesure', 'Riz test sorties + Poulet test sorties', 10, '{"BASE": 0.5, "PROTEINE": 1}'),
  ('comptoir', 904, (select today + 2 from t_out), 'Midi', 'Taboulé test sorties', 10, '{}'),
  ('comptoir', 905, (select today + 2 from t_out), 'Midi', 'Plat inconnu test sorties', 5, '{}');

insert into public.menu_items (kind, name, position, category, status, portions, yield_qty, yield_unit, recipe_unit) values
  ('preparation', 'Houmous test sorties', 901, 'Sauces', 'OK', 1, 2, 'kg', 'g'),
  ('plat', 'Assiette mezze test sorties', 901, 'Plats', 'OK', 1, null, '', ''),
  ('boisson', 'Demi blonde test sorties', 901, 'Bières', 'OK', 1, null, '', '');
insert into public.menu_lines (kind, recipe, position, ingredient, quantity, unit, loss, gross) values
  ('preparation', 'Houmous test sorties', 1, 'PC test cuits', 1500, 'g', 0, null),
  ('preparation', 'Houmous test sorties', 2, 'Huile d''olive test sorties', 100, 'ml', 0, null),
  ('preparation', 'Houmous test sorties', 3, 'Citron test sorties', 2, 'pièce', 0, null),
  ('plat', 'Assiette mezze test sorties', 1, 'Houmous test sorties', 150, 'g', 0, null),
  ('plat', 'Assiette mezze test sorties', 2, 'Pain pita test sorties', 1, 'pièce', 0, null),
  ('boisson', 'Demi blonde test sorties', 1, 'Bière blonde test sorties', 25, 'cl', 0, 25);

insert into public.events (kind, title, day, status) values
  ('exterieur', 'Traiteur Garnier test', (select today - 1 from t_out), 'confirme'),
  ('privatisation', 'Privatisation Roche test', (select today + 3 from t_out), 'confirme'),
  ('privatisation', 'Privatisation Devis test', (select today + 3 from t_out), 'devis');
update t_out set
  e_past = (select id from public.events where title = 'Traiteur Garnier test'),
  e_next = (select id from public.events where title = 'Privatisation Roche test'),
  e_devis = (select id from public.events where title = 'Privatisation Devis test');

-- 1. Le menu d'une prestation : seuls le gérant et un responsable qui a l'accès « Événements »
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.save_event_menu((select e_past from t_out), '[]'); raise exception 'TEST: un équipier a écrit un menu';
  exception when insufficient_privilege then null; end;
  begin perform public.set_stock_link('Pain pita test sorties', null, null, '', true); raise exception 'TEST: un équipier a relié un ingrédient';
  exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims = :ines;
do $$ begin
  begin perform public.save_event_menu((select e_past from t_out), '[]'); raise exception 'TEST: une responsable sans l''accès a écrit un menu';
  exception when insufficient_privilege then null; end;
  begin perform public.set_stock_link('Pain pita test sorties', null, null, '', true); raise exception 'TEST: une responsable sans l''accès a relié un ingrédient';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
insert into public.profile_rights (profile_id, area) select id, 'evenements' from public.profiles where email = 'ines@nuba.fr';
set role authenticated;
set request.jwt.claims = :ines;
do $$
declare
  t t_out := (select t_out from t_out);
begin
  begin perform public.save_event_menu(t.e_past, '[{"source":"carte","kind":"plat","name":"Assiette mezze test sorties","qty":0}]');
    raise exception 'TEST: quantité nulle';
  exception when raise_exception then null; end;
  begin perform public.save_event_menu(t.e_past, '[{"source":"ailleurs","name":"Assiette mezze test sorties","qty":3}]');
    raise exception 'TEST: source inconnue';
  exception when raise_exception then null; end;
  begin perform public.save_event_menu(gen_random_uuid(), '[]'); raise exception 'TEST: événement inconnu';
  exception when raise_exception then null; end;
  assert public.save_event_menu(t.e_past, jsonb_build_array(
    jsonb_build_object('source', 'carte', 'kind', 'plat', 'name', ' Assiette mezze test sorties ', 'qty', '40'),
    jsonb_build_object('source', 'carte', 'kind', 'boisson', 'name', 'Demi blonde test sorties', 'qty', 100))) = 2, 'deux lignes au menu';
  assert (select string_agg(name || ':' || qty, ',' order by position) from public.event_menu where event_id = t.e_past)
    = 'Assiette mezze test sorties:40,Demi blonde test sorties:100', 'menu enregistré tel quel';
  perform public.save_event_menu(t.e_next, jsonb_build_array(
    jsonb_build_object('source', 'carte', 'kind', 'plat', 'name', 'Assiette mezze test sorties', 'qty', 20),
    jsonb_build_object('source', 'comptoir', 'name', 'Taboulé test sorties', 'qty', 30)));
  perform public.save_event_menu(t.e_devis, '[{"source":"carte","kind":"plat","name":"Assiette mezze test sorties","qty":500}]');
end $$;
reset role;

-- 2. Ce que demande une prestation : préparation décomposée, ingrédients sans produit et unités à régler
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  t t_out := (select t_out from t_out);
  n jsonb := public.event_stock_needs(t.e_past);
  pois jsonb := (select e from jsonb_array_elements(n) e where e ->> 'ingredient' = 'PC test cuits');
  citron jsonb := (select e from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Citron test sorties');
begin
  -- 40 assiettes × 150 g de houmous = 6 kg = 3 fois la fiche (rendement 2 kg).
  assert (pois ->> 'qty')::numeric = 4500 and pois ->> 'unit' = 'g' and (pois ->> 'stock_qty')::numeric = 4.5
    and (pois ->> 'product_id')::uuid = t.p_pois, 'pois chiches retrouvés par l''étiquette de la mercuriale : ' || pois::text;
  assert (citron ->> 'stock_qty')::numeric = 6 and (citron ->> 'product_id')::uuid = t.p_citron, 'citrons à la pièce : ' || citron::text;
  assert exists (select 1 from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Pain pita test sorties' and e ->> 'state' = 'sans_produit'), 'pain pita sans produit';
  assert exists (select 1 from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Huile d''olive test sorties' and e ->> 'state' = 'sans_produit'), 'huile pas encore reliée';
  assert exists (select 1 from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Bière blonde test sorties' and e ->> 'state' = 'sans_produit'), 'bière pas encore reliée';
end $$;
reset role;

-- 3. Relier : la bière au fût (30 L), l'huile au bidon (5 L) ; le pain pita n'est pas suivi
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare
  t t_out := (select t_out from t_out);
  n jsonb;
begin
  perform public.set_stock_link('Bière blonde test sorties', t.p_fut);
  n := public.event_stock_needs(t.e_past);
  assert exists (select 1 from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Bière blonde test sorties' and e ->> 'state' = 'unite'
                 and e ->> 'problem' like 'Bière test sorties (fût) : ml dans les fiches, « fût » en stock%'), 'fût : unité à régler : ' || n::text;
  begin perform public.set_stock_link('Bière blonde test sorties', t.p_fut, 30000, 'litres'); raise exception 'TEST: équivalence sans unité';
  exception when raise_exception then null; end;
  perform public.set_stock_link('Bière blonde test sorties', t.p_fut, 30000, 'ml');
  perform public.set_stock_link(' Huile d''olive TEST sorties ', t.p_huile, 5000, 'ml');
  perform public.set_stock_link('Pain pita test sorties', null, null, '', true);
  assert (select product_id is null from public.stock_links where ingredient_key = 'pain pita test sorties'), 'pain pita : pas suivi';
  assert (select updated_by from public.stock_links where ingredient_key = 'huile d olive test sorties') = public.my_profile_id(), 'on sait qui a relié';
  n := public.event_stock_needs(t.e_past);
  assert (select (e ->> 'stock_qty')::numeric from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Bière blonde test sorties') = round(25000 / 30000.0, 3),
    '100 demis = 25 L, soit 0,833 fût : ' || n::text;
  assert (select (e ->> 'stock_qty')::numeric from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Huile d''olive test sorties') = 0.06, '300 ml = 0,06 bidon';
  assert (select e ->> 'state' from jsonb_array_elements(n) e where e ->> 'ingredient' = 'Pain pita test sorties') = 'ignore', 'pain pita ignoré';
end $$;
reset role;

-- 4. Prévision : commandes Mijote et prestations confirmées des prochains jours (iPad compris)
set request.jwt.claims = :boss;
update t_out set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad cuisine sorties')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare
  tok text := (public.claim_kiosk((select ticket from t_out))) ->> 'token';
  hugo uuid := (select (e ->> 'id')::uuid from jsonb_array_elements(public.kiosk_team(tok)) e where e ->> 'first_name' = 'Hugo');
begin
  update t_out set ticket = (public.kiosk_login(tok, hugo, '8642')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_out))::text, false) \gset ignore_
do $$
declare
  t t_out := (select t_out from t_out);
  o jsonb := public.stock_outlook(7);
  sem jsonb := (select e from jsonb_array_elements(o -> 'products') e where (e ->> 'id')::uuid = t.p_semoule);
  pois jsonb := (select e from jsonb_array_elements(o -> 'products') e where (e ->> 'id')::uuid = t.p_pois);
begin
  -- Semoule : commande Mijote dans deux jours (10 taboulés : 840 g) et prestation dans trois jours (30 taboulés : 2520 g).
  assert (sem ->> 'qty')::numeric = 3.36, 'semoule à venir : ' || coalesce(sem::text, o::text);
  assert jsonb_array_length(sem -> 'by') = 2 and sem -> 'by' -> 0 ->> 'label' = 'Mijote Comptoir Méditerranéen'
    and sem -> 'by' -> 1 ->> 'label' = 'Privatisation Roche test', 'détail par commande : ' || sem::text;
  assert (pois ->> 'qty')::numeric = 2.25, '20 assiettes : 2,25 kg de pois chiches (la prestation en devis ne compte pas) : ' || coalesce(pois::text, o::text);
  assert exists (select 1 from jsonb_array_elements(o -> 'problems') e where e ->> 'text' = 'Pas de fiche « Plat inconnu test sorties »'), 'fiche manquante signalée';
  assert not exists (select 1 from jsonb_array_elements(o -> 'unlinked') e where e ->> 'ingredient' = 'Pain pita test sorties'), 'l''ingrédient pas suivi ne revient pas';
  assert not exists (select 1 from jsonb_array_elements(o -> 'sources') e where e ->> 'label' = 'Privatisation Devis test'), 'un devis n''est pas compté';
  assert (o ->> 'out_from')::date = t.today - 1, 'jour de départ des sorties';
  assert (o ->> 'moved')::int > 0, 'la prévision dit que des quantités ont bougé : ' || (o ->> 'moved');
  assert (public.stock_outlook(7) ->> 'moved')::int = 0, 'une deuxième lecture ne bouge plus rien';
  -- Ouvrir Stocks a aussi sorti les jours terminés.
  assert (select count(*) from public.stock_out where source = 'prestation') > 0 and (select count(*) from public.stock_links) >= 3,
    'l''iPad lit ce qui est sorti et les ingrédients reliés';
  begin perform public.set_stock_link('Pain pita test sorties', null); raise exception 'TEST: l''iPad a relié un ingrédient';
  exception when insufficient_privilege then null; end;
  begin perform public.save_event_menu(t.e_next, '[]'); raise exception 'TEST: l''iPad a écrit un menu';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
reset role;

-- 5. Les sorties des jours terminés (la prévision du point 4 les a lancées)
do $$
declare
  t t_out := (select t_out from t_out);
begin
  -- Mijote hier : 20 taboulés (1680 g de semoule, 10 citrons) et 10 plats sur mesure (base × 0,5 : 500 g).
  -- La commande d'avant-hier est avant le départ des sorties : pas comptée.
  assert (select quantity from public.products where id = t.p_semoule) = 17.82, 'semoule : 20 − 2,18 kg';
  -- Citrons : 10 (Mijote) + 6 (houmous de la prestation d'hier).
  assert (select quantity from public.products where id = t.p_citron) = 14, 'citrons : 30 − 16';
  assert (select quantity from public.products where id = t.p_pois) = 5.5, 'pois chiches : 10 − 4,5';
  assert (select quantity from public.products where id = t.p_fut) = 2.17, 'bière : 3 − 0,83 fût';
  assert (select quantity from public.products where id = t.p_huile) = 3.94, 'huile : 4 − 0,06 bidon';
  assert (select count(*) from public.stock_moves where product_id = t.p_citron and reason = 'mijote'
          and note = 'Mijote · Comptoir Méditerranéen, livraison du ' || to_char(t.today - 1, 'DD/MM')) = 1, 'mouvement Mijote noté';
  assert (select count(*) from public.stock_moves where product_id = t.p_citron and reason = 'prestation'
          and note = 'Prestation · Traiteur Garnier test (' || to_char(t.today - 1, 'DD/MM') || ')') = 1, 'mouvement de la prestation noté';
  assert (select qty from public.stock_out where source = 'mijote' and ref = 'comptoir|' || (t.today - 1)::text and product_id = t.p_semoule) = 2.18,
    'ce qui est sorti est gardé';
  -- Une deuxième fois : rien ne bouge.
  perform public.stock_consume();
  assert (select quantity from public.products where id = t.p_semoule) = 17.82 and (select quantity from public.products where id = t.p_citron) = 14,
    'relancer ne sort rien de plus';
  assert (select count(*) from public.stock_moves where product_id = t.p_citron and reason in ('mijote', 'prestation')) = 2, 'pas de mouvement en double';
end $$;

-- 6. Le fichier corrige une commande, une prestation est annulée : le stock suit
do $$
declare
  t t_out := (select t_out from t_out);
begin
  update public.merc_orders set portions = 10 where brand = 'comptoir' and position = 902;
  update public.events set status = 'annule' where id = t.e_past;
  perform public.stock_consume();
  -- Semoule : 840 + 500 g au lieu de 2180 g ; citrons : 5 (Mijote), la prestation rend ses 6.
  assert (select quantity from public.products where id = t.p_semoule) = 18.66, 'semoule rendue : 17,82 + 0,84';
  assert (select quantity from public.products where id = t.p_citron) = 25, 'citrons : 14 + 5 + 6';
  assert (select quantity from public.products where id = t.p_pois) = 10 and (select quantity from public.products where id = t.p_fut) = 3, 'la prestation annulée rend tout';
  assert not exists (select 1 from public.stock_out where source = 'prestation' and ref = t.e_past::text), 'plus rien de sorti pour elle';
  assert (select count(*) from public.stock_moves where product_id = t.p_semoule and note like '%(correction)') = 1, 'correction notée';
end $$;

-- 7. Lecture : rien pour un inconnu ; droits des fonctions
set role anon;
set request.jwt.claims = '';
do $$ begin
  assert (select count(*) from public.stock_out) = 0 and (select count(*) from public.stock_links) = 0
     and (select count(*) from public.event_menu) = 0 and (select count(*) from public.stock_settings) = 0, 'un inconnu ne lit rien';
  begin perform public.stock_outlook(7); raise exception 'TEST: un inconnu a lu la prévision';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ begin
  assert not has_function_privilege('authenticated', 'public.stock_consume()', 'execute'), 'stock_consume : base seulement';
  assert not has_function_privilege('authenticated', 'public._stock_apply(text, text, date, text, boolean)', 'execute'), '_stock_apply : base seulement';
  assert not has_function_privilege('anon', 'public.set_stock_link(text, uuid, numeric, text, boolean)', 'execute'), 'pas de lien par code PIN';
  assert not has_function_privilege('anon', 'public.save_event_menu(uuid, jsonb)', 'execute'), 'pas de menu par code PIN';
  assert has_function_privilege('anon', 'public.stock_outlook(integer)', 'execute'), 'prévision lisible sur l''iPad';
  assert not has_table_privilege('authenticated', 'public.stock_out', 'insert') and not has_table_privilege('authenticated', 'public.stock_links', 'update')
     and not has_table_privilege('authenticated', 'public.event_menu', 'delete'), 'écritures par les fonctions seulement';
end $$;

-- 8. Relance de la 0040 : réglages et liens gardés
\ir ../migrations/0040_sorties_stock.sql
do $$ begin
  assert (select out_from from public.stock_settings) = public.service_day() - 1, 'le jour de départ ne bouge pas';
  assert (select count(*) from public.stock_links where ingredient_key in ('pain pita test sorties', 'huile d olive test sorties', 'biere blonde test sorties')) = 3, 'liens gardés';
end $$;
insert into public.stock_moves (product_id, delta, quantity_after, reason) select p_citron, 0, 25, 'vente' from t_out;

-- Ménage : la suite des tests ne voit pas ces données.
delete from public.event_menu where true;
delete from public.events where title like '%test' and title in ('Traiteur Garnier test', 'Privatisation Roche test', 'Privatisation Devis test');
delete from public.merc_orders where position between 901 and 905 and brand = 'comptoir';
delete from public.merc_recipes where name like '% test sorties';
delete from public.menu_items where name like '% test sorties';
delete from public.stock_links where true;
delete from public.stock_out where true;
delete from public.products where name in ('Semoule test sorties', 'Citron test sorties', 'Huile test sorties', 'Bière test sorties (fût)', 'Pois chiches en boîte');
delete from public.merc_products where key = 'pois chiches test sorties';
delete from public.profile_rights where area = 'evenements';
