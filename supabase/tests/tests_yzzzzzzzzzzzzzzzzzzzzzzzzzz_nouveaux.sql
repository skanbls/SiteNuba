-- Tests de la migration 0042 : les nouveaux produits lus sur un bon entrent dans la mercuriale. Produits et prix inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Le test d'avant a relancé la 0041 : on repasse la 0042, ce qui teste aussi la relance.
\ir ../migrations/0042_nouveaux_produits_mercuriale.sql
update public.profiles set active = true where email = 'theo@nuba.fr';
delete from public.deliveries where true;
delete from public.merc_additions where true;
update public.merc_sync set key_hash = sha256(convert_to('cle_ajouts', 'UTF8')), created_at = now() where id;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_delivery = true where true;
delete from public.email_outbox where kind = 'livraison';
insert into public.suppliers (name) values ('Épicier Test Neuf');
insert into public.merc_products (key, name, category, supplier, unit, position) values
  ('riz test neuf', 'Riz test neuf', 'EPICERIE', 'Épicier Test Neuf', 'kg', 1),
  ('huile test neuf', 'Huile test neuf', 'EPICERIE', 'Épicier Test Neuf', 'L', 2),
  ('beurre test neuf', 'Beurre test neuf', 'CREMERIE', 'Épicier Test Neuf', 'kg', 3);
insert into public.merc_product_prices (key, price_ht) values ('riz test neuf', 2), ('huile test neuf', 6), ('beurre test neuf', 9);
create temp table t_new as select null::uuid as id, null::uuid as id2, null::uuid as a1, null::uuid as a2;
grant select, update on t_new to anon, authenticated;

-- 0. Unités, consigne et format de la lecture
do $$
declare s jsonb := public._delivery_schema();
begin
  assert (select unit = 'kg' and factor = 0.001 from public._merc_unit('g')) and (select unit = 'L' and factor = 0.01 from public._merc_unit('cl'))
     and (select unit = 'L' and factor = 0.001 from public._merc_unit('mL')) and (select unit = 'kg' and factor = 1 from public._merc_unit('KG'))
     and (select unit = 'pièce' and factor = 1 from public._merc_unit('Pce')) and (select unit = 'pièce' from public._merc_unit(null)), 'unités';
  assert s #> '{properties,lines,items,required}' ?& array['new_name', 'category', 'piece_g'], 'nouveaux champs demandés';
  assert public._delivery_prompt('Épicier Test Neuf') like '%nouveau produit : laisse « product » vide%Fournisseur attendu : Épicier Test Neuf.%Riz test neuf | kg%Catégories : %CREMERIE ; %EPICERIE%',
    'consigne : ' || public._delivery_prompt('Épicier Test Neuf');
end $$;

-- 1. Théo photographie le bon : deux produits inconnus, un nom déjà connu, des frais, une ligne illisible
create function pg_temp.ligne(p_label text, p_product text, p_qty numeric, p_unit text, p_price numeric, p_new text, p_cat text, p_piece numeric)
returns jsonb language sql as $$
  select jsonb_build_object('label', p_label, 'product', p_product, 'quantity', p_qty, 'unit', p_unit, 'unit_price', p_price, 'lot', '', 'use_by', '',
    'new_name', p_new, 'category', p_cat, 'piece_g', p_piece)
$$;
reset role;
insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test')
  on conflict (name) do update set decrypted_secret = excluded.decrypted_secret;
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.delivery_open((select id from public.suppliers where name = 'Épicier Test Neuf'), '', null);
  update t_new set id = (r ->> 'id')::uuid;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
  assert public.delivery_scan((r ->> 'id')::uuid) ->> 'status' = 'pending', 'lecture lancée';
end $$;
reset role;
insert into net._http_response (id, status_code, content)
  select max(id), 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(jsonb_build_object('type', 'text',
    'text', jsonb_build_object('readable', true, 'supplier', 'EPICIER TEST NEUF', 'bl_number', 'EN-1', 'bl_date', '2026-12-14',
      'total_ht', null, 'remarks', '', 'lines', jsonb_build_array(
        pg_temp.ligne('RIZ BASMATI 5KG', 'Riz test neuf', 5, 'kg', 2, '', '', null),
        pg_temp.ligne('BURRATA 125G X6', '', 6, 'pce', 1.5, 'burrata test neuve', 'cremerie', 125),
        pg_temp.ligne('SAUCE SOJA 50CL', '', 50, 'cl', 0.04, 'Sauce soja test neuve', 'EPICERIE', null),
        pg_temp.ligne('HUILE OLIVE 1L', '', 3, 'L', 6, 'Huile test neuf', 'EPICERIE', null),
        pg_temp.ligne('FRAIS DE PORT', '', 1, '', 5, 'Frais de port', '', null),
        pg_temp.ligne('ZZZ ILLISIBLE', '', 2, 'kg', 3, '', '', null)))::text)))::text
  from net.sent where url = 'https://api.anthropic.com/v1/messages';
do $$
declare v_id uuid := (select id from t_new);
begin
  assert public.delivery_auto_run() = 0, 'lu, pas encore validé';
  assert (select new_product and new_name = 'burrata test neuve' and new_category = 'cremerie' and new_piece_g = 125 and merc_key is null
          from public.delivery_lines where delivery_id = v_id and label = 'BURRATA 125G X6'), 'burrata : nouveau produit';
  assert (select merc_key = 'huile test neuf' and not new_product and new_name = '' from public.delivery_lines where delivery_id = v_id and label = 'HUILE OLIVE 1L'),
    'un nom déjà connu est relié dès la lecture';
  assert (select not new_product from public.delivery_lines where delivery_id = v_id and label = 'FRAIS DE PORT'), 'des frais ne sont pas un produit';
  assert (select not new_product from public.delivery_lines where delivery_id = v_id and label = 'ZZZ ILLISIBLE'), 'sans nom, pas de nouveau produit';
  update public.deliveries set auto_after = now() - interval '1 second' where id = v_id;
  assert public.delivery_auto_run() = 1, 'validée toute seule';
end $$;

-- 2. Les nouveaux produits sont dans le catalogue, en stock et en file pour Saveurs Nomades
do $$
declare
  v_id uuid := (select id from t_new);
  r jsonb := public._delivery_json((select id from t_new));
begin
  assert (select name = 'Burrata test neuve' and category = 'CREMERIE' and unit = 'pièce' and piece_g = 125 and supplier = 'Épicier Test Neuf'
          from public.merc_products where key = 'burrata test neuve'), 'burrata ajoutée : ' || coalesce((select to_jsonb(m)::text from public.merc_products m where key = 'burrata test neuve'), 'rien');
  assert (select price_ht = 1.5 and invoice_date = '2026-12-14' and source = 'Bon de livraison Épicier Test Neuf n°EN-1'
          from public.merc_product_prices where key = 'burrata test neuve'), 'prix de la burrata';
  assert (select name = 'Sauce soja test neuve' and unit = 'L' and category = 'EPICERIE' and piece_g is null from public.merc_products where key = 'sauce soja test neuve'),
    'sauce soja en litres';
  assert (select price_ht = 4 from public.merc_product_prices where key = 'sauce soja test neuve'), '0,04 €/cl = 4 €/L';
  assert (select quantity = 0.5 and unit = 'L' and unit_price = 4 and product_id is not null from public.delivery_lines where delivery_id = v_id and label = 'SAUCE SOJA 50CL'),
    'ligne passée en litres';
  assert (select quantity from public.products where merc_key = 'burrata test neuve') = 6 and (select quantity from public.products where merc_key = 'sauce soja test neuve') = 0.5
     and (select quantity from public.products where merc_key = 'huile test neuf') = 3, 'en stock';
  assert (select count(*) from public.merc_additions where status = 'pending' and delivery_id = v_id) = 2, 'deux ajouts en file';
  assert (select bl_label = 'BURRATA 125G X6' and bl_number = 'EN-1' and created_by = (select id from public.profiles where first_name = 'Théo')
          from public.merc_additions where key = 'burrata test neuve'), 'détails de l''ajout';
  assert not exists (select 1 from public.merc_products where key in ('frais de port', 'zzz illisible')), 'rien d''inventé';
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i where i ->> 'kind' = 'new') = 2
     and (select count(*) from jsonb_array_elements(r -> 'issues') i where i ->> 'kind' = 'unmatched' and i ->> 'product' = 'ZZZ ILLISIBLE') = 1
     and jsonb_array_length(r -> 'issues') = 3, 'écarts : ' || (r -> 'issues')::text;
  assert (select i ->> 'text' from jsonb_array_elements(r -> 'issues') i where i ->> 'product' = 'Burrata test neuve')
         = 'Nouveau produit ajouté à la mercuriale (CREMERIE, 1,50 € HT / pièce) : allergènes à compléter', 'texte de l''écart';
  assert (select count(*) from public.email_outbox where kind = 'livraison' and to_email = 'boss@nuba.fr'
          and subject = 'Livraison Épicier Test Neuf : 1 écart(s), 2 nouveaux produits'
          and body like '%Burrata test neuve : Nouveau produit ajouté%PRIX INGREDIENTS (mercuriale Saveurs Nomades)%allergènes%') = 1,
    'le gérant est prévenu : ' || coalesce((select string_agg(subject, ' / ') from public.email_outbox where kind = 'livraison'), 'rien');
end $$;
delete from vault.decrypted_secrets where name = 'anthropic_api_key';
delete from net.sent where url = 'https://api.anthropic.com/v1/messages';

-- 3. Le script Google prend la file, avec la clé de synchronisation
set role anon;
set request.jwt.claims = '';
do $$
declare r jsonb;
begin
  assert public.merc_additions_pending('mauvaise') ->> 'error' = 'key', 'clé refusée';
  assert public.merc_additions_done('mauvaise', '[]') ->> 'error' = 'key', 'clé refusée (fait)';
  r := public.merc_additions_pending('cle_ajouts');
  assert (r ->> 'ok')::boolean and jsonb_array_length(r -> 'additions') = 2, 'file : ' || r::text;
  assert (select a ->> 'name' = 'Burrata test neuve' and a ->> 'category' = 'CREMERIE' and a ->> 'unit' = 'pièce' and (a ->> 'piece_g')::numeric = 125
            and (a ->> 'price')::numeric = 1.5 and a ->> 'supplier' = 'Épicier Test Neuf' and a ->> 'date' = '2026-12-14'
            and a ->> 'document' = 'Bon de livraison Épicier Test Neuf n°EN-1 (« BURRATA 125G X6 »), lu par l''appli Nuba'
          from jsonb_array_elements(r -> 'additions') a where a ->> 'name' like 'Burrata%'), 'détails pour la feuille : ' || r::text;
end $$;

-- 4. La mercuriale Nuba n'a pas encore les nouveaux produits (la copie de Saveurs Nomades n'est pas à jour) : ils restent
reset role;
update t_new set a1 = (select id from public.merc_additions where key = 'burrata test neuve'),
                 a2 = (select id from public.merc_additions where key = 'sauce soja test neuve');
set role anon;
do $$
declare r jsonb;
begin
  r := public.sync_merc_products('cle_ajouts', '{"brand": "produits", "products": [
    {"category": "EPICERIE", "name": "Riz test neuf", "supplier": "Épicier Test Neuf", "price": 2, "unit": "kg"},
    {"category": "EPICERIE", "name": "Huile test neuf", "supplier": "Épicier Test Neuf", "price": 6, "unit": "L"},
    {"category": "CREMERIE", "name": "Beurre test neuf", "supplier": "Épicier Test Neuf", "price": 9, "unit": "kg"}]}');
  assert (r ->> 'ok')::boolean, 'reçu : ' || r::text;
  -- Le script a écrit la burrata ; la sauce soja n'a pas trouvé de place.
  r := public.merc_additions_done('cle_ajouts', jsonb_build_array(
    jsonb_build_object('id', (select a1 from t_new), 'status', 'written', 'row', 417, 'message', ''),
    jsonb_build_object('id', (select a2 from t_new), 'status', 'error', 'message', 'PRIX INGREDIENTS est plein'),
    jsonb_build_object('id', 'pas-un-id', 'status', 'written')));
  assert (r -> 'counts' ->> 'written')::int = 1 and (r -> 'counts' ->> 'errors')::int = 1, 'fait : ' || r::text;
  r := public.merc_additions_pending('cle_ajouts');
  assert jsonb_array_length(r -> 'additions') = 1 and r #>> '{additions,0,name}' = 'Sauce soja test neuve', 'l''erreur sera retentée : ' || r::text;
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.merc_products where key in ('burrata test neuve', 'sauce soja test neuve')) = 2, 'pas encore revenus : gardés';
  assert (select status = 'written' and sheet_row = 417 and written_at is not null and seen_at is null from public.merc_additions where key = 'burrata test neuve'), 'burrata écrite';
  assert (select status = 'error' and tries = 1 and message = 'PRIX INGREDIENTS est plein' from public.merc_additions where key = 'sauce soja test neuve'), 'sauce en erreur';
  assert exists (select 1 from public.merc_sync_log where brand = 'ajouts' and not ok and message like '1 nouveau(x) produit(s)%1 en erreur'), 'journal du script';
end $$;
-- La copie s'est mise à jour : la burrata revient, avec ce que calcule la feuille.
set role anon;
do $$
declare r jsonb;
begin
  r := public.sync_merc_products('cle_ajouts', '{"brand": "produits", "products": [
    {"category": "EPICERIE", "name": "Riz test neuf", "supplier": "Épicier Test Neuf", "price": 2, "unit": "kg"},
    {"category": "EPICERIE", "name": "Huile test neuf", "supplier": "Épicier Test Neuf", "price": 6, "unit": "L"},
    {"category": "CREMERIE", "name": "Beurre test neuf", "supplier": "Épicier Test Neuf", "price": 9, "unit": "kg"},
    {"category": "CREMERIE", "name": "Burrata test neuve", "supplier": "Épicier Test Neuf", "price": 1.45, "unit": "pièce", "piece_g": 125, "allergens": "Lait"}]}');
  assert (r ->> 'ok')::boolean, 'reçu : ' || r::text;
end $$;
reset role;
do $$ begin
  assert (select seen_at is not null from public.merc_additions where key = 'burrata test neuve'), 'burrata revenue';
  assert (select allergens = 'Lait' and position = 4 from public.merc_products where key = 'burrata test neuve'), 'la feuille fait foi';
  assert (select unit_price = 1.45 from public.products where merc_key = 'burrata test neuve'), 'le produit suivi suit la mercuriale';
  assert exists (select 1 from public.merc_products where key = 'sauce soja test neuve'), 'la sauce attend toujours';
end $$;

-- 5. Après coup, Théo corrige la sauce soja : c'était de l'huile. L'ajout est annulé, le produit créé disparaît.
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  v_id uuid := (select id from t_new);
  r jsonb;
begin
  r := public.delivery_fix_line((select id from public.delivery_lines where delivery_id = v_id and label = 'SAUCE SOJA 50CL'), 0.5, null, 'huile test neuf', false);
  assert (select quantity from public.products where merc_key = 'huile test neuf') = 3.5, 'huile : 3 + 0,5';
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i where i ->> 'kind' = 'new') = 1, 'un seul nouveau produit : ' || (r -> 'issues')::text;
  assert (select not new_product from public.delivery_lines where delivery_id = v_id and label = 'SAUCE SOJA 50CL'), 'plus un nouveau produit';
end $$;
reset role;
do $$ begin
  assert (select status = 'cancelled' from public.merc_additions where key = 'sauce soja test neuve'), 'ajout annulé';
  assert not exists (select 1 from public.merc_products where key = 'sauce soja test neuve'), 'retiré du catalogue';
  assert (select not active and quantity = 0 from public.products where merc_key = 'sauce soja test neuve'), 'produit vide retiré du stock';
  assert jsonb_array_length(public.merc_additions_pending('cle_ajouts') -> 'additions') = 0, 'plus rien à écrire';
end $$;

-- 6. À la main (« Je vérifie d'abord ») : la personne coche « nouveau produit », donne le nom et la catégorie
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  r jsonb;
  v_id uuid;
begin
  r := public.delivery_open((select id from public.suppliers where name = 'Épicier Test Neuf'), '', null);
  v_id := (r ->> 'id')::uuid;
  update t_new set id2 = v_id;
  r := public.delivery_save(v_id, jsonb_build_array(
    jsonb_build_object('label', 'RICOTTA 250G', 'quantity', 2, 'unit', 'kg', 'unit_price', 4, 'new_product', true, 'new_name', 'Ricotta test neuve', 'new_category', 'CREMERIE'),
    jsonb_build_object('label', 'SOJA 50CL', 'quantity', 1, 'unit', 'L', 'unit_price', 4.2, 'new_product', true, 'new_name', 'Sauce soja test neuve', 'new_category', 'Épicerie'),
    jsonb_build_object('label', 'RIZ', 'merc_key', 'riz test neuf', 'quantity', 1, 'unit', 'kg', 'unit_price', 2, 'new_product', true, 'new_name', 'Riz'),
    jsonb_build_object('label', 'MYSTERE', 'quantity', 1, 'unit', 'kg', 'unit_price', 1)), '{}');
  assert (select not new_product from public.delivery_lines where delivery_id = v_id and label = 'RIZ'), 'une ligne reliée n''est pas un nouveau produit';
  begin perform public.delivery_validate(v_id, true, 4, ''); raise exception 'TEST: une ligne sans produit validée';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  assert not exists (select 1 from public.merc_products where key = 'ricotta test neuve'), 'refusée : rien d''ajouté';
  r := public.delivery_save(v_id, jsonb_build_array(
    jsonb_build_object('label', 'RICOTTA 250G', 'quantity', 2, 'unit', 'kg', 'unit_price', 4, 'new_product', true, 'new_name', 'Ricotta test neuve', 'new_category', 'CREMERIE'),
    jsonb_build_object('label', 'SOJA 50CL', 'quantity', 1, 'unit', 'L', 'unit_price', 4.2, 'new_product', true, 'new_name', 'Sauce soja test neuve', 'new_category', 'Épicerie'),
    jsonb_build_object('label', 'MYSTERE', 'quantity', 1, 'unit', 'kg', 'skip', true)), '{}');
  r := public.delivery_validate(v_id, true, 4, '');
  assert r ->> 'status' = 'done' and not (r ->> 'auto')::boolean, 'validée à la main';
end $$;
reset role;
do $$ begin
  assert (select category = 'CREMERIE' and unit = 'kg' from public.merc_products where key = 'ricotta test neuve'), 'ricotta ajoutée';
  assert (select status = 'pending' and category = 'EPICERIE' and price_ht = 4.2 and line_id is not null from public.merc_additions where key = 'sauce soja test neuve'),
    'la sauce soja revient en file (catégorie retrouvée sans accent)';
  assert (select active and quantity = 1 from public.products where merc_key = 'sauce soja test neuve'), 'le produit retiré est repris';
  assert (select count(*) from public.email_outbox where kind = 'livraison' and subject = 'Livraison Épicier Test Neuf : 2 nouveaux produits') = 1,
    'objet sans écart : ' || coalesce((select string_agg(subject, ' / ') from public.email_outbox where kind = 'livraison'), 'rien');
end $$;

-- 7. Qui voit la liste des ajouts (avec les prix) : le gérant, pas l'équipe ni l'iPad
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare r jsonb := public.merc_additions_list();
begin
  assert jsonb_array_length(r) = 3, 'trois ajouts : ' || r::text;
  assert (select a ->> 'status' = 'written' and (a ->> 'sheet_row')::int = 417 and a ->> 'by' = 'Théo' and (a ->> 'price_ht')::numeric = 1.5
          from jsonb_array_elements(r) a where a ->> 'name' = 'Burrata test neuve'), 'détail : ' || r::text;
end $$;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.merc_additions_list(); raise exception 'TEST: l''équipe lit les ajouts';
  exception when insufficient_privilege then null; end;
  begin perform * from public.merc_additions; raise exception 'TEST: la file est lisible';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ begin
  assert not has_function_privilege('anon', 'public.merc_additions_list()', 'execute')
     and not has_function_privilege('authenticated', 'public._delivery_new_products(uuid, uuid)', 'execute')
     and has_function_privilege('anon', 'public.merc_additions_pending(text)', 'execute'), 'droits des fonctions';
end $$;

-- 8. Relance de la 0042 : données gardées
\ir ../migrations/0042_nouveaux_produits_mercuriale.sql
do $$ begin
  assert (select count(*) from public.merc_additions) = 3, 'file gardée';
  assert (select count(*) from public.delivery_lines where new_product) = 3, 'lignes gardées';
end $$;

-- Ménage : la suite des tests ne voit pas ces données.
delete from public.deliveries where true;
delete from public.merc_additions where true;
delete from public.stock_moves where product_id in (select id from public.products where merc_key like '% test neu%');
delete from public.products where merc_key like '% test neu%';
delete from public.suppliers where name = 'Épicier Test Neuf';
delete from public.merc_products where key like '% test neu%';
delete from public.merc_sync_log where brand = 'ajouts';
delete from public.email_outbox where kind = 'livraison';
update public.email_settings set enabled = false, sender_email = '' where true;
