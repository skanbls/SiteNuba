-- Nuba Gestion · 0050 : les accès du gérant sur son écran d'accueil, et l'état des mises à jour de la base.
-- À exécuter après la 0049. Se relance sans risque.
--
-- Demande du gérant : « toutes les fonctionnalités et informations dont j'ai besoin pour travailler, en centralisant au
-- maximum ».
--
-- - Mes accès : les liens dont le gérant se sert (fichiers, banque, site…), sur l'écran Aujourd'hui, visibles de lui seul.
-- - Mises à jour de la base : l'écran Administration demande à la base, pour chaque mise à jour livrée, si un de ses
--   éléments est bien là. install_check ne lit que des noms de fonctions, de tables et de tâches planifiées, jamais de données.

begin;

do $$
begin
  if to_regprocedure('public._hours_credit(public.profiles, int, numeric)') is null then
    raise exception 'Il manque la mise à jour 0049 (cumul au contrat). Exécute-la d''abord, puis relance celle-ci (0050).';
  end if;
end $$;

-- =================================================================================================
-- 1. Mes accès
-- =================================================================================================
create table if not exists public.quick_links (
  id         uuid primary key default gen_random_uuid(),
  position   int not null,
  label      text not null check (length(btrim(label)) between 1 and 40),
  url        text not null check (length(url) <= 600 and url ~ '^https://[^[:space:]]+$'),
  created_at timestamptz not null default now()
);
alter table public.quick_links enable row level security;
revoke all on public.quick_links from public, anon, authenticated;
grant select on public.quick_links to authenticated;
drop policy if exists "mes acces: le gerant" on public.quick_links;
create policy "mes acces: le gerant" on public.quick_links for select to authenticated using (public.is_gerant());

-- Remplace toute la liste, dans l'ordre reçu : [{"label": "Banque", "url": "https://…"}, …].
create or replace function public.quick_links_save(p_links jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare r record; n int := 0;
begin
  if not public.is_gerant() then
    raise exception 'Réservé au gérant.' using errcode = '42501';
  end if;
  if jsonb_typeof(coalesce(p_links, 'null'::jsonb)) <> 'array' then
    raise exception 'Liste illisible.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_links) > 40 then
    raise exception 'Quarante accès au plus.' using errcode = '22023';
  end if;
  delete from public.quick_links where true;
  for r in select btrim(coalesce(e.value ->> 'label', '')) as label, btrim(coalesce(e.value ->> 'url', '')) as url
           from jsonb_array_elements(p_links) with ordinality as e(value, ord) order by e.ord loop
    if length(r.label) not between 1 and 40 then
      raise exception 'Chaque accès a un nom de 40 caractères au plus.' using errcode = '22023';
    end if;
    if r.url !~ '^https://[^[:space:]]+$' or length(r.url) > 600 then
      raise exception 'Le lien de « % » doit commencer par https://', r.label using errcode = '22023';
    end if;
    n := n + 1;
    insert into public.quick_links (position, label, url) values (n, r.label, r.url);
  end loop;
  return n;
end $$;

-- =================================================================================================
-- 2. Mises à jour de la base : ce qui est installé
-- =================================================================================================
-- p_items : [{"id": "0041", "fn": "delivery_auto_run", "has": "texte présent dans la fonction (facultatif)"}, …].
-- Rend {"missing": ["0041", …], "crons": ["nuba-caisse", …] ou null si pg_cron n'est pas lisible}.
create or replace function public.install_check(p_items jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_missing jsonb; v_crons jsonb;
begin
  if not public.is_gerant() then
    raise exception 'Réservé au gérant.' using errcode = '42501';
  end if;
  if jsonb_typeof(coalesce(p_items, 'null'::jsonb)) <> 'array' or jsonb_array_length(p_items) > 500 then
    raise exception 'Liste illisible.' using errcode = '22023';
  end if;
  select coalesce(jsonb_agg(e.value ->> 'id' order by e.ord), '[]'::jsonb) into v_missing
  from jsonb_array_elements(p_items) with ordinality as e(value, ord)
  where not exists (
    select 1 from pg_catalog.pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname = e.value ->> 'fn'
      and (e.value ->> 'has' is null or strpos(p.prosrc, e.value ->> 'has') > 0));
  begin
    if to_regclass('cron.job') is not null then
      execute 'select coalesce(jsonb_agg(jobname order by jobname), ''[]''::jsonb) from cron.job where active and jobname like ''nuba-%''' into v_crons;
    end if;
  exception when others then v_crons := null;
  end;
  return jsonb_build_object('missing', v_missing, 'crons', v_crons);
end $$;

revoke all on function public.quick_links_save(jsonb), public.install_check(jsonb) from public, anon;
grant execute on function public.quick_links_save(jsonb), public.install_check(jsonb) to authenticated;

commit;
