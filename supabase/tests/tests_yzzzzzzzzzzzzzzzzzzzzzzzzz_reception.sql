-- Tests de la migration 0041 : réception automatique des livraisons d'après la photo du bon. Produits et prix inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
-- Des tests plus haut ont relancé des migrations plus anciennes : on repasse la 0041, ce qui teste aussi la relance.
\ir ../migrations/0041_reception_automatique.sql
update public.profiles set active = true where email = 'theo@nuba.fr';
delete from public.deliveries where true;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_delivery = true where true;
delete from public.email_outbox where kind = 'livraison';
insert into public.suppliers (name) values ('Fromager Test Auto');
insert into public.merc_products (key, name, category, supplier, unit, position) values
  ('comte test auto', 'Comté test auto', 'CREMERIE', 'Fromager Test Auto', 'kg', 1),
  ('beurre test auto', 'Beurre test auto', 'CREMERIE', 'Fromager Test Auto', 'kg', 2),
  ('raclette test auto', 'Raclette test auto', 'CREMERIE', 'Fromager Test Auto', 'kg', 3);
insert into public.merc_product_prices (key, price_ht) values ('comte test auto', 18), ('beurre test auto', 9), ('raclette test auto', 12);
insert into public.products (name, category, unit, quantity, unit_price, merc_key) values
  ('Comté test auto', 'CREMERIE', 'kg', 2, 18, 'comte test auto'),
  ('Lait test auto', 'CREMERIE', 'L', 10, 1, null);
create temp table t_rec as select null::uuid as id, null::uuid as ord, null::text as ticket;
grant select, update on t_rec to anon, authenticated;

-- Ce que la lecture rend pour le bon du fromager (format de _delivery_schema()).
create function pg_temp.bon(p_bl text, p_lines jsonb, p_total numeric, p_remarks text) returns jsonb language sql as $$
  select jsonb_build_object('readable', true, 'supplier', 'FROMAGER TEST AUTO', 'bl_number', p_bl, 'bl_date', '2026-12-15',
    'total_ht', p_total, 'remarks', p_remarks, 'lines', p_lines)
$$;
create function pg_temp.ligne(p_label text, p_product text, p_qty numeric, p_unit text, p_price numeric) returns jsonb language sql as $$
  select jsonb_build_object('label', p_label, 'product', p_product, 'quantity', p_qty, 'unit', p_unit, 'unit_price', p_price, 'lot', '', 'use_by', '')
$$;

-- 0. Ce qui n'est pas de la marchandise
do $$ begin
  assert public._delivery_fee('Frais de port') and public._delivery_fee('TRANSPORT') and public._delivery_fee('Éco-participation')
     and public._delivery_fee('Consigne fût 30 L') and public._delivery_fee('Remise 5 %') and public._delivery_fee('Frais de livraison'), 'frais reconnus';
  assert not public._delivery_fee('Bière consignée 33cl') and not public._delivery_fee('Porto rouge') and not public._delivery_fee('Crème fraîche')
     and not public._delivery_fee('Palette de porc') and not public._delivery_fee(null), 'marchandise reconnue';
end $$;

-- 1. Une commande au fromager : 5 kg de comté, 6 L de lait
set role authenticated;
set request.jwt.claims = :boss;
do $$
declare o uuid;
begin
  o := public.save_order(null, (select id from public.suppliers where name = 'Fromager Test Auto'), '', jsonb_build_array(
    jsonb_build_object('product_id', (select id from public.products where name = 'Comté test auto'), 'quantity', 5),
    jsonb_build_object('product_id', (select id from public.products where name = 'Lait test auto'), 'quantity', 6)));
  perform public.send_order(o);
  update t_rec set ord = o;
end $$;

-- 2. Théo photographie le bon et ferme l'appli : la base relève la lecture, puis valide toute seule.
reset role;
insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test')
  on conflict (name) do update set decrypted_secret = excluded.decrypted_secret;
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb;
begin
  r := public.delivery_open((select id from public.suppliers where name = 'Fromager Test Auto'), '', null);
  update t_rec set id = (r ->> 'id')::uuid;
  assert (r ->> 'order_id')::uuid = (select ord from t_rec) and not (r ->> 'auto')::boolean and r -> 'auto_in' = 'null', 'commande reprise : ' || r::text;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
  assert public.delivery_scan((r ->> 'id')::uuid) ->> 'status' = 'pending', 'lecture lancée';
end $$;
reset role;
-- Rien n'est arrivé : la tâche de chaque minute attend.
do $$ begin
  assert public.delivery_auto_run() = 0, 'rien à valider';
  assert (select scan_status = 'pending' and auto_after is null from public.deliveries where id = (select id from t_rec)), 'lecture en cours';
end $$;
insert into net._http_response (id, status_code, content)
  select max(id), 200, jsonb_build_object('stop_reason', 'end_turn', 'content', jsonb_build_array(jsonb_build_object('type', 'text',
    'text', pg_temp.bon('FA-1', jsonb_build_array(
      pg_temp.ligne('COMTE 18 MOIS', 'Comté test auto', 4, 'kg', 18),
      pg_temp.ligne('BEURRE DOUX MOTTE', 'Beurre test auto', 3, 'kg', 9),
      pg_temp.ligne('FROMAGE MYSTERE', '', 1, 'pièce', 5),
      pg_temp.ligne('Frais de port', '', 1, '', 8)), 112, 'Le prix du beurre est difficile à lire.')::text)))::text
  from net.sent where url = 'https://api.anthropic.com/v1/messages';
do $$
declare v_id uuid := (select id from t_rec);
begin
  assert public.delivery_auto_run() = 0, 'lu, mais pas encore validé';
  assert (select scan_status = 'done' and status = 'draft' and bl_number = 'FA-1' and auto_after between now() + interval '110 seconds' and now() + interval '130 seconds'
          from public.deliveries where id = v_id), 'validation prévue dans deux minutes';
  assert (public._delivery_json(v_id) ->> 'auto_in')::int between 110 and 120, 'secondes restantes : ' || (public._delivery_json(v_id) ->> 'auto_in');
  update public.deliveries set auto_after = now() - interval '1 second' where id = v_id;
  assert public.delivery_auto_run() = 1, 'validée toute seule';
end $$;
do $$
declare
  v_id uuid := (select id from t_rec);
  r jsonb := public._delivery_json((select id from t_rec));
begin
  assert r ->> 'status' = 'done' and (r ->> 'auto')::boolean and r ->> 'received_by_name' = 'Théo' and (r ->> 'ok')::boolean
     and r -> 'auto_in' = 'null', 'réceptionnée : ' || (r - 'lines')::text;
  assert (select quantity from public.products where name = 'Comté test auto') = 6, 'comté : 2 + 4';
  assert (select quantity from public.products where merc_key = 'beurre test auto') = 3, 'beurre suivi en stock : 3';
  assert (select quantity from public.products where name = 'Lait test auto') = 10, 'le lait n''est pas arrivé';
  assert not exists (select 1 from public.products where name ilike '%mystere%' or name ilike '%port%'), 'rien d''inventé';
  assert (select skip and unmatched from public.delivery_lines where delivery_id = v_id and label = 'FROMAGE MYSTERE'), 'pas trouvé';
  assert (select skip and not unmatched from public.delivery_lines where delivery_id = v_id and label = 'Frais de port'), 'frais de port : laissés de côté';
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i) = 5, 'écarts : ' || (r -> 'issues')::text;
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i where
            (i ->> 'kind' = 'quantity' and i ->> 'product' = 'Comté test auto' and i ->> 'text' = 'Commandé 5, livré 4 kg')
         or (i ->> 'kind' = 'missing' and i ->> 'product' = 'Lait test auto' and i ->> 'text' = 'Commandé 6 L, pas livré')
         or (i ->> 'kind' = 'extra' and i ->> 'product' = 'Beurre test auto' and i ->> 'text' = 'Livré sans être commandé (3 kg)')
         or (i ->> 'kind' = 'unmatched' and i ->> 'product' = 'FROMAGE MYSTERE' and i ->> 'text' like 'Pas trouvé dans la mercuriale%(1 pièce)')
         or (i ->> 'kind' = 'reading' and i ->> 'text' = 'Lecture à vérifier : Le prix du beurre est difficile à lire.')) = 5,
    'détail des écarts : ' || (r -> 'issues')::text;
  assert (select status = 'received' and reception_ok and received_by = (select id from public.profiles where first_name = 'Théo')
          from public.orders where id = (select ord from t_rec)), 'commande close';
  assert (select string_agg(p.name || '=' || l.received_quantity, ', ' order by p.name) from public.order_lines l join public.products p on p.id = l.product_id
          where l.order_id = (select ord from t_rec)) = 'Comté test auto=4.00, Lait test auto=0.00', 'quantités reçues';
  assert (select count(*) from public.stock_moves where reason = 'reception' and note = 'Livraison Fromager Test Auto · BL FA-1'
          and done_by = (select id from public.profiles where first_name = 'Théo')) = 2, 'mouvements au nom de Théo';
  assert (select count(*) from public.email_outbox where kind = 'livraison' and to_email = 'boss@nuba.fr'
          and subject = 'Livraison Fromager Test Auto : 5 écart(s)'
          and body like 'Réception automatique, d''après la photo du bon prise par Théo, bon n° FA-1.%Lait test auto : Commandé 6 L, pas livré%') = 1,
    'le gérant est prévenu : ' || coalesce((select subject || ' / ' || body from public.email_outbox where kind = 'livraison'), 'rien');
  assert public.delivery_auto_run() = 0, 'une seule fois';
end $$;
delete from vault.decrypted_secrets where name = 'anthropic_api_key';
delete from net.sent where url = 'https://api.anthropic.com/v1/messages';

-- 3. Après coup, Théo corrige deux lignes mal lues : le stock, la commande et les écarts suivent.
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  v_id uuid := (select id from t_rec);
  r jsonb;
begin
  r := public.delivery_fix_line((select id from public.delivery_lines where delivery_id = v_id and label = 'COMTE 18 MOIS'), 5, null, null, false);
  assert (select quantity from public.products where name = 'Comté test auto') = 7, 'comté corrigé : 6 + 1';
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i where i ->> 'kind' = 'quantity') = 0, 'plus d''écart de quantité';
  assert (select received_quantity from public.order_lines l join public.products p on p.id = l.product_id
          where l.order_id = (select ord from t_rec) and p.name = 'Comté test auto') = 5, 'la commande suit';
  r := public.delivery_fix_line((select id from public.delivery_lines where delivery_id = v_id and label = 'FROMAGE MYSTERE'), 1.2, null, 'raclette test auto', false);
  assert (select quantity from public.products where merc_key = 'raclette test auto') = 1.2, 'la raclette entre en stock';
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i where i ->> 'kind' = 'unmatched') = 0, 'trouvée';
  assert (select count(*) from jsonb_array_elements(r -> 'issues') i where i ->> 'kind' = 'extra') = 2, 'raclette hors commande';
  -- Le beurre n'était pas pour nous : il sort du stock.
  r := public.delivery_fix_line((select id from public.delivery_lines where delivery_id = v_id and label = 'BEURRE DOUX MOTTE'), null, null, null, true);
  assert (select quantity from public.products where merc_key = 'beurre test auto') = 0, 'beurre retiré';
  assert (select count(*) from public.stock_moves where note = 'Livraison Fromager Test Auto · BL FA-1 (correction)') = 3, 'corrections notées';
  begin perform public.delivery_fix_line((select id from public.delivery_lines where delivery_id = v_id and label = 'Frais de port'), 1, null, null, false);
    raise exception 'TEST: une ligne sans produit est entrée en stock';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  -- Le contrôle : température notée, puis un problème signalé (un seul e-mail).
  begin perform public.delivery_report(v_id, false, 3.5, ''); raise exception 'TEST: problème sans description';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  r := public.delivery_report(v_id, true, 3.5, '');
  assert (r ->> 'temp')::numeric = 3.5 and (r ->> 'ok')::boolean, 'température notée';
  r := public.delivery_report(v_id, false, 3.5, 'Comté abîmé');
  r := public.delivery_report(v_id, false, 4, 'Comté abîmé, carton écrasé');
  assert not (r ->> 'ok')::boolean and r ->> 'note' = 'Comté abîmé, carton écrasé', 'problème noté';
  assert (select not reception_ok and reception_temp = 4 from public.orders where id = (select ord from t_rec)), 'la commande aussi';
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.email_outbox where kind = 'livraison' and subject = 'Livraison Fromager Test Auto : problème signalé'
          and body like 'Signalé par Théo après la réception, bon n° FA-1.%Problème signalé : Comté abîmé%Température : 3.5 °C%') = 1,
    'un e-mail pour le problème : ' || coalesce((select string_agg(subject, ' | ') from public.email_outbox where kind = 'livraison'), 'rien');
  -- Trop tard pour corriger ou noter.
  update public.deliveries set received_at = now() - interval '8 days' where id = (select id from t_rec);
end $$;
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.delivery_fix_line((select id from public.delivery_lines where delivery_id = (select id from t_rec) and label = 'COMTE 18 MOIS'), 6, null, null, false);
    raise exception 'TEST: correction après 7 jours';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  begin perform public.delivery_report((select id from t_rec), true, 2, ''); raise exception 'TEST: contrôle après 2 jours';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
end $$;

-- 4. Sur l'iPad (code PIN) : Hugo ajoute une page, puis touche « Valider maintenant »
reset role;
set request.jwt.claims = :boss;
update t_rec set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad réception auto')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare
  tok text := (public.claim_kiosk((select ticket from t_rec))) ->> 'token';
  hugo uuid := (select (e ->> 'id')::uuid from jsonb_array_elements(public.kiosk_team(tok)) e where e ->> 'first_name' = 'Hugo');
begin
  update t_rec set ticket = (public.kiosk_login(tok, hugo, '8642')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_rec))::text, false) \gset ignore_
do $$
declare r jsonb;
begin
  r := public.delivery_open(null, 'Fromager Test Auto', null);
  assert r -> 'order_id' = 'null', 'plus de commande en attente';
  update t_rec set id = (r ->> 'id')::uuid;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
end $$;
reset role;
select public._delivery_apply_scan((select id from t_rec), pg_temp.bon('FA-2', jsonb_build_array(pg_temp.ligne('COMTE', 'Comté test auto', 1, 'kg', 18)), 18, '')) \gset ignore_
set role anon;
do $$
declare
  v_id uuid := (select id from t_rec);
  r jsonb;
begin
  r := public.delivery_finish(v_id, false);
  assert r ->> 'status' = 'draft' and (r ->> 'auto_in')::int > 100, 'pas encore l''heure';
  r := public.delivery_wait(v_id);
  assert (r ->> 'auto_in')::int between 290 and 300, 'une page de plus : on attend ' || (r ->> 'auto_in');
  r := public.delivery_finish(v_id, true);
  assert r ->> 'status' = 'done' and (r ->> 'auto')::boolean and r ->> 'received_by_name' = 'Hugo', 'validée par Hugo : ' || (r - 'lines')::text;
  assert jsonb_array_length(r -> 'issues') = 0, 'sans commande, pas d''écart : ' || (r -> 'issues')::text;
  assert public.delivery_finish(v_id, true) ->> 'status' = 'done', 'deux fois sans erreur';
end $$;
reset role;
do $$ begin
  assert (select quantity from public.products where name = 'Comté test auto') = 8, 'comté : 7 + 1';
  assert not exists (select 1 from public.email_outbox where kind = 'livraison' and subject like '%FA-2%' or body like '%FA-2%'), 'conforme : pas d''e-mail';
end $$;

-- 5. « Je vérifie d'abord » : la validation automatique s'arrête ; à la main, chaque ligne doit être reliée.
set role authenticated;
set request.jwt.claims = :theo;
select set_config('request.headers', '', false) \gset ignore_
do $$
declare r jsonb := public.delivery_open((select id from public.suppliers where name = 'Fromager Test Auto'), '', null);
begin
  update t_rec set id = (r ->> 'id')::uuid;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
end $$;
reset role;
select public._delivery_apply_scan((select id from t_rec), pg_temp.bon('FA-3', jsonb_build_array(
  pg_temp.ligne('COMTE', 'Comté test auto', 2, 'kg', 18), pg_temp.ligne('TOMME INCONNUE', '', 1, 'kg', 14)), 50, '')) \gset ignore_
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  v_id uuid := (select id from t_rec);
  r jsonb := public.delivery_hold((select id from t_rec));
begin
  assert (r ->> 'auto_off')::boolean and r -> 'auto_after' = 'null' and r -> 'auto_in' = 'null', 'arrêtée';
  assert public.delivery_finish(v_id, false) ->> 'status' = 'draft', 'l''écran n''y touche plus';
  begin perform public.delivery_validate(v_id, true, null, ''); raise exception 'TEST: ligne inconnue acceptée à la main';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
end $$;
reset role;
do $$ begin
  update public.deliveries set auto_after = now() - interval '1 minute' where id = (select id from t_rec);
  update public.deliveries set auto_after = null where id = (select id from t_rec) and auto_off;
  assert public.delivery_auto_run() = 0 and (select status = 'draft' from public.deliveries where id = (select id from t_rec)), 'pas validée toute seule';
  -- Une nouvelle lecture ne relance pas la validation automatique.
  update public.deliveries set scan_status = 'pending' where id = (select id from t_rec);
  update public.deliveries set scan_status = 'done' where id = (select id from t_rec);
  assert (select auto_after is null from public.deliveries where id = (select id from t_rec)), 'toujours à la main';
  delete from public.deliveries where id = (select id from t_rec);
end $$;

-- 6. Rien de reconnu : pas de validation, la raison est gardée, le gérant est prévenu une fois au bout d'un quart d'heure.
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare r jsonb := public.delivery_open(null, 'Primeur Inconnu Test', null);
begin
  update t_rec set id = (r ->> 'id')::uuid;
  perform public.delivery_add_photo((r ->> 'id')::uuid, 'image/jpeg', 'QUJD');
end $$;
reset role;
select public._delivery_apply_scan((select id from t_rec), pg_temp.bon('X-9', jsonb_build_array(pg_temp.ligne('PRODUIT ILLISIBLE', '', 2, 'kg', 3)), null, '') || '{"supplier": "Primeur Inconnu Test"}') \gset ignore_
do $$
declare v_id uuid := (select id from t_rec);
begin
  update public.deliveries set auto_after = now() - interval '1 second' where id = v_id;
  assert public.delivery_auto_run() = 0, 'pas validée';
  assert (select status = 'draft' and auto_after is null and auto_error like 'Aucun produit de la mercuriale reconnu%' from public.deliveries where id = v_id), 'raison gardée';
  assert (select not skip and not unmatched from public.delivery_lines where delivery_id = v_id), 'lignes intactes';
  assert (public._delivery_json(v_id) ->> 'auto_error') like 'Aucun produit%', 'l''écran la montre';
  assert not exists (select 1 from public.email_outbox where kind = 'livraison' and subject like 'Livraison Primeur Inconnu Test%'), 'pas tout de suite';
  update public.deliveries set scan_at = now() - interval '20 minutes' where id = v_id;
  perform public.delivery_auto_run();
  perform public.delivery_auto_run();
  assert (select count(*) from public.email_outbox where kind = 'livraison' and subject = 'Livraison Primeur Inconnu Test : réception à finir dans l''appli'
          and body like 'Le bon photographié par Théo n''a pas pu être réceptionné tout seul : Aucun produit de la mercuriale reconnu%') = 1,
    'le gérant est prévenu une fois';
  delete from public.deliveries where id = v_id;
  -- Une photo jamais lue (lecture pas activée) : signalée aussi.
  insert into public.deliveries (supplier_name, created_by, created_at) values ('Sans Lecture Test', (select id from public.profiles where first_name = 'Théo'), now() - interval '30 minutes')
    returning id into v_id;
  insert into public.delivery_photos (delivery_id, page, mime, data) values (v_id, 1, 'image/jpeg', 'QUJD');
  perform public.delivery_auto_run();
  assert (select count(*) from public.email_outbox where kind = 'livraison' and subject = 'Livraison Sans Lecture Test : réception à finir dans l''appli'
          and body like '%la lecture automatique n''était pas disponible%') = 1, 'photo jamais lue';
  delete from public.deliveries where id = v_id;
end $$;

-- 7. Droits
do $$ begin
  assert not has_function_privilege('authenticated', 'public.delivery_auto_run()', 'execute')
     and not has_function_privilege('anon', 'public.delivery_auto_run()', 'execute'), 'la tâche de chaque minute : base seulement';
  assert not has_function_privilege('authenticated', 'public._delivery_validate(uuid, boolean, numeric, text, uuid, boolean)', 'execute')
     and not has_function_privilege('anon', 'public._delivery_scan_poll(uuid)', 'execute')
     and not has_function_privilege('authenticated', 'public._delivery_issues(uuid, date, boolean)', 'execute'), 'fonctions internes';
  assert has_function_privilege('anon', 'public.delivery_finish(uuid, boolean)', 'execute') and has_function_privilege('anon', 'public.delivery_hold(uuid)', 'execute')
     and has_function_privilege('anon', 'public.delivery_wait(uuid)', 'execute') and has_function_privilege('anon', 'public.delivery_fix_line(uuid, numeric, uuid, text, boolean)', 'execute')
     and has_function_privilege('anon', 'public.delivery_report(uuid, boolean, numeric, text)', 'execute')
     and has_function_privilege('anon', 'public.delivery_scan_poll(uuid)', 'execute'), 'toute l''équipe, code PIN compris';
end $$;
set role anon;
set request.jwt.claims = '';
do $$ begin
  begin perform public.delivery_finish(gen_random_uuid(), true); raise exception 'TEST: sans compte ni code PIN';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 8. Relance de la 0041 : colonnes et données gardées
\ir ../migrations/0041_reception_automatique.sql
do $$ begin
  assert (select count(*) from public.deliveries where auto and supplier_name = 'Fromager Test Auto') = 2, 'réceptions gardées';
end $$;

-- Ménage : la suite des tests ne voit pas ces données.
delete from public.deliveries where true;
delete from public.stock_moves where product_id in (select id from public.products where merc_key like '% test auto' or name = 'Lait test auto');
delete from public.orders where id = (select ord from t_rec);
delete from public.products where merc_key like '% test auto' or name = 'Lait test auto';
delete from public.suppliers where name = 'Fromager Test Auto';
delete from public.merc_products where key like '% test auto';
delete from public.email_outbox where kind = 'livraison';
update public.email_settings set enabled = false, sender_email = '' where true;
