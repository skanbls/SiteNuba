-- Tests de la migration 0046 : les factures d'achat en stock, sans doublon avec les bons de livraison (dossier des
-- factures, tri, lecture, liens facture – bons, inventaire, corrections, droits). Fournisseurs, produits et prix inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Les tests d'avant ont relancé des migrations plus anciennes : on repasse la 0046, ce qui teste aussi sa relance.
\ir ../migrations/0046_factures_achat.sql
update public.profiles set active = true, role = 'responsable' where email = 'theo@nuba.fr';
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.deliveries where true;
delete from public.invoice_files where true;
delete from net.sent where true;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_delivery = true where true;
delete from public.email_outbox where kind = 'livraison';
insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test')
  on conflict (name) do update set decrypted_secret = excluded.decrypted_secret;
update public.merc_sync set key_hash = sha256(convert_to('cle_factures', 'UTF8')), created_at = now() where id;
update public.invoice_settings set start_on = public.service_day() - 10, folder_url = '', synced_at = null where id;
insert into public.suppliers (name) values ('Grossiste Facture Test');
insert into public.merc_products (key, name, category, supplier, unit, position) values
  ('farine test fac', 'Farine test fac', 'EPICERIE', 'Grossiste Facture Test', 'kg', 1),
  ('huile test fac', 'Huile test fac', 'EPICERIE', 'Grossiste Facture Test', 'L', 2),
  ('sucre test fac', 'Sucre test fac', 'EPICERIE', 'Grossiste Facture Test', 'kg', 3);
insert into public.merc_product_prices (key, price_ht) values ('farine test fac', 0.9), ('huile test fac', 2), ('sucre test fac', 1.1);
select count(public._stock_from_merc(k)) from unnest(array['farine test fac', 'huile test fac', 'sucre test fac']) k \gset ignore_
create temp table t_fac (k text primary key, id uuid);
grant select, insert, update on t_fac to anon, authenticated;

-- Ce que la lecture rend (format de _invoice_schema()), et la réponse de Claude pour un fichier.
create function pg_temp.doc(p_type text, p_goods boolean, p_no text, p_date date, p_total numeric, p_refs jsonb, p_lines jsonb,
                            p_supplier text default 'GROSSISTE FACTURE TEST SAS') returns jsonb language sql as $$
  select jsonb_build_object('readable', true, 'doc_type', p_type, 'goods', p_goods, 'supplier', p_supplier, 'bl_number', p_no,
    'bl_date', coalesce(to_char(p_date, 'YYYY-MM-DD'), ''), 'total_ht', p_total, 'remarks', '', 'refs', p_refs, 'lines', p_lines)
$$;
create function pg_temp.ligne(p_label text, p_product text, p_qty numeric, p_unit text, p_price numeric) returns jsonb language sql as $$
  select jsonb_build_object('label', p_label, 'product', p_product, 'quantity', p_qty, 'unit', p_unit, 'unit_price', p_price,
    'line_total', null, 'lot', '', 'use_by', '', 'new_name', '', 'category', '', 'piece_g', null, 'packs', null, 'pack_name', '', 'pack_size', null)
$$;
-- Un fichier du dossier, envoyé par le script Google.
create function pg_temp.fichier(p_drive text, p_data text, p_mime text default 'application/pdf') returns uuid language plpgsql as $$
begin
  perform public.invoice_add('cle_factures', jsonb_build_object('id', p_drive, 'name', p_drive || '.pdf', 'mime', p_mime,
    'created', now(), 'data', p_data));
  return (select id from public.invoice_files where drive_id = p_drive);
end $$;
-- Lire un fichier : la demande part, la réponse arrive, la base la relève.
create function pg_temp.lire(p_file uuid, p_result jsonb) returns text language plpgsql as $$
begin
  perform public._invoice_scan(p_file);
  insert into net._http_response (id, status_code, content)
    select scan_request, 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(
      jsonb_build_object('type', 'text', 'text', p_result::text)))::text
    from public.invoice_files where id = p_file;
  perform public._invoice_poll(p_file);
  return (select status from public.invoice_files where id = p_file);
end $$;
-- Un bon de livraison réceptionné (lignes : [clé, quantité, unité, prix]).
create function pg_temp.bon(p_no text, p_date date, p_lines jsonb) returns uuid language plpgsql as $$
declare v uuid; l jsonb; n int := 0;
begin
  insert into public.deliveries (supplier_id, supplier_name, bl_number, bl_date, scan_status, auto_off)
    values ((select id from public.suppliers where name = 'Grossiste Facture Test'), 'Grossiste Facture Test', p_no, p_date, 'done', true)
    returning id into v;
  for l in select value from jsonb_array_elements(p_lines) loop
    n := n + 1;
    insert into public.delivery_lines (delivery_id, position, label, product_id, quantity, unit, unit_price, source)
      values (v, n, upper(l ->> 0), (select id from public.products where merc_key = l ->> 0), (l ->> 1)::numeric, l ->> 2, (l ->> 3)::numeric, 'scan');
  end loop;
  perform public._delivery_validate(v, true, null, '', null, false);
  return v;
end $$;
create function pg_temp.stock() returns text language sql as $$
  select string_agg(split_part(name, ' ', 1) || '=' || trim_scale(quantity), ', ' order by name) from public.products where merc_key like '%test fac'
$$;

-- 0. Numéros, fournisseurs, bons cités
do $$ begin
  assert public._doc_no('BL-000555') = '555' and public._doc_no('555') = '555' and public._doc_no('FA 2026/00123') = '202600123'
     and public._doc_no('A12') = 'a12' and public._doc_no('7') = '' and public._doc_no(null) = '', 'numéros comparables';
  assert public._supplier_same_name('Sysco', 'SYSCO FRANCE SAS') and public._supplier_same_name('Grossiste Facture Test', 'grossiste facture test')
     and not public._supplier_same_name('Metro', 'Promocash') and not public._supplier_same_name('', 'Metro'), 'fournisseurs';
  assert public._doc_refs('[{"number": "BL 1", "date": "2026-12-01"}, {"number": "", "date": ""}, "rien"]'::jsonb)
         = '[{"date": "2026-12-01", "number": "BL 1"}]'::jsonb, 'bons cités : ' || public._doc_refs('[{"number": "BL 1", "date": "2026-12-01"}, {"number": "", "date": ""}]'::jsonb)::text;
  assert public._invoice_schema() -> 'required' ?& array['doc_type', 'goods', 'refs', 'lines'] and public._invoice_schema() #>> '{properties,refs,type}' = 'array',
    'format de lecture d''une facture';
end $$;

-- 1. Le script Google : clé, plan d'envoi, fichiers
set role anon;
set request.jwt.claims = '';
do $$
declare r jsonb;
begin
  assert public.invoice_plan('mauvaise', '[]') = '{"ok": false, "error": "key"}'::jsonb, 'clé refusée';
  assert public.invoice_add('mauvaise', '{}') = '{"ok": false, "error": "key"}'::jsonb, 'clé refusée (envoi)';
  r := public.invoice_plan('cle_factures', jsonb_build_array(
    jsonb_build_object('id', 'FichierFacA001', 'name', 'Facture A.pdf', 'mime', 'application/pdf', 'size', 90000, 'created', now()),
    jsonb_build_object('id', 'FichierAncien1', 'name', 'Vieille.pdf', 'mime', 'application/pdf', 'size', 90000, 'created', now() - interval '40 days'),
    jsonb_build_object('id', 'FichierWord001', 'name', 'Devis.docx', 'mime', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'size', 9000, 'created', now()),
    jsonb_build_object('id', 'FichierLourd01', 'name', 'Scan.pdf', 'mime', 'application/pdf', 'size', 9000000, 'created', now()),
    jsonb_build_object('id', 'FichierPhotoE1', 'name', 'Courrier.jpg', 'mime', 'image/jpeg', 'size', 50000, 'created', now()),
    jsonb_build_object('id', 'x', 'name', 'mauvais', 'created', now())));
  assert r ->> 'ok' = 'true' and r -> 'send' = '["FichierFacA001", "FichierPhotoE1"]'::jsonb, 'à envoyer : ' || r::text;
end $$;
reset role;
do $$ begin
  assert (select status = 'other' and note like 'Format que l''appli ne lit pas%' and data is null from public.invoice_files where drive_id = 'FichierWord001'), 'Word : pas lu';
  assert (select status = 'error' and error like 'Fichier trop lourd%' from public.invoice_files where drive_id = 'FichierLourd01'), 'trop lourd';
  assert not exists (select 1 from public.invoice_files where drive_id = 'FichierAncien1'), 'arrivé avant le départ : ignoré';
  assert (select synced_at > now() - interval '1 minute' from public.invoice_settings), 'passage du script noté';
end $$;
set role anon;
do $$ begin
  assert public.invoice_add('cle_factures', jsonb_build_object('id', 'FichierFacA001', 'name', 'Facture A.pdf', 'mime', 'application/pdf',
           'created', now(), 'data', 'JVBERi0xLjQgZmFjdHVyZSBB')) = '{"ok": true, "status": "new"}'::jsonb, 'facture A reçue';
  assert public.invoice_add('cle_factures', jsonb_build_object('id', 'FichierFacA001', 'name', 'Facture A.pdf', 'mime', 'application/pdf',
           'created', now(), 'data', 'JVBERi0xLjQgZmFjdHVyZSBB')) ->> 'status' = 'known', 'déjà reçue';
  -- Le même fichier rangé deux fois dans le Drive.
  assert public.invoice_add('cle_factures', jsonb_build_object('id', 'FichierCopieA1', 'name', 'Facture A (1).pdf', 'mime', 'application/pdf',
           'created', now(), 'data', 'JVBERi0xLjQgZmFjdHVyZSBB')) ->> 'status' = 'duplicate', 'copie du même fichier';
  assert public.invoice_add('cle_factures', jsonb_build_object('id', 'FichierPhotoE1', 'name', 'Courrier.jpg', 'mime', 'image/jpeg',
           'created', now(), 'data', 'QUJDREVG')) ->> 'status' = 'new', 'photo reçue';
  assert public.invoice_add('cle_factures', jsonb_build_object('id', 'FichierFaux001', 'name', 'Faux.pdf', 'mime', 'application/pdf',
           'created', now(), 'data', 'pas du base64 !')) ->> 'status' = 'error', 'fichier illisible noté';
  -- Deux fichiers attendent leur lecture : quatre places de plus.
  assert jsonb_array_length(public.invoice_plan('cle_factures', jsonb_build_array(
    jsonb_build_object('id', 'FichierB000001', 'mime', 'application/pdf', 'size', 1000, 'created', now()),
    jsonb_build_object('id', 'FichierB000002', 'mime', 'application/pdf', 'size', 1000, 'created', now()),
    jsonb_build_object('id', 'FichierB000003', 'mime', 'application/pdf', 'size', 1000, 'created', now()),
    jsonb_build_object('id', 'FichierB000004', 'mime', 'application/pdf', 'size', 1000, 'created', now()),
    jsonb_build_object('id', 'FichierB000005', 'mime', 'application/pdf', 'size', 1000, 'created', now()))) -> 'send') = 4, 'six en attente au plus';
  -- Le rôle anon ne lit pas les fichiers.
  begin perform 1 from public.invoice_files; raise exception 'TEST: anon a lu les factures';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 2. La lecture, chaque minute : un PDF part comme document, une photo comme image
do $$
declare b jsonb;
begin
  assert public.delivery_auto_run() = 0, 'rien à valider';
  assert (select count(*) from public.invoice_files where status = 'reading') = 2, 'deux lectures lancées';
  select s.body into b from net.sent s join public.invoice_files f on f.scan_request = s.id where f.drive_id = 'FichierFacA001';
  assert b ->> 'model' = 'claude-haiku-5-5' and b #>> '{messages,0,content,0,type}' = 'document'
     and b #>> '{messages,0,content,0,source,media_type}' = 'application/pdf'
     and b #>> '{output_config,format,schema,properties,refs,type}' = 'array'
     and b #>> '{messages,0,content,1,text}' like 'Tu lis un document arrivé dans le dossier des factures d''achat%Farine test fac | kg%', 'demande : ' || left(b::text, 300);
  select s.body into b from net.sent s join public.invoice_files f on f.scan_request = s.id where f.drive_id = 'FichierPhotoE1';
  assert b #>> '{messages,0,content,0,type}' = 'image' and b #>> '{messages,0,content,0,source,media_type}' = 'image/jpeg', 'photo';
end $$;
-- Le courrier d'un avocat : pas des marchandises, effacé.
insert into net._http_response (id, status_code, content)
  select scan_request, 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(jsonb_build_object('type', 'text',
    'text', pg_temp.doc('autre', false, '', null, null, '[]', '[]', 'Cabinet Test Avocats')::text)))::text
  from public.invoice_files where drive_id = 'FichierPhotoE1';
-- Facture A, n° FA 4100 d'hier : farine, huile, sucre ; elle cite le bon BL 4501 d'avant-hier.
insert into t_fac values ('A', (select id from public.invoice_files where drive_id = 'FichierFacA001'));
insert into net._http_response (id, status_code, content)
  select scan_request, 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(jsonb_build_object('type', 'text',
    'text', pg_temp.doc('facture', true, 'FA 4100', public.service_day() - 1, 27.2,
      jsonb_build_array(jsonb_build_object('number', 'BL 4501', 'date', to_char(public.service_day() - 2, 'YYYY-MM-DD'))),
      jsonb_build_array(pg_temp.ligne('FARINE T55 25KG', 'Farine test fac', 10, 'kg', 0.9), pg_temp.ligne('HUILE TOURNESOL', 'Huile test fac', 5, 'L', 2),
                        pg_temp.ligne('SUCRE SEMOULE', 'Sucre test fac', 2, 'kg', 1.1), pg_temp.ligne('Frais de port', '', 1, '', 6)))::text)))::text
  from public.invoice_files where drive_id = 'FichierFacA001';
do $$
declare
  f public.invoice_files;
  d public.deliveries;
begin
  perform public.delivery_auto_run();
  select * into f from public.invoice_files where drive_id = 'FichierPhotoE1';
  assert f.status = 'other' and f.data is null and f.doc_type = 'autre' and f.delivery_id is null and f.note = 'Pas des marchandises suivies en stock.', 'courrier : ' || to_jsonb(f)::text;
  select * into f from public.invoice_files where drive_id = 'FichierFacA001';
  assert f.status = 'goods' and f.data is null and f.number = 'FA 4100' and f.delivery_id is not null, 'facture A : ' || (to_jsonb(f) - 'data')::text;
  update t_fac set id = f.delivery_id where k = 'A';
  select * into d from public.deliveries where id = f.delivery_id;
  assert d.doc_kind = 'facture' and d.status = 'draft' and d.supplier_id = (select id from public.suppliers where name = 'Grossiste Facture Test')
     and d.bl_number = 'FA 4100' and d.scan_status = 'done' and d.auto_after > now() and d.order_id is null and d.created_by is null
     and d.refs = jsonb_build_array(jsonb_build_object('number', 'BL 4501', 'date', public.service_day() - 2)), 'réception facture : ' || to_jsonb(d)::text;
  assert (select mime = 'application/pdf' and page = 1 from public.delivery_photos where delivery_id = d.id), 'le PDF en page 1';
  assert not exists (select 1 from public.delivery_lines where delivery_id = d.id and new_product), 'une facture ne crée pas de produit';
  assert pg_temp.stock() = 'Farine=0, Huile=0, Sucre=0', 'rien en stock avant la validation';
end $$;

-- 3. Le bon BL 4501 de la même livraison, photographié avant la validation de la facture : farine 10 kg, huile 3 L.
select pg_temp.bon('BL 4501', public.service_day() - 2, '[["farine test fac", 10, "kg", 0.9], ["huile test fac", 3, "L", 2]]') \gset ignore_
do $$ begin
  assert pg_temp.stock() = 'Farine=10, Huile=3, Sucre=0', 'le bon : ' || pg_temp.stock();
  assert (select invoice_id is null from public.deliveries where bl_number = 'BL 4501'), 'facture pas encore validée : pas de lien';
end $$;
-- La facture se valide toute seule : elle ne fait entrer que ce que le bon n'a pas apporté.
update public.deliveries set auto_after = now() - interval '1 second' where id = (select id from t_fac where k = 'A');
do $$
declare
  v uuid := (select id from t_fac where k = 'A');
  j jsonb;
begin
  assert public.delivery_auto_run() = 1, 'facture validée';
  assert pg_temp.stock() = 'Farine=10, Huile=5, Sucre=2', 'facture A : ' || pg_temp.stock();
  assert (select invoice_id = v and link_how = 'reference' from public.deliveries where bl_number = 'BL 4501'), 'bon cité : relié';
  assert (select string_agg(l.label || '=' || coalesce(trim_scale(l.stocked)::text, '-'), ', ' order by l.position) from public.delivery_lines l where l.delivery_id = v)
         = 'FARINE T55 25KG=0, HUILE TOURNESOL=2, SUCRE SEMOULE=2, Frais de port=-', 'ce que chaque ligne a fait entrer';
  assert exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id
                 where p.merc_key = 'huile test fac' and m.delta = 2 and m.reason = 'reception' and m.note = 'Facture Grossiste Facture Test · n° FA 4100'),
    'mouvement de la facture';
  assert not exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id
                     where p.merc_key = 'farine test fac' and m.note like 'Facture%'), 'farine : déjà reçue, rien de plus';
  j := public._delivery_json(v);
  assert j -> 'bons' -> 0 ->> 'bl_number' = 'BL 4501' and j -> 'bons' -> 0 ->> 'link_how' = 'reference' and j ->> 'doc_kind' = 'facture', 'bons de la facture';
  assert (public._delivery_json((select id from public.deliveries where bl_number = 'BL 4501')) -> 'invoice' ->> 'bl_number') = 'FA 4100', 'facture du bon';
  assert (select last_price = 1.1 from public.products where merc_key = 'sucre test fac'), 'prix payé noté';
  -- Rien d'anormal : pas d'e-mail (les frais de port ne sont pas un écart).
  assert not exists (select 1 from public.email_outbox where kind = 'livraison'), 'pas d''e-mail';
end $$;

-- 4. Doublons, avoir, facture ancienne, rien de la mercuriale
do $$
declare v uuid;
begin
  v := pg_temp.fichier('FichierFacA002', 'JVBERi0xLjQgZmFjdHVyZSBBIGJpcw==');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'FA-04100', public.service_day() - 1, 21.2, '[]',
    jsonb_build_array(pg_temp.ligne('FARINE', 'Farine test fac', 10, 'kg', 0.9)), 'Grossiste Facture Test')) = 'duplicate', 'même numéro, même fournisseur';
  v := pg_temp.fichier('FichierAvoir01', 'JVBERi0xLjQgYXZvaXI=');
  assert pg_temp.lire(v, pg_temp.doc('avoir', true, 'AV 12', public.service_day(), -9, '[]',
    jsonb_build_array(pg_temp.ligne('FARINE', 'Farine test fac', 10, 'kg', 0.9)))) = 'other', 'avoir';
  assert (select note = 'Avoir : pas pris en compte dans le stock.' and data is null from public.invoice_files where id = v), 'avoir noté';
  v := pg_temp.fichier('FichierVieux01', 'JVBERi0xLjQgdmlldXg=');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'FA 3900', public.service_day() - 30, 9, '[]',
    jsonb_build_array(pg_temp.ligne('FARINE', 'Farine test fac', 10, 'kg', 0.9)))) = 'old', 'facture d''avant le départ';
  v := pg_temp.fichier('FichierVaiss01', 'JVBERi0xLjQgdmFpc3NlbGxl');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'V 778', public.service_day(), 40, '[]',
    jsonb_build_array(pg_temp.ligne('ASSIETTE CREUSE', '', 12, 'pièce', 3)), 'Arts de la table Test')) = 'other', 'rien de la mercuriale';
  assert (select note like 'Aucun produit de la mercuriale%' and delivery_id is null from public.invoice_files where id = v), 'vaisselle : pas une réception';
  assert (select count(*) from public.deliveries where doc_kind = 'facture') = 1, 'une seule facture en réception';
  assert pg_temp.stock() = 'Farine=10, Huile=5, Sucre=2', 'stock inchangé';
end $$;

-- 5. Un bon arrivé après sa facture : la facture lui laisse la place
do $$
declare
  v uuid;
  r public.deliveries;
begin
  v := pg_temp.fichier('FichierFacB001', 'JVBERi0xLjQgZmFjdHVyZSBC');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'FA 4200', public.service_day(), 3.6, '[]',
    jsonb_build_array(pg_temp.ligne('FARINE T55', 'Farine test fac', 4, 'kg', 0.9)))) = 'goods', 'facture B';
  v := (select delivery_id from public.invoice_files where drive_id = 'FichierFacB001');
  insert into t_fac values ('B', v);
  perform public._delivery_validate(v, true, null, '', null, true);
  assert pg_temp.stock() = 'Farine=14, Huile=5, Sucre=2', 'facture B sans bon : ' || pg_temp.stock();
  perform pg_temp.bon('BL 4600', public.service_day(), '[["farine test fac", 4, "kg", 0.9], ["sucre test fac", 1, "kg", 1.1]]');
  select * into r from public.deliveries where bl_number = 'BL 4600';
  assert r.invoice_id = v and r.link_how = 'date', 'relié par la date et les produits : ' || r.link_how;
  assert pg_temp.stock() = 'Farine=14, Huile=5, Sucre=3', 'farine comptée une fois : ' || pg_temp.stock();
  assert exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id
                 where p.merc_key = 'farine test fac' and m.delta = -4 and m.note = 'Facture Grossiste Facture Test · n° FA 4200 (déjà reçu avec le bon n° BL 4600)'),
    'la facture rend ce que le bon a apporté';
  assert (select stocked = 0 from public.delivery_lines where delivery_id = v), 'facture B : plus rien à elle';
end $$;

-- 6. Compté à l'inventaire entre la livraison et la facture : rien n'entre
do $$
declare v uuid;
begin
  -- Les factures A et B sont entrées il y a deux jours ; l'inventaire d'hier vient après elles.
  update public.deliveries set received_at = now() - interval '2 days' where doc_kind = 'facture';
  insert into public.stock_moves (product_id, delta, quantity_after, reason, done_at)
    values ((select id from public.products where merc_key = 'sucre test fac'), 0, 3, 'inventaire', now() - interval '1 day');
  v := pg_temp.fichier('FichierFacC001', 'JVBERi0xLjQgZmFjdHVyZSBD');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'FA 4300', public.service_day() - 3, 5.5, '[]',
    jsonb_build_array(pg_temp.ligne('SUCRE', 'Sucre test fac', 5, 'kg', 1.1)))) = 'goods', 'facture C';
  v := (select delivery_id from public.invoice_files where drive_id = 'FichierFacC001');
  insert into t_fac values ('C', v);
  perform public._delivery_validate(v, true, null, '', null, true);
  assert pg_temp.stock() = 'Farine=14, Huile=5, Sucre=3', 'sucre déjà compté : ' || pg_temp.stock();
  assert (select issues @> '[{"kind": "counted", "product": "Sucre test fac"}]' from public.deliveries where id = v), 'écart noté';
  assert exists (select 1 from public.email_outbox where kind = 'livraison' and subject = 'Facture Grossiste Facture Test : 1 écart(s)'
                 and body like 'Facture entrée en stock toute seule, d''après le dossier des factures d''achat, facture n° FA 4300.%Compté à l''inventaire depuis la livraison%#/livraisons?l=' || v || '%'),
    'e-mail au gérant : ' || coalesce((select subject || ' / ' || left(body, 200) from public.email_outbox where kind = 'livraison' order by created_at desc limit 1), 'aucun');
end $$;

-- 7. Un bon que la facture ne cite pas : relié à la main par le gérant
do $$
declare v uuid;
begin
  perform pg_temp.bon('BL 4700', public.service_day(), '[["huile test fac", 3, "L", 2]]');
  v := pg_temp.fichier('FichierFacD001', 'JVBERi0xLjQgZmFjdHVyZSBE');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'FA 4400', public.service_day(), 6,
    '[{"number": "BL 4999", "date": ""}]', jsonb_build_array(pg_temp.ligne('HUILE', 'Huile test fac', 3, 'L', 2)))) = 'goods', 'facture D';
  v := (select delivery_id from public.invoice_files where drive_id = 'FichierFacD001');
  insert into t_fac values ('D', v);
  perform public._delivery_validate(v, true, null, '', null, true);
  assert (select invoice_id is null from public.deliveries where bl_number = 'BL 4700'), 'la facture nomme un autre bon : pas de lien';
  assert pg_temp.stock() = 'Farine=14, Huile=11, Sucre=3', 'compté deux fois : ' || pg_temp.stock();
  assert public._delivery_json(v) -> 'link_options' @> jsonb_build_array(jsonb_build_object('bl_number', 'BL 4700')), 'proposé à relier';
end $$;
-- Théo, sans l'accès Stocks, ne relie rien.
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.delivery_link((select id from public.deliveries where bl_number = 'BL 4700'), (select id from t_fac where k = 'D'));
    raise exception 'TEST: Théo a relié sans l''accès';
  exception when insufficient_privilege then null; end;
  begin perform public.invoice_files_list(); raise exception 'TEST: Théo a lu les factures';
  exception when insufficient_privilege then null; end;
  begin perform public.invoice_upload('f.pdf', 'application/pdf', 'JVBERi0x'); raise exception 'TEST: Théo a envoyé une facture';
  exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims = :boss;
do $$
declare
  b uuid := (select id from public.deliveries where bl_number = 'BL 4700');
  v uuid := (select id from t_fac where k = 'D');
begin
  perform public.delivery_link(b, v);
  assert pg_temp.stock() = 'Farine=14, Huile=8, Sucre=3', 'relié : ' || pg_temp.stock();
  assert (select link_how = 'main' from public.deliveries where id = b), 'lien à la main';
  perform public.delivery_link(b, null);
  assert pg_temp.stock() = 'Farine=14, Huile=11, Sucre=3', 'détaché : ' || pg_temp.stock();
  assert (select invoice_id is null and link_how = 'aucune' from public.deliveries where id = b), 'détaché, et plus relié tout seul';
  perform public.delivery_link(b, v);
  assert pg_temp.stock() = 'Farine=14, Huile=8, Sucre=3', 'relié de nouveau';
  begin perform public.delivery_link(v, b); raise exception 'TEST: une facture reliée comme un bon';
  exception when sqlstate 'P0001' then null; end;
end $$;

-- 8. Corriger une ligne après coup : la facture refait son compte
set request.jwt.claims = :theo;
do $$
declare
  a uuid := (select id from t_fac where k = 'A');
  b uuid := (select id from public.deliveries where bl_number = 'BL 4501');
begin
  -- Facture A : 4 L d'huile, pas 5 ; le bon en a apporté 3, la facture n'en garde qu'un.
  perform public.delivery_fix_line((select id from public.delivery_lines where delivery_id = a and label = 'HUILE TOURNESOL'), 4, null, null, false);
  assert pg_temp.stock() = 'Farine=14, Huile=7, Sucre=3', 'huile corrigée sur la facture : ' || pg_temp.stock();
  -- Le bon BL 4501 : 5 L, pas 3 ; la facture n'a plus rien à ajouter.
  perform public.delivery_fix_line((select id from public.delivery_lines where delivery_id = b and label = 'HUILE TEST FAC'), 5, null, null, false);
  assert pg_temp.stock() = 'Farine=14, Huile=8, Sucre=3', 'huile corrigée sur le bon : ' || pg_temp.stock();
  assert (select stocked = 0 from public.delivery_lines where delivery_id = a and label = 'HUILE TOURNESOL'), 'facture : plus d''huile à elle';
  -- Le sucre de la facture A n'était pas pour la Nuba : il sort.
  perform public.delivery_fix_line((select id from public.delivery_lines where delivery_id = a and label = 'SUCRE SEMOULE'), null, null, null, true);
  assert pg_temp.stock() = 'Farine=14, Huile=8, Sucre=1', 'sucre retiré : ' || pg_temp.stock();
  assert exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id
                 where p.merc_key = 'sucre test fac' and m.delta = -2 and m.note = 'Facture Grossiste Facture Test · n° FA 4100 (correction)'), 'mouvement de correction';
end $$;

-- 9. Ajouter une facture depuis l'appli (accès Stocks), et la liste des fichiers
reset role;
insert into public.profile_rights (profile_id, area) select id, 'stocks' from public.profiles where email = 'theo@nuba.fr';
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.invoice_upload('Facture papier.jpg', 'image/jpeg', 'UEFQSUVS');
  assert r ->> 'status' = 'reading' and r ->> 'source' = 'app' and r ->> 'by' = 'Théo' and not r ? 'data', 'envoyée et en lecture : ' || r::text;
  r := public.invoice_files_list();
  assert r -> 'settings' = 'null' and jsonb_array_length(r -> 'files') = 1 and r -> 'files' -> 0 ->> 'name' = 'Facture papier.jpg', 'Théo : les siennes seulement';
  begin perform public.invoice_upload('f.doc', 'application/msword', 'UEFQSUVS'); raise exception 'TEST: format accepté';
  exception when sqlstate 'P0001' then null; end;
  begin perform public.invoice_folder_set('https://drive.google.com/drive/folders/DossierFactures01'); raise exception 'TEST: Théo a changé le dossier';
  exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims = :boss;
do $$
declare r jsonb;
begin
  perform public.invoice_folder_set('https://drive.google.com/drive/u/0/folders/DossierFactures01?usp=sharing');
  r := public.invoice_files_list();
  assert r -> 'settings' ->> 'folder_url' = 'https://drive.google.com/drive/folders/DossierFactures01'
     and (r -> 'settings' ->> 'start_on')::date = public.service_day() - 10, 'réglages : ' || (r -> 'settings')::text;
  assert jsonb_array_length(r -> 'files') >= 12 and not (r -> 'files' -> 0) ? 'data', 'le gérant voit tout';
  begin perform public.invoice_folder_set('https://example.com/pas-un-dossier'); raise exception 'TEST: lien accepté';
  exception when sqlstate 'P0001' then null; end;
end $$;

-- 10. Une lecture qui échoue : le service occupé réessaie, une clé refusée s'arrête ; « Relire »
reset role;
do $$
declare
  v uuid := (select id from public.invoice_files where name = 'Facture papier.jpg');
begin
  insert into net._http_response (id, status_code, content) select scan_request, 529, '{"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}' from public.invoice_files where id = v;
  perform public._invoice_poll(v);
  assert (select status = 'new' and tries = 1 and data is not null from public.invoice_files where id = v), 'occupé : à relire';
  update public.invoice_files set scan_at = now() - interval '3 minutes' where id = v;
  assert public._invoice_auto_run() = 1, 'relancée';
  assert (select status = 'reading' and tries = 2 from public.invoice_files where id = v), 'relue une deuxième fois';
  insert into net._http_response (id, status_code, content) select scan_request, 401, '{"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}}' from public.invoice_files where id = v;
  perform public._invoice_poll(v);
  assert (select status = 'error' and error like 'La clé d''Anthropic est refusée%' and data is not null from public.invoice_files where id = v), 'clé refusée : en erreur';
end $$;
insert into t_fac select 'papier', id from public.invoice_files where name = 'Facture papier.jpg';
insert into t_fac select 'avoir', id from public.invoice_files where drive_id = 'FichierAvoir01';
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  assert public.invoice_retry((select id from t_fac where k = 'papier')) ->> 'status' = 'reading', 'relire';
  begin perform public.invoice_retry((select id from t_fac where k = 'avoir')); raise exception 'TEST: Théo a relu l''avoir';
  exception when sqlstate 'P0001' then null; end;
end $$;

-- 11. Sur l'iPad (code PIN) : la facture se voit dans Livraisons, les fichiers jamais
create temp table t_pin as select null::text as code, null::text as ticket, id as theo from public.profiles where email = 'theo@nuba.fr';
grant select, insert, update on t_pin to anon, authenticated;
set request.jwt.claims = :boss;
select public.set_member_pin((select id from public.profiles where email = 'theo@nuba.fr'), '4823') \gset ignore_
update t_pin set code = (public.add_kiosk((select id from public.sites limit 1), 'iPad factures')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare tok text := (public.claim_kiosk((select code from t_pin))) ->> 'token';
begin
  update t_pin set ticket = (public.kiosk_login(tok, (select theo from t_pin), '4823')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_pin))::text, false) \gset ignore_
do $$
declare j jsonb;
begin
  assert (select count(*) from public.deliveries where doc_kind = 'facture') = 4, 'l''équipe voit les factures : ' || (select count(*) from public.deliveries where doc_kind = 'facture');
  j := public.delivery_get((select id from t_fac where k = 'A'));
  assert j ->> 'doc_kind' = 'facture' and jsonb_array_length(j -> 'bons') = 1, 'détail d''une facture';
  assert (public.delivery_photo((select id from t_fac where k = 'A'), 1) ->> 'mime') = 'application/pdf', 'le PDF se lit';
  begin perform public.invoice_files_list(); raise exception 'TEST: l''iPad a lu les fichiers';
  exception when insufficient_privilege then null; end;
  begin perform public.invoice_upload('f.pdf', 'application/pdf', 'JVBERi0x'); raise exception 'TEST: l''iPad a envoyé une facture';
  exception when insufficient_privilege then null; end;
  begin perform public.delivery_link((select id from public.deliveries where bl_number = 'BL 4700'), null); raise exception 'TEST: l''iPad a détaché un bon';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
do $$ begin
  begin perform public.invoice_files_list(); raise exception 'TEST: un inconnu a lu les fichiers';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 12. Relire une facture à la main (avant sa validation) : le PDF part comme document, avec la consigne des factures
do $$
declare
  v uuid;
  b jsonb;
begin
  v := pg_temp.fichier('FichierFacE001', 'JVBERi0xLjQgZmFjdHVyZSBF');
  assert pg_temp.lire(v, pg_temp.doc('facture', true, 'FA 4500', public.service_day(), 1.8,
    '[]', jsonb_build_array(pg_temp.ligne('FARINE', 'Farine test fac', 2, 'kg', 0.9)))) = 'goods', 'facture E';
  v := (select delivery_id from public.invoice_files where drive_id = 'FichierFacE001');
  update public.deliveries set auto_off = true, auto_after = null where id = v;
  update public.profiles set active = true where email = 'theo@nuba.fr';
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000002"}', true);
  assert public.delivery_scan(v) ->> 'status' = 'pending', 'relue';
  select body into b from net.sent order by id desc limit 1;
  assert b #>> '{messages,0,content,0,type}' = 'document' and b #>> '{output_config,format,schema,properties,doc_type,type}' = 'string', 'relue comme une facture';
  -- Une réception abandonnée ne laisse rien en stock.
  perform public.delivery_delete(v);
  assert (select status = 'goods' and delivery_id is null from public.invoice_files where drive_id = 'FichierFacE001'), 'facture retirée de Livraisons';
  assert pg_temp.stock() = 'Farine=14, Huile=8, Sucre=1', 'stock inchangé';
  assert public._stock_repair() = 0, 'rien à réparer';
end $$;

-- Remise en état
reset role;
delete from public.deliveries where true;
delete from public.invoice_files where true;
delete from public.email_outbox where kind = 'livraison';
delete from net.sent where true;
delete from public.profile_rights where profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
update public.kiosks set revoked_at = now() where revoked_at is null;
update public.invoice_settings set folder_url = '', synced_at = null where id;
delete from public.stock_moves where product_id in (select id from public.products where merc_key like '%test fac');
delete from public.delivery_aliases where true;
delete from public.products where merc_key like '%test fac';
delete from public.merc_product_prices where key like '%test fac';
delete from public.merc_products where key like '%test fac';
delete from public.suppliers where name = 'Grossiste Facture Test';
\ir ../migrations/0046_factures_achat.sql
