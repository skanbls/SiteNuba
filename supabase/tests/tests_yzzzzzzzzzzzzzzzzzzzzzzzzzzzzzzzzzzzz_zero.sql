-- Tests de la migration 0051 : repartir de zéro avant l'inventaire complet (gérant seulement). Données inventées.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Coller la 0051 (deux fois) n'efface rien.
insert into public.products (name, category, unit, quantity, threshold) values ('Farine test zéro', 'Cuisine', 'kg', 12, 2), ('Sel test zéro', 'Cuisine', 'kg', 3, 0);
\ir ../migrations/0051_stock_a_zero.sql
\ir ../migrations/0051_stock_a_zero.sql
update public.profiles set active = true, role = 'responsable' where email = 'theo@nuba.fr';
insert into public.profile_rights (profile_id, area) select id, 'stocks' from public.profiles where email = 'theo@nuba.fr' on conflict do nothing;
do $$ begin
  assert (select quantity from public.products where name = 'Farine test zéro') = 12, 'coller la migration n''efface rien';
end $$;

-- Une livraison validée, une facture lue, des sorties et des mouvements.
insert into public.deliveries (supplier_name, bl_number, bl_date, scan_status, auto_off) values ('Grossiste zéro', 'BL-Z1', public.service_day() - 1, 'done', true);
insert into public.delivery_lines (delivery_id, position, label, product_id, quantity, unit, unit_price, source)
  select d.id, 1, 'FARINE', p.id, 5, 'kg', 1, 'scan' from public.deliveries d, public.products p where d.bl_number = 'BL-Z1' and p.name = 'Farine test zéro';
select public._delivery_validate(id, true, null, '', null, false) from public.deliveries where bl_number = 'BL-Z1' \gset ignore_
insert into public.deliveries (supplier_name, doc_kind, bl_number, bl_date, scan_status, auto_off, status) values ('Grossiste zéro', 'facture', 'FA-Z1', public.service_day() - 1, 'done', true, 'done');
insert into public.invoice_files (drive_id, name, mime, status, delivery_id) select 'FichierZero01', 'fa-z1.pdf', 'application/pdf', 'goods', id from public.deliveries where bl_number = 'FA-Z1';
insert into public.invoice_files (drive_id, name, mime, status, note) values ('FichierZero02', 'courrier.pdf', 'application/pdf', 'other', 'Pas des marchandises suivies en stock.');
insert into public.stock_out (source, ref, product_id, day, qty, label) select 'mijote', 'comptoir|2026-01-01', id, public.service_day() - 1, 1, 'test' from public.products where name = 'Farine test zéro';
update public.stock_settings set out_from = public.service_day() - 20 where id;
-- Le sel est déjà compté aujourd'hui (4 kg), puis une livraison du jour en ajoute 1 : il garde 5 kg.
insert into public.stock_moves (product_id, delta, quantity_after, reason, note, counted_at)
  select id, 1, 4, 'inventaire', '', now() - interval '1 minute' from public.products where name = 'Sel test zéro';
insert into public.stock_moves (product_id, delta, quantity_after, reason, note, done_at)
  select id, 1, 5, 'reception', '', now() - interval '2 days' from public.products where name = 'Sel test zéro';
update public.products set quantity = 5, counted_at = now() - interval '1 minute' where name = 'Sel test zéro';
do $$ begin
  assert (select quantity from public.products where name = 'Farine test zéro') = 17, 'livraison entrée';
end $$;

-- Ni l'équipe, ni un responsable des stocks, ni le gérant sans confirmer.
set role anon;
do $$ begin
  begin perform public.stock_reset('ZERO'); raise exception 'TEST: anon a remis le stock à zéro';
  exception when insufficient_privilege then null; end;
end $$;
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.stock_reset('ZERO'); raise exception 'TEST: un responsable a remis le stock à zéro';
  exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims = :boss;
do $$
declare r jsonb;
begin
  begin perform public.stock_reset('zero ?'); raise exception 'TEST: remise à zéro sans confirmation';
  exception when sqlstate 'P0001' then null; end;
  assert (select quantity from public.products where name = 'Farine test zéro') = 17, 'rien n''a bougé';
  r := public.stock_reset('ZERO');
  assert (r ->> 'bons')::int >= 1 and (r ->> 'factures')::int >= 1 and (r ->> 'mouvements')::int >= 1 and (r ->> 'produits')::int >= 1
     and (r ->> 'gardes')::int >= 1, 'résumé : ' || r::text;
end $$;
reset role;
do $$ begin
  assert not exists (select 1 from public.deliveries) and not exists (select 1 from public.delivery_lines), 'réceptions supprimées';
  assert not exists (select 1 from public.stock_moves where reason <> 'inventaire') and not exists (select 1 from public.stock_out), 'historique effacé, sauf les comptes du jour';
  assert (select count(*) from public.stock_moves m join public.products p on p.id = m.product_id where p.name = 'Sel test zéro') = 1, 'le compte du jour reste';
  assert not exists (select 1 from public.stock_moves m join public.products p on p.id = m.product_id where p.name = 'Farine test zéro'), 'farine : plus rien';
  assert not exists (select 1 from public.products p where (p.quantity <> 0 or p.counted_at is not null)
                       and not exists (select 1 from public.stock_moves m where m.product_id = p.id and m.reason = 'inventaire')), 'tout à zéro';
  assert (select quantity = 5 and counted_at is not null from public.products where name = 'Sel test zéro'), 'déjà compté aujourd''hui : gardé';
  assert (select threshold from public.products where name = 'Farine test zéro') = 2, 'réglages gardés';
  assert (select status = 'old' and delivery_id is null and note like 'Lue avant l''inventaire du %' from public.invoice_files where drive_id = 'FichierZero01'),
    'facture lue : connue, avant l''inventaire';
  assert (select status from public.invoice_files where drive_id = 'FichierZero02') = 'other', 'les autres fichiers ne changent pas';
  assert (select start_on from public.invoice_settings) = public.service_day() + 1, 'les factures d''avant ne comptent plus';
  assert (select out_from = public.service_day() and reset_at > now() - interval '1 minute'
                 and reset_by = (select id from public.profiles where email = 'boss@nuba.fr') from public.stock_settings), 'sorties depuis aujourd''hui';
end $$;
-- L'inventaire remplit le stock.
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  assert public.count_stock(jsonb_build_array(jsonb_build_object('id', (select id from public.products where name = 'Farine test zéro'), 'quantity', 9))) = 1, 'compté';
end $$;
reset role;
do $$ begin
  assert (select quantity from public.products where name = 'Farine test zéro') = 9, 'stock rempli par l''inventaire';
  assert not has_function_privilege('anon', 'public.stock_reset(text)', 'execute'), 'pas par code PIN';
end $$;

-- Nettoyage
delete from public.invoice_files where drive_id like 'FichierZero%';
delete from public.profile_rights where area = 'stocks' and profile_id = (select id from public.profiles where email = 'theo@nuba.fr');
delete from public.stock_moves where product_id in (select id from public.products where name like '% test zéro');
delete from public.products where name like '% test zéro';
