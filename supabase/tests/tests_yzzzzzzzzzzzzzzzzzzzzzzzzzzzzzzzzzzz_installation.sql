-- Tests de la migration 0050 : les accès du gérant et l'état des mises à jour. Liens inventés.
\set ON_ERROR_STOP on
\set boss '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
reset role;
reset request.headers;
\ir ../migrations/0050_acces_et_installation.sql

update public.profiles set active = true, role = 'responsable' where email = 'theo@nuba.fr';

-- 1. Le gérant range ses accès : l'ordre est gardé, la liste est remplacée en entier
set role authenticated;
set request.jwt.claims = :boss;
do $$ begin
  assert public.quick_links_save('[{"label":" Banque ","url":"https://banque.example/a"},{"label":"Site","url":"https://site.example/"}]') = 2, 'deux accès';
  assert (select array_agg(label order by position) from public.quick_links) = array['Banque', 'Site'], 'ordre et espaces';
  assert public.quick_links_save('[{"label":"Site","url":"https://site.example/"}]') = 1, 'un accès';
  assert (select count(*) from public.quick_links) = 1, 'liste remplacée';
  -- Un lien refusé ne perd pas la liste en place.
  begin perform public.quick_links_save('[{"label":"A","url":"https://a.example/"},{"label":"Piège","url":"javascript:alert(1)"}]'); raise exception 'TEST: lien accepté';
  exception when invalid_parameter_value then null; end;
  begin perform public.quick_links_save('[{"label":"","url":"https://a.example/"}]'); raise exception 'TEST: nom vide accepté';
  exception when invalid_parameter_value then null; end;
  begin perform public.quick_links_save('{"label":"A"}'); raise exception 'TEST: objet accepté';
  exception when invalid_parameter_value then null; end;
  assert (select label from public.quick_links) = 'Site', 'la liste reste en cas de refus';
  begin insert into public.quick_links (position, label, url) values (9, 'Direct', 'https://a.example/'); raise exception 'TEST: écriture directe';
  exception when insufficient_privilege then null; end;
end $$;

-- 2. L'état des mises à jour : présent, absent, texte d'une fonction
do $$ declare r jsonb; begin
  r := public.install_check('[{"id":"a","fn":"install_check"},{"id":"b","fn":"nexiste_pas"},{"id":"c","fn":"quick_links_save","has":"Quarante accès au plus"},{"id":"d","fn":"quick_links_save","has":"texte absent"}]');
  assert r -> 'missing' = '["b","d"]'::jsonb, 'manquants : ' || r::text;
  assert r ? 'crons' and r ->> 'crons' is null, 'sans pg_cron : ' || r::text;
  assert public.install_check('[]') -> 'missing' = '[]'::jsonb, 'liste vide';
end $$;

-- 3. Ni un responsable, ni l'iPad (rôle anon)
set request.jwt.claims = :theo;
do $$ begin
  assert (select count(*) from public.quick_links) = 0, 'un responsable ne voit pas les accès du gérant';
  begin perform public.quick_links_save('[]'); raise exception 'TEST: Théo a changé les accès';
  exception when insufficient_privilege then null; end;
  begin perform public.install_check('[]'); raise exception 'TEST: Théo a lu l''état de la base';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set role anon;
do $$ begin
  begin perform 1 from public.quick_links; raise exception 'TEST: anon a lu les accès';
  exception when insufficient_privilege then null; end;
  begin perform public.install_check('[]'); raise exception 'TEST: anon a lu l''état de la base';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- Ménage
delete from public.quick_links where true;
