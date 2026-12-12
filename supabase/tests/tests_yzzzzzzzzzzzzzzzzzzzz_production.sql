-- Tests de la migration 0036 : production du jour de la cuisine Nuba. Fiches et quantités inventées.
\set ON_ERROR_STOP on
\set boss   '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo   '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
\set ines   '''{"sub":"00000000-0000-0000-0000-000000000005"}'''
reset role;
reset request.headers;
update public.profiles set active = true where email in ('theo@nuba.fr', 'ines@nuba.fr');
delete from public.profile_rights where area = 'production';
delete from public.prod_needs where true;
delete from public.prod_checks where true;
insert into public.menu_items (kind, name, position, portions, yield_qty, yield_unit, recipe_unit) values
  ('plat', 'Burger essai', 9001, 1, null, '', ''),
  ('boisson', 'Spritz essai', 9002, 1, null, '', ''),
  ('preparation', 'Sauce essai (maison)', 9003, 1, 1, 'kg', 'g')
on conflict do nothing;
create temp table t_prod as select public.service_day() as d, null::text as ticket;
grant select, update on t_prod to anon, authenticated;

-- 1. Un équipier lit et coche, mais n'écrit pas les besoins
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare d date := (select d from t_prod);
begin
  begin perform public.prod_save(d, 'plat', 'Burger essai', 10, 0, ''); raise exception 'TEST: un équipier a écrit un besoin';
  exception when insufficient_privilege then null; end;
  begin perform public.prod_copy(d - 7, d, false); raise exception 'TEST: un équipier a recopié un jour';
  exception when insufficient_privilege then null; end;
  begin insert into public.prod_needs (day, kind, name, qty) values (d, 'plat', 'Burger essai', 5); raise exception 'TEST: écriture directe';
  exception when insufficient_privilege then null; end;
  begin insert into public.prod_checks (day, item) values (d, 'x'); raise exception 'TEST: case cochée en direct';
  exception when insufficient_privilege then null; end;
end $$;

-- 2. Une responsable sans l'accès non plus ; avec l'accès « production », oui
set request.jwt.claims = :ines;
do $$ begin
  perform public.prod_save((select d from t_prod), 'plat', 'Burger essai', 10, 0, '');
  raise exception 'TEST: une responsable sans accès a écrit un besoin';
exception when insufficient_privilege then null;
end $$;
reset role;
insert into public.profile_rights (profile_id, area) select id, 'production' from public.profiles where email = 'ines@nuba.fr';
set role authenticated;
set request.jwt.claims = :ines;
do $$
declare d date := (select d from t_prod);
begin
  perform public.prod_save(d, 'plat', 'Burger essai', 20, 4, 'pour le soir');
  perform public.prod_save(d, 'preparation', 'Sauce essai (maison)', 0, 0.3, '');
  perform public.prod_save(d, 'boisson', 'Spritz essai', 12, 0, '');
  perform public.prod_save(d, 'plat', 'Burger essai', 24, 4, 'pour le soir');      -- mise à jour
  assert (select qty = 24 and ready = 4 and note = 'pour le soir' from public.prod_needs where day = d and name = 'Burger essai'), 'besoin mis à jour';
  assert (select array_agg(name order by position) from public.prod_needs where day = d) = array['Burger essai', 'Sauce essai (maison)', 'Spritz essai'], 'ordre d''ajout';
  begin perform public.prod_save(d, 'plat', 'Pas sur la carte', 3, 0, ''); raise exception 'TEST: fiche inconnue';
  exception when no_data_found then null; end;
  begin perform public.prod_save(d + 200, 'plat', 'Burger essai', 3, 0, ''); raise exception 'TEST: jour trop lointain';
  exception when raise_exception then null; end;
  perform public.prod_save(d, 'boisson', 'Spritz essai', 0, 0, '');                -- retirée
  assert not exists (select 1 from public.prod_needs where day = d and name = 'Spritz essai'), 'ligne retirée';
  perform public.prod_save(d, 'boisson', 'Spritz essai', 12, 0, '');

  -- Reprendre ce jour pour le lendemain : quantités et notes, sans « déjà prêt » ni les préparations seulement prêtes
  perform public.prod_save(d + 1, 'plat', 'Burger essai', 5, 0, 'déjà là');
  assert public.prod_copy(d, d + 1, false) = 1, 'le burger reste, le spritz arrive';
  assert (select qty = 5 from public.prod_needs where day = d + 1 and name = 'Burger essai'), 'gardé sans remplacer';
  assert public.prod_copy(d, d + 1, true) = 2, 'remplacé';
  assert (select qty = 24 and ready = 0 and note = 'pour le soir' from public.prod_needs where day = d + 1 and name = 'Burger essai'), 'recopié sans déjà prêt';
  assert not exists (select 1 from public.prod_needs where day = d + 1 and kind = 'preparation'), 'pas les préparations seulement prêtes';
  begin perform public.prod_copy(d, d, false); raise exception 'TEST: même jour';
  exception when raise_exception then null; end;
end $$;

-- 3. Cocher et décocher
set request.jwt.claims = :theo;
do $$
declare d date := (select d from t_prod);
begin
  assert (select count(*) from public.prod_needs where day = d) = 3, 'l''équipe lit les besoins';
  perform public.prod_check(d, 'preparation|sauce essai (maison)', true);
  perform public.prod_check(d, 'preparation|sauce essai (maison)', true);
  perform public.prod_check(d, 'plat|burger essai', true);
  assert (select count(*) from public.prod_checks where day = d) = 2, 'deux cases';
  perform public.prod_check(d, 'plat|burger essai', false);
  assert (select count(*) from public.prod_checks where day = d) = 1, 'décochée';
  perform public.prod_check(d, '', false);
  assert (select count(*) from public.prod_checks where day = d) = 0, 'tout décoché';
end $$;
reset role;

-- 4. Sur l'iPad, par code PIN : lire et cocher, pas écrire
set request.jwt.claims = :boss;
update t_prod set ticket = (public.add_kiosk((select id from public.sites limit 1), 'iPad cuisine')) ->> 'code';
set role anon;
set request.jwt.claims = '';
do $$
declare
  tok text := (public.claim_kiosk((select ticket from t_prod))) ->> 'token';
  hugo uuid := (select (e ->> 'id')::uuid from jsonb_array_elements(public.kiosk_team(tok)) e where e ->> 'first_name' = 'Hugo');
begin
  assert (select count(*) from public.prod_needs) = 0, 'un inconnu ne lit rien';
  begin perform public.prod_check((select d from t_prod), 'plat|burger essai', true); raise exception 'TEST: un inconnu a coché';
  exception when insufficient_privilege then null; end;
  update t_prod set ticket = (public.kiosk_login(tok, hugo, '8642')) ->> 'ticket';
end $$;
select set_config('request.headers', json_build_object('x-nuba-ticket', (select ticket from t_prod))::text, false) \gset ignore_
do $$
declare d date := (select d from t_prod);
begin
  assert (select count(*) from public.prod_needs where day = d) = 3, 'l''iPad lit les besoins';
  perform public.prod_check(d, 'ingredient|pain|piece', true);
  assert (select count(*) from public.prod_checks where day = d) = 1, 'l''iPad coche';
  begin perform public.prod_save(d, 'plat', 'Burger essai', 1, 0, ''); raise exception 'TEST: l''iPad a écrit un besoin';
  exception when insufficient_privilege then null; end;
end $$;
reset request.headers;
reset role;

-- 5. L'accès se confie comme les autres
do $$ begin
  assert exists (select 1 from public.profile_rights r join public.profiles p on p.id = r.profile_id where p.email = 'ines@nuba.fr' and r.area = 'production'), 'accès enregistré';
  begin insert into public.profile_rights (profile_id, area) select id, 'inconnu' from public.profiles where email = 'ines@nuba.fr'; raise exception 'TEST: accès inconnu';
  exception when check_violation then null; end;
end $$;

-- Remise en état
delete from public.prod_needs where true;
delete from public.prod_checks where true;
delete from public.profile_rights where area = 'production';
delete from public.menu_items where name in ('Burger essai', 'Spritz essai', 'Sauce essai (maison)');
update public.kiosks set revoked_at = now() where revoked_at is null;
drop table t_prod;
