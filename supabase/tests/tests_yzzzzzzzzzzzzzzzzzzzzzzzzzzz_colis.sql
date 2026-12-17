-- Tests de la migration 0043 : contenu des colis retenu par produit, unités converties et vérifiées. Produits et prix inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Le test d'avant a relancé la 0042 : on repasse la 0043, ce qui teste aussi la relance.
\ir ../migrations/0043_colis_et_unites.sql
update public.profiles set active = true where email = 'theo@nuba.fr';
delete from public.deliveries where true;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_delivery = true where true;
delete from public.email_outbox where kind = 'livraison';
insert into public.suppliers (name) values ('Grossiste Colis Test');
insert into public.merc_products (key, name, category, supplier, unit, piece_g, position) values
  ('steak test colis', 'Steak test colis', 'BOUCHERIE', 'Grossiste Colis Test', 'pièce', 150, 1),
  ('creme test colis', 'Crème test colis', 'CREMERIE', 'Grossiste Colis Test', 'L', null, 2),
  ('farine test colis', 'Farine test colis', 'EPICERIE', 'Grossiste Colis Test', 'kg', null, 3),
  ('burrata test colis', 'Burrata test colis', 'CREMERIE', 'Grossiste Colis Test', 'pièce', 125, 4);
insert into public.merc_product_prices (key, price_ht) values ('steak test colis', 1.8), ('creme test colis', 3.8), ('farine test colis', 1.2), ('burrata test colis', 1.5);
-- La crème est déjà suivie, et l'on sait qu'elle arrive en cartons de 6 L.
do $$ begin perform public._stock_from_merc('creme test colis'); end $$;
update public.products set pack_size = 6, pack_name = 'carton' where merc_key = 'creme test colis';
create temp table t_colis as select null::uuid as id, null::uuid as id2;
grant select, update on t_colis to anon, authenticated;

-- 0. Unités, mots et consigne de la lecture
do $$
declare s jsonb := public._delivery_schema();
begin
  assert (select cls = 'kg' and factor = 0.001 from public._unit_class('g')) and (select cls = 'kg' and factor = 1 from public._unit_class('Kilos'))
     and (select cls = 'L' and factor = 0.01 from public._unit_class('cl')) and (select cls = 'pièce' from public._unit_class('Pce'))
     and (select cls = 'pièce' from public._unit_class('bouteilles')) and (select cls = 'colis' from public._unit_class('Paquet'))
     and (select cls = 'colis' from public._unit_class('CRT')) and (select cls = '' from public._unit_class(null))
     and (select cls = 'fut 30 l' from public._unit_class('fût 30 L')), 'familles d''unités';
  assert public._qty_fr(1.50) = '1,5' and public._qty_fr(12) = '12', 'nombres à la française';
  assert public._plural('paquet', 2) = 'paquets' and public._plural('colis', 3) = 'colis' and public._plural('plateau', 2) = 'plateaux'
     and public._plural('pièce', 2) = 'pièces' and public._plural('kg', 5) = 'kg' and public._plural('L', 5) = 'L' and public._plural('paquet', 1) = 'paquet', 'pluriels';
  assert s #> '{properties,lines,items,required}' ?& array['packs', 'pack_name', 'pack_size', 'new_name'], 'colis demandés à la lecture';
  assert public._delivery_prompt('') like '%ne le devine pas%Steak test colis | pièce | Grossiste Colis Test' || E'\n' || 'Crème test colis | L | Grossiste Colis Test | colis : carton de 6 L%',
    'consigne : ' || public._delivery_prompt('');
end $$;

create function pg_temp.ligne(p_label text, p_product text, p_qty numeric, p_unit text, p_price numeric, p_packs numeric, p_pname text, p_psize numeric)
returns jsonb language sql as $$
  select jsonb_build_object('label', p_label, 'product', p_product, 'quantity', p_qty, 'unit', p_unit, 'unit_price', p_price, 'lot', '', 'use_by', '',
    'new_name', '', 'category', '', 'piece_g', null, 'packs', p_packs, 'pack_name', p_pname, 'pack_size', p_psize)
$$;
create function pg_temp.reponse(p_bl text, p_lines jsonb) returns void language sql as $$
  insert into net._http_response (id, status_code, content)
    select max(id), 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(jsonb_build_object('type', 'text',
      'text', jsonb_build_object('readable', true, 'supplier', 'GROSSISTE COLIS TEST', 'bl_number', p_bl, 'bl_date', '2026-12-15',
        'total_ht', null, 'remarks', '', 'lines', p_lines)::text)))::text
    from net.sent where url = 'https://api.anthropic.com/v1/messages'
$$;
reset role;
insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test')
  on conflict (name) do update set decrypted_secret = excluded.decrypted_secret;

-- 1. Un bon qui se convertit tout seul : paquets écrits, cartons connus, grammes, kilos de burrata
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.delivery_open((select id from public.suppliers where name = 'Grossiste Colis Test'), '', null);
  update t_colis set id = (r ->> 'id')::uuid;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
  assert public.delivery_scan((r ->> 'id')::uuid) ->> 'status' = 'pending', 'lecture lancée';
end $$;
reset role;
select pg_temp.reponse('GC-1', jsonb_build_array(
  pg_temp.ligne('STEAK HACHE 4X150G', 'Steak test colis', 3, 'paquet', 7.2, 3, 'paquet', 4),
  pg_temp.ligne('CREME 35% 1L', 'Crème test colis', 2, 'carton', 22.8, 2, 'carton', null),
  pg_temp.ligne('FARINE T55', 'Farine test colis', 5000, 'g', 0.0012, null, '', null),
  pg_temp.ligne('BURRATA VRAC', 'Burrata test colis', 0.75, 'kg', 12, null, '', null)));
do $$
declare
  v_id uuid := (select id from t_colis);
  r jsonb;
begin
  assert public.delivery_auto_run() = 0, 'lu, pas encore validé';
  assert (select quantity = 12 and unit = 'pièce' and unit_price = 1.8 and packs = 3 and pack_name = 'paquet' and pack_size = 4
          from public.delivery_lines where delivery_id = v_id and label like 'STEAK%'), '3 paquets de 4 = 12 pièces';
  assert (select quantity = 12 and unit = 'L' and unit_price = 3.8 from public.delivery_lines where delivery_id = v_id and label like 'CREME%'),
    '2 cartons de 6 L (retenu) = 12 L';
  assert (select quantity = 5 and unit = 'kg' and unit_price = 1.2 from public.delivery_lines where delivery_id = v_id and label like 'FARINE%'), '5000 g = 5 kg';
  assert (select quantity = 6 and unit = 'pièce' and unit_price = 1.5 from public.delivery_lines where delivery_id = v_id and label like 'BURRATA%'),
    '0,75 kg de burrata de 125 g = 6 pièces : ' || (select to_jsonb(l)::text from public.delivery_lines l where delivery_id = v_id and label like 'BURRATA%');
  r := public._delivery_json(v_id);
  assert (select bool_and(x ->> 'unit_issue' = '') from jsonb_array_elements(r -> 'lines') x), 'rien à vérifier';
  assert (select auto_after is not null and auto_error = '' from public.deliveries where id = v_id), 'validation automatique prévue';
  update public.deliveries set auto_after = now() - interval '1 second' where id = v_id;
  assert public.delivery_auto_run() = 1, 'validée toute seule';
end $$;
do $$ begin
  assert (select string_agg(name || '=' || trim_scale(quantity), ', ' order by name) from public.products where merc_key like '% test colis')
         = 'Burrata test colis=6, Crème test colis=12, Farine test colis=5, Steak test colis=12',
    'stock : ' || (select string_agg(name || '=' || quantity, ', ' order by name) from public.products where merc_key like '% test colis');
  assert (select pack_size = 4 and pack_name = 'paquet' from public.products where merc_key = 'steak test colis'), 'le paquet de 4 est retenu';
  assert (select pack_size = 6 and pack_name = 'carton' from public.products where merc_key = 'creme test colis'), 'le carton de la crème ne bouge pas';
  assert (select pack_size is null from public.products where merc_key = 'farine test colis'), 'pas de colis pour la farine';
  assert (select jsonb_array_length(issues) = 0 from public.deliveries where id = (select id from t_colis)), 'aucun écart';
  assert not exists (select 1 from public.email_outbox where kind = 'livraison'), 'rien à signaler au gérant';
end $$;

-- 2. Un bon qui ne colle pas : la réception attend qu'une personne vérifie
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.delivery_open((select id from public.suppliers where name = 'Grossiste Colis Test'), '', null);
  update t_colis set id2 = (r ->> 'id')::uuid;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
  assert public.delivery_scan((r ->> 'id')::uuid) ->> 'status' = 'pending', 'lecture lancée';
end $$;
reset role;
select pg_temp.reponse('GC-2', jsonb_build_array(
  -- Les paquets lus comme des pièces : le paquet de 4 retenu fait le compte.
  pg_temp.ligne('STEAK HACHE', 'Steak test colis', 2, 'pièce', 7.2, 2, 'paquet', null),
  -- Des colis de burrata, sans leur contenu.
  pg_temp.ligne('BURRATA COLIS', 'Burrata test colis', 3, 'colis', 9, 3, 'colis', null),
  -- Un carton de 12 L, alors que d'habitude il fait 6 L.
  pg_temp.ligne('CREME 35% 1L', 'Crème test colis', 12, 'L', 3.8, 1, 'carton', 12),
  -- De la farine comptée en pièces, sans poids connu.
  pg_temp.ligne('FARINE T55', 'Farine test colis', 2, 'pièce', 3, null, '', null),
  -- Un nouveau produit en cartons, sans contenu.
  jsonb_build_object('label', 'SIROP X6', 'product', '', 'quantity', 2, 'unit', 'carton', 'unit_price', 12, 'lot', '', 'use_by', '',
    'new_name', 'Sirop test colis', 'category', 'EPICERIE', 'piece_g', null, 'packs', 2, 'pack_name', 'carton', 'pack_size', null)));
do $$
declare
  v_id uuid := (select id2 from t_colis);
  r jsonb;
  e text;
begin
  perform public.delivery_auto_run();
  r := public._delivery_json(v_id);
  assert (select quantity = 8 and unit = 'pièce' and unit_price = 1.8 from public.delivery_lines where delivery_id = v_id and label = 'STEAK HACHE'),
    '2 paquets lus comme des pièces = 8 pièces';
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' = 'BURRATA COLIS')
         = 'Le bon compte 3 colis. Combien de pièces par colis ?', 'burrata : ' || (r -> 'lines')::text;
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' = 'CREME 35% 1L')
         = 'Le bon dit 12 L par carton, d''habitude 6. Vérifie la quantité.', 'crème';
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' = 'FARINE T55')
         = 'Le bon compte en pièces (2 pièces), le stock en kg. Indique la quantité reçue en kg.', 'farine';
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' = 'SIROP X6')
         = 'Le bon compte 2 cartons. Combien de pièces, de kg ou de litres par carton ?', 'sirop';
  assert (select x ->> 'unit_issue' = '' and (x ->> 'product_pack')::numeric = 4 and x ->> 'product_pack_name' = 'paquet'
          from jsonb_array_elements(r -> 'lines') x where x ->> 'label' = 'STEAK HACHE'), 'le steak est bon, avec son paquet';
  select auto_error into e from public.deliveries where id = v_id;
  assert (select auto_after is null from public.deliveries where id = v_id)
     and e like 'Unité à vérifier. Steak%' is false
     and e like 'Unité à vérifier. Burrata test colis : le bon compte 3 colis. Combien de pièces par colis ? Crème test colis : le bon dit 12 L%',
    'pas de validation automatique : ' || coalesce(e, 'rien');
  assert (r ->> 'auto_in') is null, 'pas de compte à rebours';
end $$;
-- Le compte à rebours de l'appli, ou « Valider maintenant » : refusé, le stock n'a pas bougé.
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb := public.delivery_finish((select id2 from t_colis), true);
begin
  assert r ->> 'status' = 'draft' and r ->> 'auto_error' like 'Unité à vérifier.%', 'toujours à vérifier : ' || (r ->> 'auto_error');
end $$;
reset role;
do $$ begin
  assert (select quantity from public.products where merc_key = 'steak test colis') = 12, 'stock inchangé';
  assert not exists (select 1 from public.merc_products where key = 'sirop test colis'), 'pas de nouveau produit tant que ce n''est pas vérifié';
  -- Un quart d'heure plus tard, le gérant est prévenu (une fois).
  update public.deliveries set scan_at = now() - interval '16 minutes' where id = (select id2 from t_colis);
  perform public.delivery_auto_run();
  perform public.delivery_auto_run();
  assert (select count(*) from public.email_outbox where kind = 'livraison' and to_email = 'boss@nuba.fr'
          and subject = 'Livraison Grossiste Colis Test : réception à finir dans l''appli'
          and body like '%n''a pas pu être réceptionné tout seul : Unité à vérifier. Burrata test colis : le bon compte 3 colis%') = 1,
    'le gérant est prévenu : ' || coalesce((select string_agg(subject, ' / ') from public.email_outbox where kind = 'livraison'), 'rien');
end $$;
delete from public.email_outbox where kind = 'livraison';

-- 3. Théo vérifie : la validation refuse tant qu'une ligne n'est pas indiquée, puis le stock et les colis suivent
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  v_id uuid := (select id2 from t_colis);
  r jsonb;
begin
  begin perform public.delivery_validate(v_id, true, null, ''); raise exception 'TEST: une unité douteuse validée';
  exception when sqlstate 'P0001' then
    if sqlerrm like 'TEST:%' then raise; end if;
    assert sqlerrm like 'Unité à vérifier.%Touche « Vérifier » sur la ligne%', 'message : ' || sqlerrm;
  end;
  -- Ce que l'écran envoie : la ligne vérifiée passe dans l'unité du stock ; le steak reste tel quel.
  r := public.delivery_save(v_id, jsonb_build_array(
    jsonb_build_object('label', 'STEAK HACHE', 'product_id', (select id from public.products where merc_key = 'steak test colis'), 'quantity', 8, 'unit', 'pièce',
      'unit_price', 1.8, 'source', 'scan', 'packs', 2, 'pack_name', 'paquet'),
    jsonb_build_object('label', 'BURRATA COLIS', 'product_id', (select id from public.products where merc_key = 'burrata test colis'), 'quantity', 18, 'unit', 'pièce',
      'unit_price', 1.5, 'source', 'scan', 'packs', 3, 'pack_name', 'colis', 'pack_size', 6, 'unit_ok', true),
    jsonb_build_object('label', 'CREME 35% 1L', 'product_id', (select id from public.products where merc_key = 'creme test colis'), 'quantity', 12, 'unit', 'L',
      'unit_price', 3.8, 'source', 'scan', 'packs', 1, 'pack_name', 'carton', 'pack_size', 12, 'unit_ok', true),
    jsonb_build_object('label', 'FARINE T55', 'product_id', (select id from public.products where merc_key = 'farine test colis'), 'quantity', 2, 'unit', 'pièce',
      'unit_price', 3, 'source', 'scan'),
    jsonb_build_object('label', 'SIROP X6', 'quantity', 12, 'unit', 'pièce', 'unit_price', 2, 'source', 'scan', 'packs', 2, 'pack_name', 'carton',
      'pack_size', 6, 'unit_ok', true, 'new_product', true, 'new_name', 'Sirop test colis', 'new_category', 'EPICERIE')), '{}');
  assert (select string_agg(x ->> 'label', ', ') from jsonb_array_elements(r -> 'lines') x where x ->> 'unit_issue' <> '') = 'FARINE T55',
    'seule la farine reste à vérifier : ' || (r -> 'lines')::text;
  begin perform public.delivery_validate(v_id, true, null, ''); raise exception 'TEST: la farine en pièces validée';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  r := public.delivery_save(v_id, (select jsonb_agg(case when x ->> 'label' = 'FARINE T55'
                                                         then x || '{"quantity": 2.5, "unit": "kg", "unit_price": 1.2, "unit_ok": true}' else x end)
                                   from jsonb_array_elements(r -> 'lines') x), '{}');
  r := public.delivery_validate(v_id, true, null, '');
  assert r ->> 'status' = 'done', 'validée à la main';
end $$;
reset role;
do $$ begin
  assert (select string_agg(name || '=' || trim_scale(quantity), ', ' order by name) from public.products where merc_key like '% test colis')
         = 'Burrata test colis=24, Crème test colis=24, Farine test colis=7.5, Sirop test colis=12, Steak test colis=20',
    'stock : ' || (select string_agg(name || '=' || quantity, ', ' order by name) from public.products where merc_key like '% test colis');
  assert (select pack_size = 6 and pack_name = 'colis' from public.products where merc_key = 'burrata test colis'), 'colis de burrata appris';
  assert (select pack_size = 12 from public.products where merc_key = 'creme test colis'), 'carton de crème vérifié : 12 L retenus';
  assert (select pack_size = 6 and pack_name = 'carton' and unit = 'pièce' from public.products where merc_key = 'sirop test colis'), 'nouveau produit, avec son carton';
  assert (select pack_size = 4 from public.products where merc_key = 'steak test colis'), 'paquet de steak inchangé';
  assert (select status = 'pending' and unit = 'pièce' and price_ht = 2 from public.merc_additions where key = 'sirop test colis'), 'sirop en file pour la mercuriale';
end $$;

-- 4. La lecture suivante connaît les colis
do $$ begin
  assert public._delivery_prompt('') like '%Steak test colis | pièce | Grossiste Colis Test | colis : paquet de 4 pièces%'
     and public._delivery_prompt('') like '%Burrata test colis | pièce | Grossiste Colis Test | colis : colis de 6 pièces%', 'colis donnés à la lecture';
end $$;

-- 5. Corriger le contenu d'un colis dans Stocks : gérant ou responsable des stocks, avec son compte
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare v_p uuid := (select id from public.products where merc_key = 'steak test colis');
begin
  perform public.set_product_pack(v_p, 5, ' Paquet ');
  assert (select pack_size = 5 and pack_name = 'paquet' from public.products where id = v_p), 'corrigé';
  perform public.set_product_pack(v_p, null, '');
  assert (select pack_size is null and pack_name = '' from public.products where id = v_p), 'oublié';
  perform public.set_product_pack(v_p, 4, '');
  assert (select pack_size = 4 and pack_name = 'colis' from public.products where id = v_p), 'nom par défaut';
  begin perform public.set_product_pack(v_p, -1, 'paquet'); raise exception 'TEST: contenu négatif';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
end $$;
set request.jwt.claims = :theo;
do $$
declare v_p uuid := (select id from public.products where merc_key = 'steak test colis');
begin
  begin perform public.set_product_pack(v_p, 10, 'paquet'); raise exception 'TEST: l''équipe change un colis';
  exception when insufficient_privilege then null; end;
  begin update public.products set pack_size = 10 where id = v_p; raise exception 'TEST: colonne modifiable';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ begin
  assert not has_function_privilege('anon', 'public.set_product_pack(uuid, numeric, text)', 'execute')
     and not has_function_privilege('authenticated', 'public._delivery_line_units(uuid)', 'execute')
     and not has_function_privilege('authenticated', 'public._delivery_unit_issue(uuid)', 'execute'), 'droits des fonctions';
  assert (select pack_size = 4 from public.products where merc_key = 'steak test colis'), 'rien changé par l''équipe';
end $$;

-- 6. Relance de la 0043 : données gardées
\ir ../migrations/0043_colis_et_unites.sql
do $$ begin
  assert (select count(*) from public.products where merc_key like '% test colis' and pack_size is not null) = 4, 'colis gardés';
  assert (select count(*) from public.delivery_lines where unit_ok) = 4, 'lignes vérifiées gardées';
end $$;

-- Ménage : la suite des tests ne voit pas ces données.
delete from vault.decrypted_secrets where name = 'anthropic_api_key';
delete from net.sent where url = 'https://api.anthropic.com/v1/messages';
delete from public.deliveries where true;
delete from public.merc_additions where key like '% test colis';
delete from public.stock_moves where product_id in (select id from public.products where merc_key like '% test colis');
delete from public.products where merc_key like '% test colis';
delete from public.suppliers where name = 'Grossiste Colis Test';
delete from public.merc_products where key like '% test colis';
delete from public.merc_product_prices where key like '% test colis';
delete from public.email_outbox where kind = 'livraison';
update public.email_settings set enabled = false, sender_email = '' where true;
