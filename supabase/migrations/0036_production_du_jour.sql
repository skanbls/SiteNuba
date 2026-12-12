-- =====================================================================
-- Nuba Gestion · migration 0036 · production du jour de la cuisine Nuba
--
-- À exécuter dans Supabase, après la 0035 :
--   SQL Editor > New query > coller tout ce fichier > Run.
-- Supabase doit répondre « Success. No rows returned ».
-- Tout passe ou rien ne passe : en cas d'erreur, la base reste comme avant.
-- La relancer ne casse rien : elle ne crée rien deux fois et n'efface aucune donnée.
--
-- Comme les commandes Mijote donnent ce qu'il faut produire, la cheffe écrit chaque jour les besoins de la
-- cuisine Nuba : les fiches de la mercuriale Nuba (plats, boissons, préparations maison) et leurs quantités,
-- avec ce qui est déjà prêt. L'appli en tire ce qu'il faut faire (préparations maison décomposées) et les
-- ingrédients à sortir, pertes comprises. L'équipe coche ce qui est fait, code PIN compris.
-- Écrire les besoins : le gérant, et les responsables à qui il confie l'accès « Production du jour ».
-- =====================================================================
begin;

do $$ begin
  if to_regclass('public.menu_items') is null then
    raise exception 'Il manque la mise à jour 0017 (carte Nuba). Exécute-la d''abord, puis relance celle-ci (0036).';
  end if;
  if to_regprocedure('public.can(text)') is null or to_regprocedure('public._member()') is null then
    raise exception 'Il manque une mise à jour plus ancienne (0010). Exécute-la d''abord, puis relance celle-ci (0036).';
  end if;
end $$;

-- ---------- Un nouvel accès à confier : la production du jour --------------------------------
alter table public.profile_rights drop constraint if exists profile_rights_area_check;
alter table public.profile_rights add constraint profile_rights_area_check check (area in (
  'planning', 'pointages', 'checklists', 'hygiene', 'stocks', 'reservations', 'evenements', 'fiches',
  'maintenance', 'procedures', 'caisse', 'production'));

-- ---------- Les besoins d'un jour ------------------------------------------------------------
-- Une ligne par fiche et par jour. qty : ce qu'il faut (portions, ou unité du rendement pour une préparation) ;
-- ready : ce qui est déjà prêt (reste de la veille…). Une préparation peut n'avoir que « déjà prêt » :
-- elle sert alors à réduire ce que demandent les plats.
create table if not exists public.prod_needs (
  day        date not null,
  kind       text not null check (kind in ('plat', 'boisson', 'preparation')),
  name       text not null check (length(btrim(name)) between 1 and 160),
  qty        numeric(10, 2) not null default 0 check (qty >= 0 and qty <= 100000),
  ready      numeric(10, 2) not null default 0 check (ready >= 0 and ready <= 100000),
  note       text not null default '' check (length(note) <= 200),
  position   int not null default 0,
  updated_by uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (day, kind, name),
  check (qty > 0 or ready > 0)
);

-- Ce qui est fait (préparation, plat, ingrédient sorti) : cases partagées entre l'iPad et les téléphones.
create table if not exists public.prod_checks (
  day        date not null,
  item       text not null check (length(item) between 1 and 200),
  checked_by uuid references public.profiles (id) on delete set null,
  checked_at timestamptz not null default now(),
  primary key (day, item)
);

alter table public.prod_needs enable row level security;
alter table public.prod_checks enable row level security;
revoke all on public.prod_needs, public.prod_checks from anon, authenticated;
grant select on public.prod_needs, public.prod_checks to anon, authenticated;
-- Toute l'équipe les lit, y compris sur l'iPad (code PIN). Écriture par les fonctions ci-dessous.
drop policy if exists "production du jour: lecture" on public.prod_needs;
create policy "production du jour: lecture" on public.prod_needs
  for select to anon, authenticated using ((select public.my_profile_id()) is not null);
drop policy if exists "production du jour faite: lecture" on public.prod_checks;
create policy "production du jour faite: lecture" on public.prod_checks
  for select to anon, authenticated using ((select public.my_profile_id()) is not null);

-- ---------- Écrire un besoin (la cheffe) -----------------------------------------------------
-- qty et ready à 0 : la ligne est retirée.
create or replace function public.prod_save(p_day date, p_kind text, p_name text, p_qty numeric, p_ready numeric, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := public._member();
  q   numeric := round(greatest(coalesce(p_qty, 0), 0), 2);
  r   numeric := round(greatest(coalesce(p_ready, 0), 0), 2);
  pos int;
begin
  if not public.can('production') then
    raise exception 'Seuls le gérant et les responsables de la production écrivent les besoins du jour.' using errcode = '42501';
  end if;
  if p_day is null or p_day < public.service_day() - 31 or p_day > public.service_day() + 92 then
    raise exception 'Choisis un jour entre le mois dernier et les trois mois à venir.' using errcode = 'P0001';
  end if;
  if q > 100000 or r > 100000 then
    raise exception 'Quantité trop grande.' using errcode = 'P0001';
  end if;
  if q = 0 and r = 0 then
    delete from public.prod_needs where day = p_day and kind = p_kind and name = p_name;
    return;
  end if;
  if not exists (select 1 from public.menu_items m where m.kind = p_kind and m.name = p_name) then
    raise exception 'Cette fiche n''est pas dans la carte Nuba : vérifie la mercuriale.' using errcode = 'P0002';
  end if;
  select coalesce(max(n.position), 0) + 1 into pos from public.prod_needs n where n.day = p_day;
  insert into public.prod_needs (day, kind, name, qty, ready, note, position, updated_by, updated_at)
    values (p_day, p_kind, p_name, q, r, left(btrim(coalesce(p_note, '')), 200), pos, me, now())
    on conflict (day, kind, name) do update
      set qty = excluded.qty, ready = excluded.ready, note = excluded.note, updated_by = excluded.updated_by, updated_at = now();
end $$;

-- ---------- Reprendre les besoins d'un autre jour --------------------------------------------
-- Les quantités et les notes sont recopiées, pas « déjà prêt » ni ce qui est coché.
-- p_replace : les besoins déjà écrits pour ce jour sont d'abord retirés ; sinon, ils sont gardés.
create or replace function public.prod_copy(p_from date, p_to date, p_replace boolean default false) returns int
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := public._member();
  n  int;
begin
  if not public.can('production') then
    raise exception 'Seuls le gérant et les responsables de la production écrivent les besoins du jour.' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_from = p_to then
    raise exception 'Choisis deux jours différents.' using errcode = 'P0001';
  end if;
  if p_to < public.service_day() - 31 or p_to > public.service_day() + 92 then
    raise exception 'Choisis un jour entre le mois dernier et les trois mois à venir.' using errcode = 'P0001';
  end if;
  if coalesce(p_replace, false) then
    delete from public.prod_needs where day = p_to;
  end if;
  insert into public.prod_needs (day, kind, name, qty, ready, note, position, updated_by, updated_at)
    select p_to, s.kind, s.name, s.qty, 0, s.note,
           coalesce((select max(t.position) from public.prod_needs t where t.day = p_to), 0) + row_number() over (order by s.position, s.name),
           me, now()
      from public.prod_needs s
     where s.day = p_from and s.qty > 0
       and exists (select 1 from public.menu_items m where m.kind = s.kind and m.name = s.name)
    on conflict (day, kind, name) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------- Cocher ce qui est fait (toute l'équipe, code PIN compris) -------------------------
-- p_item vide et p_on faux : tout décocher pour ce jour.
create or replace function public.prod_check(p_day date, p_item text, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_profile_id();
begin
  if me is null then
    raise exception 'Identifie-toi pour cocher.' using errcode = '42501';
  end if;
  if p_day is null or p_day < public.service_day() - 31 or p_day > public.service_day() + 92 then
    raise exception 'Jour hors de la liste.' using errcode = 'P0001';
  end if;
  delete from public.prod_checks where day < public.service_day() - 90;
  if coalesce(p_item, '') = '' then
    if not coalesce(p_on, false) then
      delete from public.prod_checks where day = p_day;
    end if;
  elsif p_on then
    insert into public.prod_checks (day, item, checked_by) values (p_day, left(p_item, 200), me)
      on conflict (day, item) do nothing;
  else
    delete from public.prod_checks where day = p_day and item = p_item;
  end if;
end $$;

revoke all on function public.prod_save(date, text, text, numeric, numeric, text), public.prod_copy(date, date, boolean),
  public.prod_check(date, text, boolean) from public, anon, authenticated;
-- prod_save et prod_copy demandent un compte avec l'accès (can() est toujours faux avec un code PIN).
grant execute on function public.prod_save(date, text, text, numeric, numeric, text), public.prod_copy(date, date, boolean) to authenticated;
grant execute on function public.prod_check(date, text, boolean) to anon, authenticated;

commit;
