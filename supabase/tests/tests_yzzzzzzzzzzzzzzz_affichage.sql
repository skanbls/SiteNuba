-- Tests de la migration 0032 : choisir qui apparaît sur le planning.
\set ON_ERROR_STOP on
\set boss  '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo  '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
\set ines  '''{"sub":"00000000-0000-0000-0000-000000000005"}'''
reset role;
reset request.headers;
update public.profiles set active = true, on_planning = true where email in ('theo@nuba.fr', 'ines@nuba.fr');
do $$ begin
  assert (select bool_and(on_planning) from public.profiles), 'tout le monde est sur le planning par défaut';
end $$;

-- 1. Un équipier ne choisit pas
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  begin perform public.set_on_planning((select id from public.profiles where email = 'theo@nuba.fr'), false);
    raise exception 'TEST: un équipier s''est masqué';
  exception when insufficient_privilege then null; end;
end $$;

-- 2. Le gérant donne la zone planning à Inès, puis lui retire
reset role;
set role authenticated;
set request.jwt.claims = :boss;
select public.set_rights((select id from public.profiles where email = 'ines@nuba.fr'), array['planning']);
set request.jwt.claims = :ines;
do $$
declare theo uuid := (select id from public.profiles where email = 'theo@nuba.fr');
begin
  perform public.set_on_planning(theo, false);
  assert not (select on_planning from public.profiles where id = theo), 'Théo est masqué';
  begin perform public.set_on_planning(gen_random_uuid(), false); raise exception 'TEST: personne inconnue acceptée';
  exception when no_data_found then null; end;
end $$;
set request.jwt.claims = :boss;
select public.set_rights((select id from public.profiles where email = 'ines@nuba.fr'), array[]::text[]);
set request.jwt.claims = :ines;
do $$ begin
  begin perform public.set_on_planning((select id from public.profiles where email = 'theo@nuba.fr'), true);
    raise exception 'TEST: une responsable sans la zone planning a choisi';
  exception when insufficient_privilege then null; end;
end $$;

-- 3. Le gérant le réaffiche ; null veut dire « affiché »
set request.jwt.claims = :boss;
do $$
declare theo uuid := (select id from public.profiles where email = 'theo@nuba.fr');
begin
  perform public.set_on_planning(theo, null);
  assert (select on_planning from public.profiles where id = theo), 'Théo est réaffiché';
  perform public.set_on_planning(theo, false);
end $$;

-- 4. Sans compte (rôle anon, code PIN compris), la fonction n'est pas permise
reset role;
set role anon;
do $$ begin
  begin perform public.set_on_planning((select id from public.profiles limit 1), true); raise exception 'TEST: anon a choisi';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
-- La personne masquée garde sa fiche et ses services.
do $$ begin
  assert (select active from public.profiles where email = 'theo@nuba.fr'), 'Théo reste actif';
end $$;
update public.profiles set on_planning = true where true;
