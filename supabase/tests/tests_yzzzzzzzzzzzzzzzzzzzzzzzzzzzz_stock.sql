-- Tests de la migration 0044 : stock juste (réceptions passées réparées, contrôles à la lecture, dernier prix payé,
-- désignations retenues, contenants, valeur du stock). Produits et prix inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Le test d'avant a relancé la 0043 : on repasse la 0044, ce qui teste aussi la relance.
\ir ../migrations/0044_stock_juste.sql
update public.profiles set active = true where email = 'theo@nuba.fr';
delete from public.deliveries where true;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_delivery = true where true;
delete from public.email_outbox where kind = 'livraison';
insert into public.suppliers (name) values ('Grossiste Stock Test');
insert into public.merc_products (key, name, category, supplier, unit, piece_g, position) values
  ('pdt frites test stock', 'PDT frites test stock', 'FRUITS / LEGUMES', 'Grossiste Stock Test', 'kg', null, 1),
  ('pommes de terre test stock', 'Pommes de terre test stock', 'FRUITS / LEGUMES', 'Grossiste Stock Test', 'kg', null, 2),
  ('farine test stock', 'Farine test stock', 'EPICERIE', 'Grossiste Stock Test', 'kg', null, 3),
  ('sucre test stock', 'Sucre test stock', 'EPICERIE', 'Grossiste Stock Test', 'kg', null, 4),
  ('riz test stock', 'Riz test stock', 'EPICERIE', 'Grossiste Stock Test', 'kg', null, 5),
  ('pago test stock 20 cl', 'Pago test stock 20 cl', 'SIROPS / JUS', 'Grossiste Stock Test', 'L', null, 6),
  ('biere test stock', 'Bière test stock', 'BIERES', 'Grossiste Stock Test', 'L', null, 7),
  ('huile test stock', 'Huile test stock', 'EPICERIE', 'Grossiste Stock Test', 'L', null, 8),
  ('whisky test stock', 'Whisky test stock', 'SPIRITUEUX', 'Grossiste Stock Test', 'L', null, 9),
  ('steak test stock', 'Steak test stock', 'VIANDES / POISSONS', 'Grossiste Stock Test', 'pièce', null, 10),
  ('burrata test stock', 'Burrata test stock', 'CREMERIE', 'Grossiste Stock Test', 'pièce', null, 11);
insert into public.merc_product_prices (key, price_ht, invoice_date, source) values
  ('pdt frites test stock', 0.79, null, 'Ancienne mercuriale'), ('pommes de terre test stock', 0.99, null, ''),
  ('farine test stock', 0.9, null, ''), ('sucre test stock', 1.1, null, ''), ('riz test stock', 2, null, ''),
  ('pago test stock 20 cl', 4.25, '2026-12-08', 'Facture test – Pago 20 cl à 0,85 €'),
  ('biere test stock', 2.96, '2026-12-08', 'Facture test – fût 30 L, 2,55 €/L net + accise 0,41 €/L'),
  ('huile test stock', 1.8, null, ''), ('whisky test stock', 86, null, 'Estimation'),
  ('steak test stock', 1.8, null, ''), ('burrata test stock', 1.5, null, '');
create temp table t_stock (k text primary key, id uuid);
grant select, insert, update on t_stock to anon, authenticated;

-- 0. Contenants devinés
do $$
declare g record;
begin
  select * into g from public._unit_size_guess('Pago orange 20 cl', '');
  assert g.size = 0.2 and g.word = 'bouteille', 'Pago 20 cl : ' || coalesce(g.size::text, 'rien');
  select * into g from public._unit_size_guess('Bière pression', 'Facture – fût 30 L, 2,551 €/L net après ristourne + accise 0,412 €/L');
  assert g.size = 30 and g.word = 'fût', 'fût de 30 L';
  select * into g from public._unit_size_guess('Vin rouge (bouteille)', 'Facture – bouteille 75 cl à 4,95 €');
  assert g.size = 0.75 and g.word = 'bouteille', 'bouteille de 75 cl';
  select * into g from public._unit_size_guess('Vin blanc BIB', 'Facture – BIB IGP Oc chardonnay 10 L');
  assert g.size = 10 and g.word = 'BIB', 'BIB de 10 L';
  select * into g from public._unit_size_guess('Spray de démoulage', 'estimation ; bombe de 500 ml à 8,56 €');
  assert g.size = 0.5 and g.word = 'bombe', 'bombe de 500 ml';
  select * into g from public._unit_size_guess('Tonic (bouteille 1 litre)', '');
  assert g.size = 1, '1 litre';
  select * into g from public._unit_size_guess('Rhum vieux', 'Estimation Nuba 18/11/2026 (remplacée par la 1re facture)');
  assert g.size is null, 'rien d''écrit : rien deviné';
  select * into g from public._unit_size_guess('Bière du moment', 'Tarif net : 3,76 €/L + accises (8,24 €/hl/degré × 8 %) 0,659 €/L');
  assert g.size is null, 'des prix au litre ne sont pas une contenance';
end $$;

-- Les produits suivis, comme avant la 0044 : le stock compte ce que les bons ont fait entrer, quelle que soit l'unité.
do $$
declare k text;
begin
  foreach k in array array['pdt frites test stock', 'farine test stock', 'sucre test stock', 'riz test stock', 'pago test stock 20 cl',
                           'biere test stock', 'huile test stock', 'whisky test stock', 'steak test stock', 'burrata test stock'] loop
    insert into t_stock values (k, public._stock_from_merc(k));
  end loop;
end $$;
update public.products set pack_size = 4, pack_name = 'paquet' where merc_key = 'steak test stock';
do $$ begin
  assert (select unit_size = 0.2 and unit_name = 'bouteille' and unit_size_guess from public.products where merc_key = 'pago test stock 20 cl'),
    'contenant deviné d''après le nom';
  assert (select unit_size = 30 and unit_name = 'fût' and unit_size_guess from public.products where merc_key = 'biere test stock'),
    'contenant deviné d''après la source du prix';
  assert (select unit_size is null from public.products where merc_key = 'farine test stock'), 'rien pour un produit au kg';
  assert (select unit_size is null from public.products where merc_key = 'whisky test stock'), 'rien sans contenance écrite';
end $$;

create function pg_temp.bon_passe(p_bl text, p_label text, p_key text, p_qty numeric, p_unit text, p_price numeric) returns uuid
language plpgsql as $$
declare v_d uuid; v_p uuid := (select id from t_stock where k = p_key);
begin
  insert into public.deliveries (supplier_id, supplier_name, status, bl_number, bl_date, received_at, ok)
    values ((select id from public.suppliers where name = 'Grossiste Stock Test'), 'Grossiste Stock Test', 'done', p_bl, '2026-12-12', now() - interval '3 days', true)
    returning id into v_d;
  insert into public.delivery_lines (delivery_id, position, label, product_id, quantity, unit, unit_price, source)
    values (v_d, 1, p_label, v_p, p_qty, p_unit, p_price, 'scan');
  update public.products set quantity = quantity + p_qty where id = v_p;
  return v_d;
end $$;

-- 1. Les réceptions passées : converties, et le stock corrigé de la différence
do $$
declare n int;
begin
  perform pg_temp.bon_passe('GS-0', 'FARINE T55 5KG', 'farine test stock', 5000, 'g', 0.0009);
  perform pg_temp.bon_passe('GS-0b', 'SUCRE 2KG', 'sucre test stock', 2000, 'g', 0.0011);
  perform pg_temp.bon_passe('GS-0c', 'PAGO ORANGE 20CL', 'pago test stock 20 cl', 24, 'bouteille', 0.85);
  perform pg_temp.bon_passe('GS-0d', 'STEAK X4', 'steak test stock', 3, 'paquet', 7.2);
  perform pg_temp.bon_passe('GS-0e', 'BURRATA', 'burrata test stock', 2, 'colis', 12);
  perform pg_temp.bon_passe('GS-0f', 'RIZ 5KG', 'riz test stock', 5, 'kgs', 2);
  perform pg_temp.bon_passe('GS-0g', 'FUT METEOR 30L', 'biere test stock', 2, 'fût', 88.8);
  -- Le sucre a été compté à l'inventaire après sa livraison : son stock est déjà juste.
  update public.products set quantity = 3 where merc_key = 'sucre test stock';
  insert into public.stock_moves (product_id, delta, quantity_after, reason, done_at)
    values ((select id from t_stock where k = 'sucre test stock'), -1997, 3, 'inventaire', now() - interval '2 days');
  n := public._stock_repair();
  assert n = 5, 'cinq lignes converties : ' || n;
  assert public._stock_repair() = 0, 'une seule fois';
end $$;
do $$ begin
  assert (select string_agg(p.name || '=' || trim_scale(p.quantity), ', ' order by p.name) from public.products p where p.merc_key like '%test stock%' and p.quantity > 0)
         = 'Bière test stock=60, Burrata test stock=2, Farine test stock=5, Pago test stock 20 cl=4.8, Riz test stock=5, Steak test stock=12, Sucre test stock=3',
    'stock : ' || (select string_agg(p.name || '=' || p.quantity, ', ' order by p.name) from public.products p where p.merc_key like '%test stock%' and p.quantity > 0);
  assert (select quantity = 5 and unit = 'kg' and unit_price = 0.9 from public.delivery_lines where label = 'FARINE T55 5KG'), 'ligne de farine convertie';
  assert (select quantity = 4.8 and unit = 'L' and unit_price = 4.25 from public.delivery_lines where label = 'PAGO ORANGE 20CL'), '24 bouteilles de 20 cl = 4,8 L';
  assert (select quantity = 60 and unit = 'L' and unit_price = 2.96 from public.delivery_lines where label = 'FUT METEOR 30L'), '2 fûts de 30 L = 60 L';
  assert (select quantity = 5 and unit = 'kg' from public.delivery_lines where label = 'RIZ 5KG'), 'kgs écrit kg';
  assert (select quantity = 2 and unit = 'colis' from public.delivery_lines where label = 'BURRATA'), 'colis sans contenu : pas touché';
  assert (select count(*) from public.stock_repairs where done) = 5 and (select count(*) from public.stock_repairs where not done) = 1, 'corrections notées';
  assert (select moved = 0 from public.stock_repairs r join public.delivery_lines l on l.id = r.line_id where l.label = 'SUCRE 2KG'),
    'inventaire fait depuis : stock pas touché';
  assert (select moved = -4995 from public.stock_repairs r join public.delivery_lines l on l.id = r.line_id where l.label = 'FARINE T55 5KG'), 'farine : 4 995 retirés';
  assert exists (select 1 from public.stock_moves where reason = 'ajustement' and delta = -4995
                 and note = 'Correction d''unité · livraison Grossiste Stock Test · BL GS-0 du 12/12 : 5000 g → 5 kg'), 'mouvement noté';
end $$;

-- 2. La valeur du stock et ce qui paraît faux (gérant), puis la correction
update public.products set quantity = 3000 where merc_key = 'huile test stock';      -- des millilitres comptés comme des litres
update public.products set quantity = 20 where merc_key = 'whisky test stock';       -- 20 L à 86 € : 1 720 €
update public.products set quantity = 80 where merc_key = 'riz test stock';          -- 80 kg, on en reçoit 5 d'un coup
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare
  r jsonb := public.stock_check();
  x jsonb;
begin
  assert (r ->> 'total')::numeric = (select round(sum(round(quantity * coalesce(last_price, nullif(unit_price, 0), 0), 2)), 2)
                                       from public.products where active and quantity > 0), 'total : ' || (r ->> 'total');
  select e into x from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Huile test stock';
  assert x ->> 'flag' = 'grams' and (x ->> 'suggest')::numeric = 3 and (x ->> 'value')::numeric = 5400, 'huile : ' || x::text;
  select e into x from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Whisky test stock';
  assert x ->> 'flag' = 'high' and (x ->> 'value')::numeric = 1720 and x ->> 'price_from' = 'mercuriale', 'whisky : ' || x::text;
  select e into x from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Riz test stock';
  assert x ->> 'flag' = 'usual' and (x ->> 'usual')::numeric = 5, 'riz : ' || x::text;
  select e into x from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Bière test stock';
  assert x ->> 'flag' is null and (x ->> 'unit_size')::numeric = 30 and x ->> 'unit_name' = 'fût', 'bière : ' || x::text;
  assert (select count(*) from jsonb_array_elements(r -> 'products') e where e ->> 'name' like '%test stock%' and e ->> 'flag' is not null) = 3,
    'trois produits à vérifier';
  assert (r -> 'products' -> 0 ->> 'flag') is not null, 'ce qui paraît faux d''abord';
  assert (select count(*) from jsonb_array_elements(r -> 'repairs') e where e ->> 'done' = 'false' and e ->> 'product' = 'Burrata test stock'
          and e ->> 'before_unit' = 'colis' and e ->> 'bl_number' = 'GS-0e') = 1, 'burrata à vérifier : ' || (r -> 'repairs')::text;
  assert (select count(*) from jsonb_array_elements(r -> 'repairs') e where e ->> 'done' = 'true') = 5, 'cinq corrections';
  -- Corriger : 3 L d'huile ; le contenu du colis de burrata reprend sa réception.
  assert public.stock_correct((select id from t_stock where k = 'huile test stock'), 3, 'Compté en ml') = 3, 'huile corrigée';
  perform public.set_product_pack((select id from t_stock where k = 'burrata test stock'), 8, 'colis');
  r := public.stock_check();
  assert not exists (select 1 from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Huile test stock' and e ->> 'flag' is not null), 'huile juste';
  select e into x from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Huile test stock';
  assert jsonb_typeof(x -> 'move') = 'null', 'pas d''entrée à montrer : ' || x::text;
  select e into x from jsonb_array_elements(r -> 'products') e where e ->> 'name' = 'Burrata test stock';
  assert (x -> 'move' ->> 'delta')::numeric = 14 and x -> 'move' ->> 'reason' = 'ajustement'
     and x -> 'move' ->> 'note' like 'Correction d''unité%2 colis → 16 pièce', 'la plus grosse entrée : ' || x::text;
  assert not exists (select 1 from jsonb_array_elements(r -> 'repairs') e where e ->> 'done' = 'false'), 'plus rien à vérifier';
  -- Le contenant se corrige ; la mercuriale ne le change plus ensuite (plus bas).
  perform public.set_product_unit_size((select id from t_stock where k = 'pago test stock 20 cl'), 0.25, ' Bouteille ');
  assert (select unit_size = 0.25 and unit_name = 'Bouteille' and not unit_size_guess from public.products where merc_key = 'pago test stock 20 cl'), 'contenant corrigé';
  begin perform public.set_product_unit_size((select id from t_stock where k = 'pago test stock 20 cl'), 0, 'bouteille'); raise exception 'TEST: contenance nulle';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
end $$;
reset role;
do $$ begin
  perform public._product_from_merc((select id from t_stock where k = 'pago test stock 20 cl'));
  assert (select unit_size = 0.25 and unit_name = 'Bouteille' and not unit_size_guess from public.products where merc_key = 'pago test stock 20 cl'),
    'la mercuriale ne touche pas un contenant vérifié';
  update public.products set unit_size = 0.2, unit_name = 'bouteille' where merc_key = 'pago test stock 20 cl';
  assert (select quantity = 3 from public.products where merc_key = 'huile test stock')
     and exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id
                 where p.merc_key = 'huile test stock' and m.reason = 'ajustement' and m.delta = -2997 and m.note = 'Compté en ml'
                   and m.done_by = (select id from public.profiles where email = 'boss@nuba.fr')), 'correction notée avec son auteur';
  assert (select quantity = 16 from public.products where merc_key = 'burrata test stock')
     and (select quantity = 16 and unit = 'pièce' and unit_price = 1.5 from public.delivery_lines where label = 'BURRATA'), '2 colis de 8 = 16 burratas';
  assert public._delivery_prompt('') like '%Pago test stock 20 cl | L | Grossiste Stock Test | bouteille de 0,2 L%', 'contenant vérifié donné à la lecture';
  assert public._delivery_prompt('') like '%Ne relie une ligne qu''à un produit qui est bien le même%' and public._delivery_prompt('') like '%line_total%', 'consigne';
  assert public._delivery_prompt('') not like '%Bière test stock | L | Grossiste Stock Test | fût%', 'contenant deviné : pas donné';
  assert public._delivery_schema() #> '{properties,lines,items,required}' ? 'line_total', 'montant de ligne demandé';
end $$;
-- L'équipe ne voit ni ne corrige la valeur du stock ; pas de code PIN.
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.stock_check(); raise exception 'TEST: valeur du stock lue par l''équipe';
  exception when insufficient_privilege then null; end;
  begin perform public.stock_correct((select id from t_stock where k = 'riz test stock'), 1, ''); raise exception 'TEST: correction par l''équipe';
  exception when insufficient_privilege then null; end;
  begin perform public.set_product_unit_size((select id from t_stock where k = 'riz test stock'), 1, 'sac'); raise exception 'TEST: contenant par l''équipe';
  exception when insufficient_privilege then null; end;
  begin update public.products set unit_size = 2 where merc_key = 'riz test stock'; raise exception 'TEST: colonne modifiable';
  exception when insufficient_privilege then null; end;
  assert not exists (select 1 from public.stock_repairs), 'corrections cachées à l''équipe';
end $$;
reset role;
do $$ begin
  assert not has_function_privilege('anon', 'public.stock_check()', 'execute')
     and not has_function_privilege('anon', 'public.stock_correct(uuid, numeric, text)', 'execute')
     and not has_function_privilege('anon', 'public.set_product_unit_size(uuid, numeric, text)', 'execute')
     and not has_function_privilege('authenticated', 'public._stock_repair(uuid)', 'execute')
     and not has_function_privilege('authenticated', 'public._price_ref(uuid, text, timestamptz, uuid)', 'execute')
     and not has_function_privilege('authenticated', 'public._delivery_alias_learn(uuid, text, uuid)', 'execute'), 'droits des fonctions';
  assert not has_table_privilege('authenticated', 'public.delivery_aliases', 'select')
     and not has_table_privilege('anon', 'public.stock_repairs', 'select'), 'droits des tables';
end $$;

-- 3. Des bons lus : prix comparé au dernier bon, désignations retenues, chiffres contrôlés
create function pg_temp.ligne(p_label text, p_product text, p_qty numeric, p_unit text, p_price numeric, p_total numeric)
returns jsonb language sql as $$
  select jsonb_build_object('label', p_label, 'product', p_product, 'quantity', p_qty, 'unit', p_unit, 'unit_price', p_price, 'line_total', p_total,
    'lot', '', 'use_by', '', 'new_name', '', 'category', '', 'piece_g', null, 'packs', null, 'pack_name', '', 'pack_size', null)
$$;
create function pg_temp.reponse(p_bl text, p_lines jsonb) returns void language sql as $$
  insert into net._http_response (id, status_code, content)
    select max(id), 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(jsonb_build_object('type', 'text',
      'text', jsonb_build_object('readable', true, 'supplier', 'GROSSISTE STOCK TEST', 'bl_number', p_bl, 'bl_date', '2026-12-15',
        'total_ht', null, 'remarks', '', 'lines', p_lines)::text)))::text
    from net.sent where url = 'https://api.anthropic.com/v1/messages'
$$;
create function pg_temp.ouvrir(p_k text) returns void language plpgsql as $$
declare r jsonb;
begin
  r := public.delivery_open((select id from public.suppliers where name = 'Grossiste Stock Test'), '', null);
  insert into t_stock values (p_k, (r ->> 'id')::uuid);
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
  assert public.delivery_scan((r ->> 'id')::uuid) ->> 'status' = 'pending', 'lecture lancée';
end $$;
grant execute on function pg_temp.ouvrir(text) to authenticated;
create function pg_temp.valider_seule(p_k text) returns void language plpgsql as $$
begin
  update public.deliveries set auto_after = now() - interval '1 second' where id = (select id from t_stock where k = p_k);
  assert public.delivery_auto_run() = 1, 'validée toute seule : ' || coalesce((select auto_error from public.deliveries where id = (select id from t_stock where k = p_k)), '');
end $$;
insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test')
  on conflict (name) do update set decrypted_secret = excluded.decrypted_secret;

-- GS-1 : les frites à 1,25 € le kg (la mercuriale dit 0,79 €), le Pago en bouteilles.
set role authenticated;
set request.jwt.claims = :theo;
select pg_temp.ouvrir('GS-1');
reset role;
select pg_temp.reponse('GS-1', jsonb_build_array(
  pg_temp.ligne('FRITES 9MM 2,5KG', 'PDT frites test stock', 10, 'kg', null, 12.5),
  pg_temp.ligne('PAGO ORANGE 20CL', 'Pago test stock 20 cl', 24, 'bouteille', 0.85, 20.4)));
do $$
declare
  v_id uuid := (select id from t_stock where k = 'GS-1');
  r jsonb;
  x jsonb;
begin
  assert public.delivery_auto_run() = 0, 'lu';
  assert (select unit_price = 1.25 and line_total = 12.5 from public.delivery_lines where delivery_id = v_id and label like 'FRITES%'), 'prix tiré du montant de la ligne';
  assert (select quantity = 4.8 and unit = 'L' and unit_price = 4.25 from public.delivery_lines where delivery_id = v_id and label like 'PAGO%'), 'bouteilles en litres';
  r := public._delivery_json(v_id);
  select e into x from jsonb_array_elements(r -> 'lines') e where e ->> 'label' like 'FRITES%';
  assert (x ->> 'ref_price')::numeric = 0.79 and x ->> 'ref_from' = 'mercuriale' and x ->> 'unit_issue' = '', 'frites : ' || x::text;
  select e into x from jsonb_array_elements(r -> 'lines') e where e ->> 'label' like 'PAGO%';
  assert (x ->> 'product_unit_size')::numeric = 0.2 and x ->> 'product_unit_name' = 'bouteille', 'pago : ' || x::text;
  perform pg_temp.valider_seule('GS-1');
  assert (select issues from public.deliveries where id = v_id) @> jsonb_build_array(jsonb_build_object('kind', 'price', 'product', 'PDT frites test stock',
           'text', 'Prix en hausse de 58 % par rapport à la mercuriale (0,79 € → 1,25 € / kg)')), 'écart avec la mercuriale : ' || (select issues::text from public.deliveries where id = v_id);
  assert (select last_price = 1.25 and last_price_at = '2026-12-15' from public.products where merc_key = 'pdt frites test stock'), 'dernier prix payé';
  assert exists (select 1 from public.delivery_aliases a join public.products p on p.id = a.product_id
                 where a.label_key = 'frites 9mm 2 5kg' and p.merc_key = 'pdt frites test stock'), 'désignation retenue';
end $$;
delete from public.email_outbox where kind = 'livraison';

-- GS-2 : même prix ; la lecture se trompe de produit, la désignation retenue la corrige.
set role authenticated;
set request.jwt.claims = :theo;
select pg_temp.ouvrir('GS-2');
reset role;
select pg_temp.reponse('GS-2', jsonb_build_array(pg_temp.ligne('FRITES 9MM 2,5KG', 'Pommes de terre test stock', 10, 'kg', 1.25, 12.5)));
do $$
declare v_id uuid := (select id from t_stock where k = 'GS-2');
begin
  perform public.delivery_auto_run();
  assert (select p.merc_key = 'pdt frites test stock' and l.merc_key is null from public.delivery_lines l join public.products p on p.id = l.product_id
          where l.delivery_id = v_id), 'les frites, pas les pommes de terre';
  assert ((public._delivery_json(v_id) -> 'lines' -> 0) ->> 'ref_from') = 'bon', 'comparé au dernier bon';
  perform pg_temp.valider_seule('GS-2');
  assert (select jsonb_array_length(issues) = 0 from public.deliveries where id = v_id), 'plus d''écart de prix à 1,25 € : '
    || (select issues::text from public.deliveries where id = v_id);
  assert not exists (select 1 from public.email_outbox where kind = 'livraison'), 'rien à signaler';
  assert (select quantity = 20 from public.products where merc_key = 'pdt frites test stock'), '20 kg de frites';
end $$;

-- GS-3 : des chiffres qui ne tiennent pas debout ; la réception attend qu'on vérifie.
set role authenticated;
set request.jwt.claims = :theo;
select pg_temp.ouvrir('GS-3');
reset role;
select pg_temp.reponse('GS-3', jsonb_build_array(
  pg_temp.ligne('FRITES 9MM 2,5KG', '', 4, 'kg', 1.25, 12.5),            -- 4 cartons de 2,5 kg lus « 4 kg »
  pg_temp.ligne('FARINE T55 SAC 25KG', 'Farine test stock', 1, 'kg', 22.5, 22.5),   -- 1 sac lu « 1 kg » à 22,50 €
  pg_temp.ligne('SUCRE', 'Sucre test stock', 2000, 'kg', null, null)));             -- des grammes lus comme des kilos
do $$
declare
  v_id uuid := (select id from t_stock where k = 'GS-3');
  r jsonb;
  e text;
begin
  perform public.delivery_auto_run();
  r := public._delivery_json(v_id);
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' like 'FRITES%')
         = 'Quantité × prix = 5,00 €, le bon dit 12,50 € pour cette ligne. Indique la quantité reçue en kg.', 'frites : ' || (r -> 'lines')::text;
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' like 'FARINE%')
         = 'Prix lu : 22,50 € / kg, d''habitude 0,90 € / kg. Indique la quantité reçue en kg.', 'farine';
  assert (select x ->> 'unit_issue' from jsonb_array_elements(r -> 'lines') x where x ->> 'label' = 'SUCRE')
         = 'Quantité inhabituelle : 2000 kg (au plus 2 reçus d''un coup jusqu''ici). Indique la quantité reçue en kg.', 'sucre';
  select auto_error into e from public.deliveries where id = v_id;
  assert e like 'Unité à vérifier. PDT frites test stock : quantité × prix = 5,00 €%Farine test stock : prix lu%'
     and (select auto_after is null from public.deliveries where id = v_id), 'pas de validation seule : ' || coalesce(e, 'rien');
end $$;
-- Théo vérifie : 10 kg de frites, 25 kg de farine, 2 kg de sucre.
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  v_id uuid := (select id from t_stock where k = 'GS-3');
  r jsonb := public.delivery_get(v_id);
begin
  begin perform public.delivery_validate(v_id, true, null, ''); raise exception 'TEST: chiffres douteux validés';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  r := public.delivery_save(v_id, (select jsonb_agg(case
      when x ->> 'label' like 'FRITES%' then x || '{"quantity": 10, "unit_price": 1.25, "unit_ok": true}'
      when x ->> 'label' like 'FARINE%' then x || '{"quantity": 25, "unit_price": 0.9, "unit_ok": true}'
      else x || '{"quantity": 2, "unit_ok": true}' end) from jsonb_array_elements(r -> 'lines') x), '{}');
  assert (select bool_and(x ->> 'unit_issue' = '') from jsonb_array_elements(r -> 'lines') x), 'vérifié : ' || (r -> 'lines')::text;
  assert (select count(*) from public.delivery_lines where delivery_id = v_id and line_total is not null) = 2, 'montants gardés';
  r := public.delivery_validate(v_id, true, null, '');
  assert r ->> 'status' = 'done' and jsonb_array_length(r -> 'issues') = 0, 'validée sans écart : ' || (r -> 'issues')::text;
  -- Après coup : ces frites étaient des pommes de terre ; la désignation suit la correction.
  r := public.delivery_fix_line((select id from public.delivery_lines where delivery_id = v_id and label like 'FRITES%'), null, null, 'pommes de terre test stock', false);
end $$;
reset role;
do $$ begin
  assert exists (select 1 from public.delivery_aliases a join public.products p on p.id = a.product_id
                 where a.label_key = 'frites 9mm 2 5kg' and p.merc_key = 'pommes de terre test stock'), 'désignation corrigée';
end $$;
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  perform public.delivery_fix_line((select id from public.delivery_lines where delivery_id = (select id from t_stock where k = 'GS-3') and label like 'FRITES%'),
    null, null, null, true);
end $$;
reset role;
do $$ begin
  assert not exists (select 1 from public.delivery_aliases where label_key = 'frites 9mm 2 5kg'), 'désignation oubliée';
  assert (select string_agg(p.name || '=' || trim_scale(p.quantity), ', ' order by p.name) from public.products p
          where p.merc_key in ('pdt frites test stock', 'pommes de terre test stock', 'farine test stock', 'sucre test stock'))
         = 'Farine test stock=30, PDT frites test stock=20, Pommes de terre test stock=0, Sucre test stock=5',
    'stock : ' || (select string_agg(p.name || '=' || p.quantity, ', ' order by p.name) from public.products p
                   where p.merc_key in ('pdt frites test stock', 'pommes de terre test stock', 'farine test stock', 'sucre test stock'));
end $$;

-- GS-4 : les frites passent à 1,40 € : écart avec le dernier bon ; puis la mercuriale, plus récente, reprend la main.
set role authenticated;
set request.jwt.claims = :theo;
select pg_temp.ouvrir('GS-4');
reset role;
select pg_temp.reponse('GS-4', jsonb_build_array(pg_temp.ligne('FRITES 9MM 2,5KG', 'PDT frites test stock', 10, 'kg', 1.4, 14)));
do $$
declare
  v_id uuid := (select id from t_stock where k = 'GS-4');
  v_p uuid := (select id from t_stock where k = 'pdt frites test stock');
  r record;
begin
  perform public.delivery_auto_run();
  perform pg_temp.valider_seule('GS-4');
  assert (select issues from public.deliveries where id = v_id) = jsonb_build_array(jsonb_build_object('kind', 'price', 'product', 'PDT frites test stock',
           'text', 'Prix en hausse de 12 % par rapport au dernier bon (1,25 € → 1,40 € / kg)')), 'écart : ' || (select issues::text from public.deliveries where id = v_id);
  assert (select last_price = 1.4 from public.products where id = v_p), 'dernier prix : 1,40 €';
  update public.merc_product_prices set price_ht = 1.35, invoice_date = '2026-12-20' where key = 'pdt frites test stock';
  perform public._product_from_merc(v_p);
  assert (select last_price is null and unit_price = 1.35 from public.products where id = v_p), 'la mercuriale plus récente fait foi';
  select * into r from public._price_ref(v_p, null, now() + interval '1 minute', null);
  assert r.price = 1.35 and r.src = 'mercuriale', 'référence : mercuriale';
end $$;

-- 4. Relance de la 0044 : rien n'est corrigé deux fois
\ir ../migrations/0044_stock_juste.sql
do $$ begin
  assert (select string_agg(p.name || '=' || trim_scale(p.quantity), ', ' order by p.name) from public.products p
          where p.merc_key in ('farine test stock', 'pago test stock 20 cl', 'steak test stock', 'biere test stock', 'burrata test stock'))
         = 'Bière test stock=60, Burrata test stock=16, Farine test stock=30, Pago test stock 20 cl=9.6, Steak test stock=12', 'stock gardé';
  assert (select count(*) from public.stock_repairs where done) = 6, 'corrections gardées';
  assert (select unit_size = 0.2 and not unit_size_guess from public.products where merc_key = 'pago test stock 20 cl'), 'contenant vérifié gardé';
end $$;

-- Ménage : la suite des tests ne voit pas ces données.
delete from vault.decrypted_secrets where name = 'anthropic_api_key';
delete from net.sent where url = 'https://api.anthropic.com/v1/messages';
delete from public.deliveries where true;
delete from public.delivery_aliases where true;
delete from public.stock_moves where product_id in (select id from public.products where merc_key like '%test stock%');
delete from public.products where merc_key like '%test stock%';
delete from public.suppliers where name = 'Grossiste Stock Test';
delete from public.merc_products where key like '%test stock%';
delete from public.email_outbox where kind = 'livraison';
update public.email_settings set enabled = false, sender_email = '' where true;
