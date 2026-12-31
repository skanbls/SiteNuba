-- Tests de la migration 0050 : l'inventaire et les livraisons s'accordent, sans doublon (comptes justes, heure du comptage,
-- bon validé ou corrigé après l'inventaire, sorties Mijote, factures). Fournisseurs, produits et quantités inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- On repasse la 0050 deux fois : elle se relance sans risque.
\ir ../migrations/0050_inventaire_juste.sql
\ir ../migrations/0050_inventaire_juste.sql
update public.profiles set active = true, role = 'responsable' where email = 'theo@nuba.fr';
delete from public.deliveries where true;
delete from public.stock_out where true;
update public.stock_settings set out_from = public.service_day() - 3 where id;
insert into public.suppliers (name) values ('Grossiste Inventaire Test');
insert into public.merc_products (key, name, category, supplier, unit, position) values
  ('farine test inv', 'Farine test inv', 'EPICERIE', 'Grossiste Inventaire Test', 'kg', 1),
  ('huile test inv', 'Huile test inv', 'EPICERIE', 'Grossiste Inventaire Test', 'L', 2),
  ('sucre test inv', 'Sucre test inv', 'EPICERIE', 'Grossiste Inventaire Test', 'kg', 3),
  ('semoule test inv', 'Semoule test inv', 'EPICERIE', 'Grossiste Inventaire Test', 'kg', 4),
  ('riz test inv', 'Riz test inv', 'EPICERIE', 'Grossiste Inventaire Test', 'kg', 5);
select count(public._stock_from_merc(k)) from unnest(array['farine test inv', 'huile test inv', 'sucre test inv', 'semoule test inv', 'riz test inv']) k \gset ignore_
update public.products set quantity = case merc_key when 'farine test inv' then 10 when 'huile test inv' then 5 when 'sucre test inv' then 4
                                                    when 'semoule test inv' then 20 else 8 end, counted_at = null
  where merc_key like '%test inv';
create temp table t_inv (k text primary key, id uuid);
grant select, insert, update on t_inv to anon, authenticated;
insert into t_inv select split_part(merc_key, ' ', 1), id from public.products where merc_key like '%test inv';

create function pg_temp.p(k text) returns uuid language sql as $$ select id from t_inv where t_inv.k = $1 $$;
create function pg_temp.q(k text) returns numeric language sql as $$
  select quantity from public.products where id = (select id from t_inv where t_inv.k = $1)
$$;
create function pg_temp.c(k text, q numeric, at timestamptz) returns jsonb language sql as $$
  select jsonb_build_object('id', (select id from t_inv where t_inv.k = $1), 'quantity', q, 'at', at)
$$;
-- Un bon de livraison arrivé à p_at (photo du bon), pas encore validé. Lignes : [nom court, quantité, unité].
create function pg_temp.bon(p_no text, p_at timestamptz, p_lines jsonb) returns uuid language plpgsql as $$
declare v uuid; l jsonb; n int := 0;
begin
  insert into public.deliveries (supplier_id, supplier_name, bl_number, bl_date, scan_status, auto_off, created_at)
    values ((select id from public.suppliers where name = 'Grossiste Inventaire Test'), 'Grossiste Inventaire Test', p_no,
            ((p_at at time zone 'Europe/Paris') - interval '5 hours')::date, 'done', true, p_at)
    returning id into v;
  for l in select value from jsonb_array_elements(p_lines) loop
    n := n + 1;
    insert into public.delivery_lines (delivery_id, position, label, product_id, quantity, unit, unit_price, source)
      values (v, n, upper(l ->> 0) || ' TEST INV', (select id from t_inv where k = l ->> 0), (l ->> 1)::numeric, l ->> 2, 1, 'scan');
  end loop;
  insert into t_inv values ('bon ' || p_no, v);
  return v;
end $$;
create function pg_temp.ligne(p_no text, k text) returns uuid language sql as $$
  select l.id from public.delivery_lines l where l.delivery_id = (select id from t_inv where t_inv.k = 'bon ' || p_no)
    and l.label = upper(k) || ' TEST INV'
$$;

-- 1. Enregistrer l'inventaire : chaque produit compté laisse sa trace, avec l'heure du comptage
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare n int;
begin
  -- Farine comptée il y a une heure : la même quantité que l'appli.
  n := public.count_stock(jsonb_build_array(pg_temp.c('farine', 10, now() - interval '1 hour')));
  assert n = 0, 'rien à changer : ' || n;
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.stock_moves where product_id = pg_temp.p('farine') and reason = 'inventaire'
          and delta = 0 and quantity_after = 10 and note = 'rien à changer'
          and abs(extract(epoch from counted_at - (now() - interval '1 hour'))) < 120
          and done_by = (select id from public.profiles where email = 'theo@nuba.fr')) = 1, 'un compte juste est noté';
  assert (select abs(extract(epoch from counted_at - (now() - interval '1 hour'))) < 120 from public.products where id = pg_temp.p('farine')),
    'heure du dernier inventaire du produit';
end $$;
set role authenticated;
set request.jwt.claims = :theo;
-- Huile : 7 L comptés il y a une demi-heure ; un litre est parti au service depuis (« − »). L'enregistrement en tient compte.
select public.adjust_stock(pg_temp.p('huile'), -1) \gset ignore_
do $$
declare n int;
begin
  assert pg_temp.q('huile') = 4, 'huile après le « − »';
  n := public.count_stock(jsonb_build_array(pg_temp.c('huile', 7, now() - interval '30 minutes')));
  assert n = 1 and pg_temp.q('huile') = 6, 'compté 7, moins le litre parti depuis : ' || pg_temp.q('huile');
  assert (select note from public.stock_moves where product_id = pg_temp.p('huile') and reason = 'inventaire') = 'compté 7, -1 depuis le comptage',
    'le mouvement le dit : ' || (select note from public.stock_moves where product_id = pg_temp.p('huile') and reason = 'inventaire');
  -- Sucre : compté il y a dix minutes (3 kg), puis un compte plus ancien arrive (8 kg, il y a vingt minutes) : le plus récent reste.
  assert public.count_stock(jsonb_build_array(pg_temp.c('sucre', 3, now() - interval '10 minutes'))) = 1 and pg_temp.q('sucre') = 3, 'sucre compté';
  assert public.count_stock(jsonb_build_array(pg_temp.c('sucre', 8, now() - interval '20 minutes'))) = 0 and pg_temp.q('sucre') = 3,
    'un compte plus ancien n''écrase pas le plus récent';
  assert (select count(*) from public.stock_moves where product_id = pg_temp.p('sucre') and reason = 'inventaire') = 1, 'un seul mouvement';
  -- Heures impossibles : dans le futur (maintenant), illisible (maintenant), trop ancienne (trois jours au plus).
  assert public.count_stock('[]') = 0 and public.count_stock(null) = 0, 'liste vide';
  assert public.count_stock(jsonb_build_array(jsonb_build_object('id', pg_temp.p('riz'), 'quantity', 'beaucoup'),
           jsonb_build_object('id', 'pas un identifiant', 'quantity', 2), jsonb_build_object('id', pg_temp.p('riz'), 'quantity', -1),
           'rien')) = 0 and pg_temp.q('riz') = 8, 'comptes illisibles ignorés';
  begin perform public.count_stock('{"id": 1}'); raise exception 'TEST: inventaire illisible accepté';
  exception when sqlstate 'P0001' then null; end;
end $$;
reset role;
do $$
declare v_at timestamptz;
begin
  set local role authenticated;
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000002"}', true);
  perform public.count_stock(jsonb_build_array(jsonb_build_object('id', pg_temp.p('riz'), 'quantity', 8, 'at', 'demain matin')));
  reset role;
  select counted_at into v_at from public.stock_moves where product_id = pg_temp.p('riz') and reason = 'inventaire';
  assert abs(extract(epoch from v_at - now())) < 5, 'heure illisible : maintenant';
  delete from public.stock_moves where product_id = pg_temp.p('riz');
  update public.products set counted_at = null where id = pg_temp.p('riz');
  set local role authenticated;
  perform public.count_stock(jsonb_build_array(pg_temp.c('riz', 8, now() + interval '2 hours')));
  perform public.count_stock(jsonb_build_array(pg_temp.c('semoule', 20, now() - interval '9 days')));
  reset role;
  assert (select counted_at <= now() from public.stock_moves where product_id = pg_temp.p('riz') and reason = 'inventaire'), 'heure future : maintenant';
  assert (select abs(extract(epoch from counted_at - (now() - interval '3 days'))) < 5 from public.stock_moves
          where product_id = pg_temp.p('semoule') and reason = 'inventaire'), 'trois jours en arrière au plus';
  -- On oublie ces deux comptes d'essai pour la suite.
  delete from public.stock_moves where product_id in (pg_temp.p('riz'), pg_temp.p('semoule'));
  update public.products set counted_at = null where id in (pg_temp.p('riz'), pg_temp.p('semoule'));
end $$;

-- 2. Un bon validé après l'inventaire : ce qui a été compté depuis l'arrivée de la livraison n'est pas ajouté une deuxième fois
select pg_temp.bon('INV-1', now() - interval '2 hours', '[["farine", 5, "kg"], ["sucre", 2, "kg"], ["huile", 3, "L"], ["semoule", 4, "kg"]]') \gset ignore_
select public._delivery_validate(pg_temp.p('bon INV-1'), true, null, '', null, false) \gset ignore_
do $$
declare v_issues jsonb := (select issues from public.deliveries where id = pg_temp.p('bon INV-1'));
begin
  assert pg_temp.q('farine') = 10 and pg_temp.q('sucre') = 3 and pg_temp.q('huile') = 6, 'comptés depuis l''arrivée : pas ajoutés';
  assert pg_temp.q('semoule') = 24, 'pas compté : ajouté';
  assert (select string_agg(split_part(l.label, ' ', 1) || '=' || coalesce(trim_scale(l.stocked)::text, 'tout'), ', ' order by l.position)
          from public.delivery_lines l where l.delivery_id = pg_temp.p('bon INV-1')) = 'FARINE=0, SUCRE=0, HUILE=0, SEMOULE=tout',
    'ce que chaque ligne a fait entrer';
  assert (select count(*) from jsonb_array_elements(v_issues) i where i ->> 'kind' = 'counted'
          and i ->> 'text' = 'Compté à l''inventaire depuis la livraison : le bon ne l''ajoute pas une deuxième fois') = 3,
    'écart « compté à l''inventaire » : ' || v_issues::text;
  assert not exists (select 1 from public.stock_moves where product_id = pg_temp.p('farine') and reason = 'reception'), 'pas de mouvement de livraison';
end $$;
-- Une livraison arrivée après l'inventaire entre en stock comme avant.
select pg_temp.bon('INV-2', now(), '[["farine", 2, "kg"]]') \gset ignore_
select public._delivery_validate(pg_temp.p('bon INV-2'), true, null, '', null, false) \gset ignore_
do $$ begin
  assert pg_temp.q('farine') = 12, 'arrivée après l''inventaire : ajoutée';
  assert (select stocked is null from public.delivery_lines where delivery_id = pg_temp.p('bon INV-2')), 'ligne entrée en entier';
  assert not exists (select 1 from public.deliveries d, jsonb_array_elements(d.issues) i where d.id = pg_temp.p('bon INV-2') and i ->> 'kind' = 'counted'),
    'pas d''écart';
end $$;

-- 3. Corriger après coup
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  -- Farine du premier bon (comptée depuis) : la ligne change, le stock non.
  perform public.delivery_fix_line(pg_temp.ligne('INV-1', 'farine'), 4, null, null, false);
  assert pg_temp.q('farine') = 12, 'farine comptée : le stock ne bouge pas';
  assert (select quantity = 4 and stocked = 0 from public.delivery_lines where id = pg_temp.ligne('INV-1', 'farine')), 'ligne corrigée';
  -- Semoule du premier bon (pas comptée) : le stock suit.
  perform public.delivery_fix_line(pg_temp.ligne('INV-1', 'semoule'), 3, null, null, false);
  assert pg_temp.q('semoule') = 23, 'semoule pas comptée : le stock suit';
  -- Farine du second bon (arrivé après l'inventaire) : le stock suit.
  perform public.delivery_fix_line(pg_temp.ligne('INV-2', 'farine'), 1, null, null, false);
  assert pg_temp.q('farine') = 11, 'bon arrivé après l''inventaire : le stock suit';
  -- La semoule du premier bon était en fait de la farine (comptée depuis) : la semoule rend ses 3 kg, la farine ne bouge pas.
  perform public.delivery_fix_line(pg_temp.ligne('INV-1', 'semoule'), 3, pg_temp.p('farine'), null, false);
  assert pg_temp.q('semoule') = 20 and pg_temp.q('farine') = 11, 'changée de produit : ' || pg_temp.q('semoule') || ' / ' || pg_temp.q('farine');
  assert (select stocked = 0 from public.delivery_lines where id = pg_temp.ligne('INV-1', 'semoule')), 'ligne : comptée à l''inventaire';
  -- Pas en stock : rien ne bouge pour un produit compté.
  perform public.delivery_fix_line(pg_temp.ligne('INV-1', 'huile'), null, null, null, true);
  assert pg_temp.q('huile') = 6, 'huile comptée, ligne marquée pas en stock : rien ne bouge';
  assert (select skip and stocked is null from public.delivery_lines where id = pg_temp.ligne('INV-1', 'huile')), 'ligne pas en stock';
end $$;
reset role;

-- 4. Sorties Mijote : un produit compté depuis le jour de la livraison ne sort pas une deuxième fois
insert into public.merc_recipes (brand, name, category, portions, role) values ('comptoir', 'Taboulé test inv', 'ENTREE', 10, '');
insert into public.merc_lines (brand, recipe, position, ingredient, quantity, unit, loss) values
  ('comptoir', 'Taboulé test inv', 1, 'Semoule test inv', 1000, 'g', 0),
  ('comptoir', 'Taboulé test inv', 2, 'Riz test inv', 500, 'g', 0);
insert into public.merc_orders (brand, position, day, formula, dish, portions, factors) values
  ('comptoir', 9501, public.service_day() - 1, 'Midi', 'Taboulé test inv', 10, '{}');
set role authenticated;
set request.jwt.claims = :theo;
select public.count_stock(jsonb_build_array(pg_temp.c('semoule', 18, now()))) \gset ignore_
reset role;
select public.stock_consume() \gset ignore_
do $$ begin
  assert pg_temp.q('semoule') = 18, 'semoule comptée aujourd''hui : la livraison d''hier ne la sort pas : ' || pg_temp.q('semoule');
  assert pg_temp.q('riz') = 7.5, 'riz pas compté : sorti (8 − 0,5) : ' || pg_temp.q('riz');
  assert (select qty from public.stock_out where source = 'mijote' and ref = 'comptoir|' || (public.service_day() - 1)::text
          and product_id = pg_temp.p('semoule')) = 1, 'la sortie reste notée';
  assert not exists (select 1 from public.stock_moves where product_id = pg_temp.p('semoule') and reason = 'mijote'), 'pas de mouvement Mijote';
  -- La commande change après l'inventaire : la semoule ne bouge toujours pas, le riz suit.
  update public.merc_orders set portions = 20 where position = 9501 and dish = 'Taboulé test inv';
  perform public.stock_consume();
  assert pg_temp.q('semoule') = 18 and pg_temp.q('riz') = 7, 'commande changée : ' || pg_temp.q('semoule') || ' / ' || pg_temp.q('riz');
  -- Une prestation sort le lendemain : comptée le jour même, elle sort quand même ; comptée le lendemain, plus.
  assert public._counted_from(pg_temp.p('semoule'), public.service_day()) and not public._counted_from(pg_temp.p('semoule'), public.service_day() + 1),
    'jour du comptage';
end $$;

-- 5. Une facture : l'heure du comptage compte, pas celle de l'enregistrement
do $$
declare v uuid;
begin
  insert into public.deliveries (supplier_name, doc_kind, bl_number, bl_date, scan_status, auto_off, status, received_at)
    values ('Grossiste Inventaire Test', 'facture', 'FA-INV', public.service_day() - 2, 'done', true, 'done', now()) returning id into v;
  -- Riz compté il y a deux jours (enregistré aujourd'hui) : le jour même de la livraison, la facture l'ajoute.
  insert into public.stock_moves (product_id, delta, quantity_after, reason, note, counted_at)
    values (pg_temp.p('riz'), 0, 7, 'inventaire', 'rien à changer', ((public.service_day() - 2)::timestamp + interval '14 hours') at time zone 'Europe/Paris');
  assert not public._invoice_counted(v, pg_temp.p('riz')), 'compté le jour de la livraison : pas avant';
  -- Farine comptée aujourd'hui : après la livraison, la facture ne l'ajoute pas.
  assert public._invoice_counted(v, pg_temp.p('farine')), 'compté depuis la livraison';
  delete from public.deliveries where id = v;
end $$;

-- 6. Droits : les fonctions internes ne s'appellent pas depuis l'appli
do $$ begin
  assert not has_function_privilege('authenticated', 'public._counted_since(uuid, timestamptz)', 'execute')
     and not has_function_privilege('anon', 'public._counted_from(uuid, date)', 'execute')
     and not has_function_privilege('authenticated', 'public._bon_counted(public.deliveries, uuid)', 'execute')
     and not has_function_privilege('anon', 'public._stock_apply(text, text, date, text, boolean)', 'execute')
     and not has_function_privilege('authenticated', 'public._stock_repair(uuid)', 'execute'), 'fonctions internes';
  assert has_function_privilege('anon', 'public.count_stock(jsonb)', 'execute')
     and has_function_privilege('authenticated', 'public.delivery_fix_line(uuid, numeric, uuid, text, boolean)', 'execute'), 'inventaire et corrections : équipe';
end $$;

-- Nettoyage
delete from public.deliveries where supplier_name = 'Grossiste Inventaire Test';
delete from public.merc_orders where position = 9501 and dish = 'Taboulé test inv';
delete from public.merc_recipes where name = 'Taboulé test inv';
delete from public.stock_out where product_id in (select id from t_inv);
delete from public.delivery_aliases where product_id in (select id from t_inv);
delete from public.products where merc_key like '%test inv';
delete from public.merc_products where key like '%test inv';
delete from public.suppliers where name = 'Grossiste Inventaire Test';
