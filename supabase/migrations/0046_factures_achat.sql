-- Nuba Gestion · 0046 : les factures d'achat mettent le stock à jour, sans compter deux fois ce qu'un bon de livraison
-- a déjà fait entrer. À exécuter après la 0045. Se relance sans risque.
--
-- Demande du gérant : « il faudrait que les stocks se mettent à jour automatiquement avec les factures aussi. Ne pas
-- faire de doublons avec les bons de livraison ».
--
-- D'où viennent les factures :
-- - Le dossier Google Drive des factures d'achat (celui où arrivent les factures reçues par e-mail) : le script Google
--   (Administration, Mercuriales) envoie chaque nouveau fichier PDF ou photo (invoice_plan, invoice_add), seulement ceux
--   arrivés depuis cette mise à jour (invoice_settings.start_on) ; ou « Ajouter une facture » dans Livraisons
--   (accès Stocks, avec un compte).
-- - Chaque fichier attend dans invoice_files, que seul le gérant voit (une facture d'avocat ou de comptable n'a rien à
--   faire sous les yeux de l'équipe). Le même fichier deux fois (même contenu) : « doublon ».
-- Lecture par Claude Haiku, comme les bons (40 factures par jour au plus, en plus des bons) : sorte de document,
-- marchandises ou non, fournisseur, numéro, date, total, lignes, et les bons de livraison cités.
-- - Pas des marchandises (travaux, matériel, services, énergie…), avoir, ou aucun produit suivi en stock : laissée de
--   côté, le fichier est effacé.
-- - Datée d'avant start_on : laissée de côté (ce stock-là a déjà été compté autrement).
-- - Même fournisseur et même numéro qu'une facture déjà lue : doublon.
-- - Sinon : une réception « facture » (deliveries.doc_kind), avec ses lignes comme un bon et le PDF en page 1, validée
--   toute seule deux minutes plus tard (comme en 0041). Elle ne crée pas de produit dans la mercuriale et ne clôt pas
--   de commande.
-- Pas de doublon avec les bons : à la validation (de la facture, ou d'un bon arrivé après elle), la facture et les bons
-- du même fournisseur sont reliés (deliveries.invoice_id, link_how) : même numéro, numéro du bon cité sur la facture,
-- date d'un bon cité, même total, ou à un jour près avec les mêmes produits. Pour chaque produit, le stock compte le plus
-- grand des deux : ce que dit la facture, ou ce que disent ses bons. La facture n'ajoute que ce qui manque
-- (delivery_lines.stocked) ; un bon validé après sa facture lui retire ce qu'il apporte (_invoice_restate). Un produit
-- compté à l'inventaire entre la livraison et la facture n'entre pas. Un lien se corrige à la main (delivery_link,
-- accès Stocks).

begin;

do $$
begin
  if to_regprocedure('public.hours_bank(uuid)') is null or to_regprocedure('public._stock_repair(uuid)') is null then
    raise exception 'Il manque la mise à jour 0045 (compteur d''heures) ou la 0044 (stock juste). Exécute-la d''abord, puis relance celle-ci (0046).';
  end if;
end $$;

-- =================================================================================================
-- 1. Colonnes et tables
-- =================================================================================================
alter table public.deliveries add column if not exists doc_kind text not null default 'bon';
alter table public.deliveries add column if not exists refs jsonb not null default '[]'::jsonb;   -- bons cités par la facture
alter table public.deliveries add column if not exists invoice_id uuid references public.deliveries (id) on delete set null;
alter table public.deliveries add column if not exists link_how text not null default '';         -- numero, reference, montant, date, main, aucune
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'deliveries_doc_kind_check') then
    alter table public.deliveries add constraint deliveries_doc_kind_check check (doc_kind in ('bon', 'facture'));
  end if;
end $$;
create index if not exists deliveries_by_invoice on public.deliveries (invoice_id) where invoice_id is not null;
-- Ce qu'une ligne de facture a fait entrer en stock (le reste était déjà arrivé avec un bon).
alter table public.delivery_lines add column if not exists stocked numeric(12, 3);

-- Le PDF d'une facture se range comme la photo d'un bon, en page 1.
alter table public.delivery_photos drop constraint if exists delivery_photos_mime_check;
alter table public.delivery_photos drop constraint if exists delivery_photos_data_check;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'delivery_photos_file_check') then
    alter table public.delivery_photos add constraint delivery_photos_file_check check (
      (mime in ('image/jpeg', 'image/png', 'image/webp') and length(data) <= 1400000)
      or (mime = 'application/pdf' and length(data) <= 5600000));
  end if;
end $$;

-- Le dossier des factures et le jour à partir duquel elles comptent.
create table if not exists public.invoice_settings (
  id         boolean primary key default true check (id),
  folder_url text not null default '',
  start_on   date not null default ((now() at time zone 'Europe/Paris')::date),
  synced_at  timestamptz,                    -- dernier passage du script Google
  updated_at timestamptz
);
insert into public.invoice_settings default values on conflict do nothing;
alter table public.invoice_settings enable row level security;
revoke all on public.invoice_settings from anon, authenticated;

-- Les fichiers reçus, en attente de lecture puis triés. Le gérant seulement (par invoice_files_list).
create table if not exists public.invoice_files (
  id           uuid primary key default gen_random_uuid(),
  drive_id     text unique,                  -- le fichier du Drive (vide pour un envoi depuis l'appli)
  name         text not null default '',
  mime         text not null default '',
  size         bigint,
  data         text,                         -- le fichier en base64, effacé une fois lu
  hash         text,
  source       text not null default 'drive' check (source in ('drive', 'app')),
  uploaded_by  uuid references public.profiles (id) on delete set null,
  file_created timestamptz,
  status       text not null default 'new' check (status in ('new', 'reading', 'goods', 'other', 'old', 'duplicate', 'error')),
  scan_request bigint,
  scan_at      timestamptz,
  tries        int not null default 0,
  error        text not null default '',
  note         text not null default '',
  doc_type     text not null default '',
  supplier     text not null default '',
  number       text not null default '',
  doc_date     date,
  total_ht     numeric(12, 2),
  delivery_id  uuid references public.deliveries (id) on delete set null,
  created_at   timestamptz not null default now(),
  done_at      timestamptz
);
create index if not exists invoice_files_todo on public.invoice_files (status, created_at) where status in ('new', 'reading');
create index if not exists invoice_files_hash on public.invoice_files (hash);
alter table public.invoice_files enable row level security;
revoke all on public.invoice_files from anon, authenticated;

-- =================================================================================================
-- 2. Relier une facture et ses bons
-- =================================================================================================
-- Le numéro d'un document, comparable : ses chiffres sans les zéros de tête (trois chiffres au moins : « BL 0555 »
-- et « 555 » sont le même), sinon ses lettres et chiffres ; vide s'il est trop court pour dire quelque chose.
create or replace function public._doc_no(t text) returns text
language sql immutable set search_path = '' as $$
  select case
    when length(regexp_replace(coalesce(t, ''), '\D', '', 'g')) >= 3
      then coalesce(nullif(ltrim(regexp_replace(t, '\D', '', 'g'), '0'), ''), '0')
    when length(regexp_replace(lower(coalesce(t, '')), '[^a-z0-9]', '', 'g')) >= 3
      then regexp_replace(lower(t), '[^a-z0-9]', '', 'g')
    else '' end
$$;

-- Deux noms du même fournisseur : le même, ou l'un dans l'autre (« Sysco » et « Sysco France SAS »).
create or replace function public._supplier_same_name(a text, b text) returns boolean
language sql immutable set search_path = '' as $$
  select x <> '' and y <> '' and (x = y or (length(x) >= 4 and length(y) >= 4 and (strpos(x, y) > 0 or strpos(y, x) > 0)))
  from (select public._prod_key(a) as x, public._prod_key(b) as y) k
$$;

create or replace function public._doc_same_supplier(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select (x.supplier_id is not null and x.supplier_id = y.supplier_id) or public._supplier_same_name(x.supplier_name, y.supplier_name)
                   from public.deliveries x, public.deliveries y where x.id = a and y.id = b), false)
$$;

-- Le jour d'un document : sa date écrite, sinon le jour de service de sa réception.
create or replace function public._doc_day(d public.deliveries) returns date
language sql stable set search_path = '' as $$
  select coalesce(d.bl_date, ((coalesce(d.received_at, d.created_at) at time zone 'Europe/Paris') - interval '5 hours')::date)
$$;

-- Les bons cités par une facture, nettoyés : [{number, date}], soixante au plus.
create or replace function public._doc_refs(v jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('number', n, 'date', dt) order by o), '[]'::jsonb)
  from (select public._mtext(e.r -> 'number', 60) as n, public._mdate(e.r -> 'date') as dt, e.o
        from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) with ordinality as e(r, o)
        where e.o <= 60) x
  where n <> '' or dt is not null
$$;

-- Ce bon et cette facture sont-ils la même livraison ? La raison (numero, reference, montant, date), sinon null.
create or replace function public._doc_match(p_bon uuid, p_invoice uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  b     public.deliveries;
  i     public.deliveries;
  v_bd  date;
  v_id  date;
  v_no  text;
  n_all int;
  n_in  int;
begin
  select * into b from public.deliveries where id = p_bon and doc_kind = 'bon';
  select * into i from public.deliveries where id = p_invoice and doc_kind = 'facture';
  if b.id is null or i.id is null or not public._doc_same_supplier(b.id, i.id) then return null; end if;
  v_bd := public._doc_day(b);
  v_id := public._doc_day(i);
  if v_bd < v_id - 62 or v_bd > v_id + 7 then return null; end if;
  v_no := public._doc_no(b.bl_number);
  -- Le même document (la facture remise à la livraison, ou un bon envoyé par e-mail).
  if v_no <> '' and v_no = public._doc_no(i.bl_number) then return 'numero'; end if;
  if v_no <> '' and exists (select 1 from jsonb_array_elements(i.refs) r where public._doc_no(r ->> 'number') = v_no) then
    return 'reference';
  end if;
  -- La facture nomme ses bons : un bon au numéro lisible qui n'en fait pas partie va avec une autre facture.
  if v_no <> '' and exists (select 1 from jsonb_array_elements(i.refs) r where public._doc_no(r ->> 'number') <> '') then
    return null;
  end if;
  -- Le même total (à 1 % près), à dix jours près.
  if b.bl_total_ht > 0 and i.bl_total_ht > 0 and abs(b.bl_total_ht - i.bl_total_ht) <= greatest(1, i.bl_total_ht * 0.01)
     and abs(v_bd - v_id) <= 10 then
    return 'montant';
  end if;
  -- Les mêmes produits (la moitié au moins de ceux du bon), le jour d'un bon cité ou à un jour près.
  select count(*), count(*) filter (where exists (select 1 from public.delivery_lines x
           where x.delivery_id = i.id and x.product_id = y.product_id and not x.skip))
    into n_all, n_in
    from (select distinct product_id from public.delivery_lines where delivery_id = b.id and product_id is not null and not skip) y;
  if n_all = 0 or n_in * 2 < n_all then return null; end if;
  if exists (select 1 from jsonb_array_elements(i.refs) r where public._mdate(r -> 'date') = v_bd) then return 'reference'; end if;
  if abs(v_bd - v_id) <= 1 then return 'date'; end if;
  return null;
end $$;

-- À la validation : une facture prend ses bons déjà réceptionnés ; un bon, sa facture déjà entrée en stock.
-- Un bon retiré à la main d'une facture (link_how « aucune ») n'est plus relié tout seul.
create or replace function public._doc_link(p_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  r record;
  n int := 0;
begin
  select * into d from public.deliveries where id = p_id;
  if d.doc_kind = 'facture' then
    for r in
      select b.id, public._doc_match(b.id, d.id) as how from public.deliveries b
      where b.doc_kind = 'bon' and b.status = 'done' and b.invoice_id is null and b.link_how <> 'aucune'
        and public._doc_day(b) between public._doc_day(d) - 62 and public._doc_day(d) + 7
    loop
      continue when r.how is null;
      update public.deliveries set invoice_id = d.id, link_how = r.how where id = r.id;
      n := n + 1;
    end loop;
  elsif d.invoice_id is null and d.link_how <> 'aucune' then
    select i.id, x.how into r
      from public.deliveries i
      cross join lateral (select public._doc_match(d.id, i.id) as how) x
      where i.doc_kind = 'facture' and i.status = 'done' and x.how is not null
        and public._doc_day(i) between public._doc_day(d) - 7 and public._doc_day(d) + 62
      order by array_position(array['numero', 'reference', 'montant', 'date'], x.how), abs(public._doc_day(i) - public._doc_day(d)), i.received_at desc
      limit 1;
    if found then
      update public.deliveries set invoice_id = r.id, link_how = r.how where id = d.id;
      n := 1;
    end if;
  end if;
  return n;
end $$;

-- Compté à l'inventaire entre l'arrivée des marchandises (jour de la facture, ou du premier bon cité) et la validation
-- de la facture : ce qui est arrivé est déjà dans le compte, la facture ne l'ajoute pas.
create or replace function public._invoice_counted(p_invoice uuid, p_product uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.deliveries d, public.stock_moves m
    where d.id = p_invoice and m.product_id = p_product and m.reason = 'inventaire'
      and m.done_at <= coalesce(d.received_at, now())
      and ((m.done_at at time zone 'Europe/Paris') - interval '5 hours')::date >
          least(public._doc_day(d), coalesce((select min(public._mdate(r -> 'date')) from jsonb_array_elements(d.refs) r), public._doc_day(d))))
$$;

-- Ce que la facture fait entrer, produit par produit : ce qui dépasse ce que ses bons ont apporté, réparti sur ses
-- lignes dans l'ordre (rien pour un produit compté à l'inventaire entre-temps). Le stock bouge de la différence avec ce
-- qu'elle avait fait entrer jusque-là. p_why : précision ajoutée au mouvement de stock.
create or replace function public._invoice_restate(p_invoice uuid, p_by uuid, p_why text) returns int
language plpgsql security definer set search_path = '' as $$
declare
  d       public.deliveries;
  r       record;
  q       numeric;
  v_moves jsonb;
  n       int := 0;
begin
  select * into d from public.deliveries where id = p_invoice and doc_kind = 'facture';
  if not found or d.status <> 'done' then return 0; end if;
  with l as (
    select x.id, x.product_id, x.position, coalesce(x.stocked, 0) as old_s,
           case when not x.skip and coalesce(x.quantity, 0) > 0 then x.quantity else 0 end as qty
    from public.delivery_lines x where x.delivery_id = d.id and x.product_id is not null
  ), t as (
    select product_id, sum(qty) as total from l group by product_id
  ), e as (
    select t.product_id,
           case when t.total <= 0 or public._invoice_counted(d.id, t.product_id) then 0
                else greatest(0, t.total - coalesce((
                  select sum(b.quantity) from public.delivery_lines b join public.deliveries bd on bd.id = b.delivery_id
                  where bd.invoice_id = d.id and bd.doc_kind = 'bon' and bd.status = 'done'
                    and b.product_id = t.product_id and not b.skip and coalesce(b.quantity, 0) > 0), 0)) end as extra
    from t
  ), s as (
    select l.id, l.product_id, l.old_s,
           greatest(0, least(l.qty, e.extra - (sum(l.qty) over (partition by l.product_id order by l.position, l.id) - l.qty))) as new_s
    from l join e on e.product_id = l.product_id
  ), u as (
    update public.delivery_lines x set stocked = s.new_s from s
    where x.id = s.id and x.stocked is distinct from s.new_s
    returning s.product_id, s.new_s - s.old_s as delta
  )
  select coalesce(jsonb_object_agg(z.product_id, z.delta), '{}'::jsonb) into v_moves
    from (select product_id, sum(delta) as delta from u group by product_id having sum(delta) <> 0) z;
  for r in select key::uuid as pid, value::numeric as delta from jsonb_each_text(v_moves) loop
    select quantity into q from public.products where id = r.pid for update;
    continue when not found;
    perform public._move_stock(r.pid, q + r.delta, 'reception',
      left('Facture ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · n° ' || d.bl_number else '' end
           || coalesce(p_why, ''), 200), p_by);
    n := n + 1;
  end loop;
  return n;
end $$;

-- =================================================================================================
-- 3. La lecture : PDF ou photos, et ce qu'on demande pour une facture
-- =================================================================================================
-- Les pages d'une réception, pour Claude : une photo est une image, un PDF un document.
create or replace function public._doc_content(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'type', case when mime = 'application/pdf' then 'document' else 'image' end,
      'source', jsonb_build_object('type', 'base64', 'media_type', mime, 'data', data)) order by page), '[]'::jsonb)
  from public.delivery_photos where delivery_id = p_id
$$;

create or replace function public._invoice_schema() returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_set(jsonb_set(jsonb_set(s, '{properties}', (s -> 'properties') || '{
      "doc_type": {"type": "string", "enum": ["facture", "avoir", "bon", "ticket", "autre"],
        "description": "facture ; avoir ; bon (bon de livraison) ; ticket (ticket de caisse) ; autre (lettre, devis, relance, relevé, contrat…)"},
      "goods": {"type": "boolean", "description": "true seulement si le document achète des marchandises rangées en stock : aliments, boissons, produits d''entretien, consommables de cuisine et de bar"},
      "refs": {"type": "array", "description": "Bons de livraison cités sur la facture ; vide s''il n''y en a pas",
        "items": {"type": "object", "additionalProperties": false, "required": ["number", "date"],
          "properties": {
            "number": {"type": "string", "description": "Numéro du bon de livraison, vide s''il n''est pas écrit"},
            "date": {"type": "string", "description": "Date de livraison au format AAAA-MM-JJ, vide si absente"}}}}}'::jsonb),
    '{required}', (s -> 'required') || '["doc_type", "goods", "refs"]'::jsonb),
    '{properties,readable,description}', '"false seulement si le document est illisible (flou, vide, coupé)"'::jsonb)
  from (select public._delivery_schema() as s) x
$$;

create or replace function public._invoice_prompt() returns text
language sql stable security definer set search_path = '' as $$
  select 'Tu lis un document arrivé dans le dossier des factures d''achat de la Nuba, un restaurant-bar de Toulouse '
    || '(le plus souvent un PDF reçu par e-mail). Dis d''abord ce que c''est dans « doc_type » : facture, avoir, bon (bon de '
    || 'livraison), ticket (ticket de caisse) ou autre (lettre, devis, relance, relevé de compte, contrat…). « goods » est vrai '
    || 'seulement si le document achète des marchandises que la Nuba range en stock : aliments, boissons, produits d''entretien, '
    || 'consommables de cuisine et de bar (emballages, serviettes…). Il est faux pour du matériel, des travaux, des services, '
    || 'des honoraires, de l''énergie, un loyer, un abonnement, une location ou une assurance. Si « goods » est faux, laisse '
    || '« lines » vide. « bl_number » est le numéro de la facture, « bl_date » sa date et « total_ht » son total hors taxes. '
    || 'Dans « refs », relève chaque bon de livraison cité sur la facture (son numéro et sa date de livraison), ou laisse la '
    || 'liste vide s''il n''y en a pas. Une facture qui reprend plusieurs livraisons garde ses lignes telles qu''écrites.'
    || E'\n\nPour les lignes, suis la même consigne que pour un bon de livraison :\n\n' || public._delivery_prompt('')
$$;

-- Lancer la lecture d'une réception (comme en 0030) : les pages PDF partent comme documents ; une facture est relue
-- avec sa consigne et son format (bons cités).
create or replace function public.delivery_scan(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries := public._delivery_draft(p_id);
  v_key  text;
  v_req  bigint;
  v_cont jsonb;
begin
  if not exists (select 1 from public.delivery_photos where delivery_id = p_id) then
    raise exception 'Prends d''abord le bon en photo.' using errcode = 'P0001';
  end if;
  if to_regprocedure('net.http_post(text, jsonb, jsonb, jsonb, integer)') is null or to_regclass('vault.decrypted_secrets') is null then
    return jsonb_build_object('status', 'unavailable', 'message', 'La lecture automatique n''est pas disponible (pg_net ou Vault manquant).');
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v_key using 'anthropic_api_key';
  if coalesce(btrim(v_key), '') = '' then
    return jsonb_build_object('status', 'unavailable', 'message', 'La lecture automatique n''est pas activée : le gérant doit ranger la clé d''Anthropic dans le coffre de Supabase (anthropic_api_key).');
  end if;
  -- Garde-fou sur la dépense : 40 lectures par jour au plus.
  if (select count(*) from public.deliveries where scan_at > now() - interval '24 hours') >= 40 then
    return jsonb_build_object('status', 'unavailable', 'message', 'Plafond de 40 lectures par jour atteint : saisis les lignes à la main.');
  end if;
  v_cont := public._doc_content(p_id) || jsonb_build_array(jsonb_build_object('type', 'text', 'text',
    case when d.doc_kind = 'facture' then public._invoice_prompt() else public._delivery_prompt(d.supplier_name) end));
  -- Claude Haiku 5.5 : pas de paramètre de relais (« fallbacks ») pour ce modèle, il serait refusé.
  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 180000)' into v_req
    using 'https://api.anthropic.com/v1/messages',
          jsonb_build_object(
            'model', 'claude-haiku-5-5',
            'max_tokens', 16000,
            'output_config', jsonb_build_object('effort', 'high', 'format', jsonb_build_object('type', 'json_schema',
              'schema', case when d.doc_kind = 'facture' then public._invoice_schema() else public._delivery_schema() end)),
            'messages', jsonb_build_array(jsonb_build_object('role', 'user', 'content', v_cont))),
          jsonb_build_object('x-api-key', btrim(v_key), 'anthropic-version', '2026-10-21', 'content-type', 'application/json');
  update public.deliveries set scan_status = 'pending', scan_request = v_req, scan_at = now(), scan_error = '' where id = p_id;
  return jsonb_build_object('status', 'pending');
exception when others then
  if sqlstate in ('P0001', '42501') then raise; end if;
  update public.deliveries set scan_status = 'error', scan_error = left('Lecture impossible : ' || sqlerrm, 300) where id = p_id;
  return jsonb_build_object('status', 'error', 'message', left(sqlerrm, 300));
end $$;

-- Ce que Claude a lu, appliqué à la réception (comme en 0044). En plus, pour une facture : les bons cités sont gardés,
-- aucune commande n'est reprise et aucune ligne ne devient un nouveau produit de la mercuriale.
create or replace function public._delivery_apply_scan(p_id uuid, p_result jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  l      jsonb;
  v_key  text;
  v_mk   text;
  v_prod uuid;
  v_line uuid;
  v_lab  text;
  v_new  text;
  v_cat  text;
  v_packs numeric;
  v_psize numeric;
  v_pname text;
  v_qty  numeric;
  v_price numeric;
  v_total numeric;
  v_alias uuid;
  v_skey text;
  v_check text;
  v_bon  boolean;
  n      int;
  v_sup  uuid;
begin
  select * into d from public.deliveries where id = p_id;
  v_bon := d.doc_kind = 'bon';
  if not (coalesce(p_result ->> 'readable', 'true'))::boolean then
    update public.deliveries set scan_status = 'error',
        scan_error = case when v_bon then 'Le bon n''est pas lisible sur la photo : reprends-le en photo, bien à plat et éclairé.'
                          else 'La facture n''est pas lisible : saisis les lignes à la main.' end
      where id = p_id;
    return;
  end if;
  if d.supplier_id is null then
    v_sup := public._supplier_by_name(public._mtext(p_result -> 'supplier', 80));
    if v_sup is not null then
      update public.deliveries set supplier_id = v_sup, supplier_name = (select name from public.suppliers where id = v_sup) where id = p_id;
      if d.order_id is null and v_bon then
        perform public._delivery_attach_order(p_id, o.id) from public.orders o
          where o.supplier_id = v_sup and o.status = 'sent'
            and not exists (select 1 from public.deliveries x where x.order_id = o.id and x.status = 'draft' and x.id <> p_id)
          order by o.sent_at desc nulls last limit 1;
      end if;
    elsif d.supplier_name = '' then
      update public.deliveries set supplier_name = public._mtext(p_result -> 'supplier', 80) where id = p_id;
    end if;
  end if;
  update public.deliveries set
      bl_number = public._mtext(p_result -> 'bl_number', 60),
      bl_date = public._mdate(p_result -> 'bl_date'),
      bl_total_ht = round(public._mnum(p_result -> 'total_ht'), 2),
      scan_note = public._mtext(p_result -> 'remarks', 400),
      refs = case when v_bon then refs else public._doc_refs(p_result -> 'refs') end,
      scan_status = 'done', scan_error = ''
    where id = p_id;
  v_skey := public._delivery_supplier_key(p_id);

  -- Une nouvelle lecture remplace la précédente ; les lignes attendues gardent leur place.
  delete from public.delivery_lines where delivery_id = p_id and source = 'scan';
  update public.delivery_lines set quantity = null, lot = '', use_by = null, line_total = null,
      unit = coalesce((select nullif(p.unit, '') from public.products p where p.id = product_id), unit),
      packs = null, pack_name = '', pack_size = null, unit_ok = false
    where delivery_id = p_id and source = 'order';
  select coalesce(max(position), 0) into n from public.delivery_lines where delivery_id = p_id;
  for l in select value from jsonb_array_elements(coalesce(p_result -> 'lines', '[]')) loop
    v_key := public._prod_key(public._mtext(l -> 'product', 120));
    v_lab := public._prod_key(public._mtext(l -> 'label', 120));
    v_new := btrim(regexp_replace(public._mtext(l -> 'new_name', 120), '\s+', ' ', 'g'));
    v_cat := public._mtext(l -> 'category', 60);
    v_packs := round(public._mnum(l -> 'packs'), 3);
    v_psize := round(public._mnum(l -> 'pack_size'), 3);
    if v_packs is not null and (v_packs <= 0 or v_packs > 100000) then v_packs := null; end if;
    if v_psize is not null and (v_psize <= 0 or v_psize > 100000) then v_psize := null; end if;
    v_pname := case when v_packs is not null then lower(public._mtext(l -> 'pack_name', 30)) else '' end;
    v_qty := round(public._mnum(l -> 'quantity'), 3);
    v_total := round(public._mnum(l -> 'line_total'), 2);
    if v_total is not null and (v_total <= 0 or v_total > 1000000) then v_total := null; end if;
    v_price := round(public._mnum(l -> 'unit_price'), 4);
    if v_price is null and v_total is not null and v_qty > 0 then v_price := round(v_total / v_qty, 4); end if;
    v_mk := null;
    v_prod := null;
    if v_key <> '' then
      select key into v_mk from public.merc_products where key = v_key;
    end if;
    if v_mk is null and v_lab <> '' then
      select key into v_mk from public.merc_products where key = v_lab or (label <> '' and public._prod_key(label) = v_lab)
        order by key = v_lab desc limit 1;
    end if;
    if v_mk is null and public._prod_key(v_new) <> '' then
      select key into v_mk from public.merc_products where key = public._prod_key(v_new);
    end if;
    if v_mk is not null then select id into v_prod from public.products where merc_key = v_mk; end if;
    if v_prod is null and v_mk is null then
      select id into v_prod from public.products
        where active and public._prod_key(name) <> '' and public._prod_key(name) in (v_key, v_lab, public._prod_key(v_new)) limit 1;
    end if;
    v_alias := null;
    if v_skey <> '' and v_lab <> '' then
      select a.product_id into v_alias from public.delivery_aliases a join public.products p on p.id = a.product_id and p.active
        where a.supplier_key = v_skey and a.label_key = v_lab;
      if v_alias is not null then v_prod := v_alias; v_mk := null; end if;
    end if;
    v_line := null;
    if v_prod is not null then
      select id into v_line from public.delivery_lines where delivery_id = p_id and product_id = v_prod and source = 'order' and quantity is null limit 1;
    end if;
    if v_line is not null then
      update public.delivery_lines set quantity = v_qty,
          unit = coalesce(nullif(public._mtext(l -> 'unit', 20), ''), unit),
          unit_price = coalesce(v_price, unit_price), line_total = v_total,
          lot = public._mtext(l -> 'lot', 60), use_by = public._mdate(l -> 'use_by'),
          label = coalesce(nullif(public._mtext(l -> 'label', 160), ''), label),
          packs = v_packs, pack_name = v_pname, pack_size = v_psize
        where id = v_line;
    else
      n := n + 1;
      insert into public.delivery_lines (delivery_id, position, label, product_id, merc_key, quantity, unit, unit_price, line_total, lot, use_by, source,
                                         new_name, new_category, new_piece_g, new_product, packs, pack_name, pack_size)
        values (p_id, n, public._mtext(l -> 'label', 160), v_prod, case when v_prod is null then v_mk end,
                v_qty, public._mtext(l -> 'unit', 20), v_price, v_total,
                public._mtext(l -> 'lot', 60), public._mdate(l -> 'use_by'), 'scan',
                case when v_prod is null and v_mk is null then v_new else '' end,
                case when v_prod is null and v_mk is null then v_cat else '' end,
                case when v_prod is null and v_mk is null then round(public._mnum(l -> 'piece_g'), 1) end,
                -- Un nouveau produit vient d'un bon (pas d'une facture), et c'est une marchandise.
                v_bon and v_prod is null and v_mk is null and public._prod_key(v_new) <> ''
                  and not (public._delivery_fee(v_new) and public._prod_key(v_cat) !~ 'emballage'),
                v_packs, v_pname, v_psize)
        returning id into v_line;
    end if;
    perform public._delivery_line_units(v_line);
  end loop;

  v_check := public._delivery_units_check(p_id);
  if v_check <> '' then
    update public.deliveries set auto_after = null, auto_error = left(v_check, 300) where id = p_id and status = 'draft' and not auto_off;
  end if;
end $$;

-- =================================================================================================
-- 4. Les fichiers de factures : reçus, lus, triés
-- =================================================================================================
create or replace function public._invoice_key_ok(p_key text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select s.key_hash is not null and coalesce(p_key, '') <> '' and sha256(convert_to(p_key, 'UTF8')) = s.key_hash
                   from public.merc_sync s), false)
$$;

-- Ranger un fichier reçu. Le même contenu qu'un fichier encore à lire ou déjà entré en stock : doublon.
create or replace function public._invoice_store(p_drive text, p_name text, p_mime text, p_data text, p_created timestamptz,
                                                 p_source text, p_by uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_mime text := lower(coalesce(p_mime, ''));
  v_hash text;
  v_dup  boolean;
  v_id   uuid;
begin
  if v_mime not in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp') then
    raise exception 'Facture refusée : PDF, JPEG, PNG ou WebP seulement.' using errcode = 'P0001';
  end if;
  if coalesce(p_data, '') = '' or length(p_data) > 5600000 or p_data !~ '^[A-Za-z0-9+/=]+$' then
    raise exception 'Facture refusée : fichier vide, illisible ou trop lourd (4 Mo au plus).' using errcode = 'P0001';
  end if;
  v_hash := md5(p_data);
  v_dup := exists (select 1 from public.invoice_files where hash = v_hash and status in ('new', 'reading', 'goods'));
  insert into public.invoice_files (drive_id, name, mime, size, data, hash, source, uploaded_by, file_created, status, note, done_at)
    values (p_drive, left(coalesce(btrim(p_name), ''), 200), v_mime, length(p_data) * 3 / 4, case when not v_dup then p_data end, v_hash,
            p_source, p_by, p_created, case when v_dup then 'duplicate' else 'new' end,
            case when v_dup then 'Même fichier déjà reçu.' else '' end, case when v_dup then now() end)
    on conflict (drive_id) do nothing
    returning id into v_id;
  return v_id;
end $$;

create or replace function public._invoice_file_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select to_jsonb(f) - 'data' - 'hash' - 'scan_request'
    || jsonb_build_object('by', (select first_name from public.profiles where id = f.uploaded_by),
                          'kept', f.data is not null)
  from public.invoice_files f where f.id = p_id
$$;

-- Lancer la lecture d'un fichier : 'reading', ou pourquoi elle attend ('unavailable', 'cap'), ou 'error'.
create or replace function public._invoice_scan(p_file uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  f      public.invoice_files;
  v_key  text;
  v_req  bigint;
begin
  select * into f from public.invoice_files where id = p_file for update;
  if not found or f.status <> 'new' or f.data is null then return 'skip'; end if;
  if to_regprocedure('net.http_post(text, jsonb, jsonb, jsonb, integer)') is null or to_regclass('vault.decrypted_secrets') is null then
    update public.invoice_files set error = 'La lecture automatique n''est pas disponible (pg_net ou Vault manquant).' where id = p_file;
    return 'unavailable';
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v_key using 'anthropic_api_key';
  if coalesce(btrim(v_key), '') = '' then
    update public.invoice_files set error = 'La lecture n''est pas activée : la clé anthropic_api_key manque dans le coffre de Supabase.' where id = p_file;
    return 'unavailable';
  end if;
  -- Garde-fou sur la dépense : 40 factures par jour au plus (en plus des bons).
  if (select count(*) from public.invoice_files where scan_at > now() - interval '24 hours') >= 40 then
    update public.invoice_files set error = 'Plafond de 40 factures lues par jour atteint : la lecture reprend plus tard.' where id = p_file;
    return 'cap';
  end if;
  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 180000)' into v_req
    using 'https://api.anthropic.com/v1/messages',
          jsonb_build_object(
            'model', 'claude-haiku-5-5',
            'max_tokens', 16000,
            'output_config', jsonb_build_object('effort', 'high', 'format', jsonb_build_object('type', 'json_schema', 'schema', public._invoice_schema())),
            'messages', jsonb_build_array(jsonb_build_object('role', 'user', 'content', jsonb_build_array(
              jsonb_build_object('type', case when f.mime = 'application/pdf' then 'document' else 'image' end,
                'source', jsonb_build_object('type', 'base64', 'media_type', f.mime, 'data', f.data)),
              jsonb_build_object('type', 'text', 'text', public._invoice_prompt()))))),
          jsonb_build_object('x-api-key', btrim(v_key), 'anthropic-version', '2026-10-21', 'content-type', 'application/json');
  update public.invoice_files set status = 'reading', scan_request = v_req, scan_at = now(), tries = tries + 1, error = '' where id = p_file;
  return 'reading';
exception when others then
  update public.invoice_files set status = 'error', error = left('Lecture impossible : ' || sqlerrm, 300) where id = p_file;
  return 'error';
end $$;

-- Ce que la lecture a rendu : la facture est triée, et une facture de marchandises devient une réception.
create or replace function public._invoice_apply(p_file uuid, p_result jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare
  f       public.invoice_files;
  s       public.invoice_settings;
  v_type  text := lower(coalesce(p_result ->> 'doc_type', ''));
  v_goods boolean := coalesce(p_result ->> 'goods', 'false') = 'true';
  v_sup   text := public._mtext(p_result -> 'supplier', 80);
  v_no    text := public._mtext(p_result -> 'bl_number', 60);
  v_date  date := public._mdate(p_result -> 'bl_date');
  v_sid   uuid;
  v_d     uuid;
  v_status text;
  v_note  text := '';
begin
  select * into f from public.invoice_files where id = p_file for update;
  if not found then return 'skip'; end if;
  select * into s from public.invoice_settings;
  update public.invoice_files set doc_type = left(v_type, 20), supplier = v_sup, number = v_no, doc_date = v_date,
      total_ht = round(public._mnum(p_result -> 'total_ht'), 2)
    where id = p_file;
  -- Le fournisseur : son nom exact, sinon un nom qui le contient (« Sysco France SAS » pour « Sysco »).
  v_sid := coalesce(public._supplier_by_name(v_sup),
    (select id from public.suppliers where public._supplier_same_name(name, v_sup) order by active desc, length(name) desc limit 1));
  if not (coalesce(p_result ->> 'readable', 'true'))::boolean then
    v_status := 'error';
    v_note := 'Document illisible : si ce sont des marchandises, saisis-les à la main dans Livraisons.';
  elsif v_type = 'avoir' then
    v_status := 'other';
    v_note := 'Avoir : pas pris en compte dans le stock.';
  elsif v_type not in ('facture', 'bon', 'ticket') or not v_goods then
    v_status := 'other';
    v_note := 'Pas des marchandises suivies en stock.';
  elsif coalesce(v_date, (coalesce(f.file_created, f.created_at) at time zone 'Europe/Paris')::date) < s.start_on then
    v_status := 'old';
    v_note := 'Datée d''avant le ' || to_char(s.start_on, 'DD/MM/YYYY') || ', jour où les factures ont commencé à compter : pas entrée en stock.';
  elsif public._doc_no(v_no) <> '' and exists (
      select 1 from public.deliveries x
      where x.doc_kind = 'facture' and public._doc_no(x.bl_number) = public._doc_no(v_no)
        and ((v_sid is not null and x.supplier_id = v_sid) or public._supplier_same_name(x.supplier_name, v_sup))) then
    v_status := 'duplicate';
    v_note := 'Même facture déjà lue (même fournisseur, même numéro).';
  end if;
  if v_status is not null then
    update public.invoice_files set status = v_status, note = v_note, error = case when v_status = 'error' then v_note else '' end,
        data = case when v_status = 'error' then data end, done_at = now()
      where id = p_file;
    return v_status;
  end if;

  insert into public.deliveries (doc_kind, supplier_id, supplier_name, created_by, scan_status, scan_at)
    values ('facture', v_sid, coalesce((select name from public.suppliers where id = v_sid), v_sup, ''), f.uploaded_by, 'pending', now())
    returning id into v_d;
  insert into public.delivery_photos (delivery_id, page, mime, data) values (v_d, 1, f.mime, f.data);
  perform public._delivery_apply_scan(v_d, p_result);
  -- Rien qui soit suivi en stock (tout en dehors de la mercuriale) : ce n'est pas une réception.
  if not exists (select 1 from public.delivery_lines where delivery_id = v_d and not skip
                   and (product_id is not null or merc_key is not null) and coalesce(quantity, 0) > 0) then
    delete from public.deliveries where id = v_d;
    update public.invoice_files set status = 'other', note = 'Aucun produit de la mercuriale sur cette facture : rien à entrer en stock.',
        data = null, done_at = now()
      where id = p_file;
    return 'other';
  end if;
  update public.invoice_files set status = 'goods', delivery_id = v_d, data = null, note = '', error = '', done_at = now() where id = p_file;
  return 'goods';
end $$;

-- Relever la réponse d'une lecture. Un service occupé ou muet : la lecture repart (trois essais).
create or replace function public._invoice_poll(p_file uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  f       public.invoice_files;
  v_code  int;
  v_body  text;
  v_out   boolean;
  v_err   text;
  r       jsonb;
  v_txt   text;
  v_retry boolean := false;
begin
  select * into f from public.invoice_files where id = p_file for update;
  if not found or f.status <> 'reading' or f.scan_request is null then return; end if;
  if to_regclass('net._http_response') is not null then
    execute 'select status_code, content, timed_out, error_msg from net._http_response where id = $1' into v_code, v_body, v_out, v_err using f.scan_request;
  end if;
  if v_code is null and coalesce(v_out, false) is false and coalesce(v_err, '') = '' then
    if f.scan_at < now() - interval '6 minutes' then
      update public.invoice_files set status = case when f.tries < 3 then 'new' else 'error' end, error = 'Pas de réponse de la lecture.' where id = p_file;
    end if;
    return;
  end if;
  begin
    if coalesce(v_out, false) or coalesce(v_err, '') <> '' then
      v_retry := true;
      raise exception 'Pas de réponse de la lecture (%).', coalesce(nullif(v_err, ''), 'délai dépassé');
    end if;
    r := v_body::jsonb;
    if v_code = 401 then raise exception 'La clé d''Anthropic est refusée : vérifie-la dans le coffre de Supabase.'; end if;
    if v_code in (429, 500, 529) then
      v_retry := true;
      raise exception 'Le service de lecture était occupé.';
    end if;
    if v_code <> 200 then raise exception 'Lecture refusée (%) : %', v_code, left(coalesce(r #>> '{error,message}', v_body), 200); end if;
    if r ->> 'stop_reason' = 'refusal' then raise exception 'La lecture a été refusée pour ce document.'; end if;
    if r ->> 'stop_reason' = 'max_tokens' then raise exception 'Facture trop longue pour une seule lecture : saisis-la à la main dans Livraisons.'; end if;
    select string_agg(b ->> 'text', '') into v_txt from jsonb_array_elements(r -> 'content') b where b ->> 'type' = 'text';
    if coalesce(btrim(v_txt), '') = '' then
      v_retry := true;
      raise exception 'La lecture n''a rien renvoyé.';
    end if;
    perform public._invoice_apply(p_file, v_txt::jsonb);
  exception when others then
    update public.invoice_files set status = case when v_retry and f.tries < 3 then 'new' else 'error' end, error = left(sqlerrm, 300)
      where id = p_file;
  end;
end $$;

-- Chaque minute (avec les livraisons) : relever les lectures en cours, puis en lancer trois au plus.
create or replace function public._invoice_auto_run() returns int
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  n int := 0;
  v text;
begin
  for r in select id from public.invoice_files where status = 'reading' order by scan_at loop
    begin
      perform public._invoice_poll(r.id);
    exception when others then null;
    end;
  end loop;
  for r in select id from public.invoice_files
           where status = 'new' and data is not null and (scan_at is null or scan_at < now() - interval '2 minutes')
           order by created_at limit 3 loop
    v := public._invoice_scan(r.id);
    exit when v in ('unavailable', 'cap');
    if v = 'reading' then n := n + 1; end if;
  end loop;
  -- Un fichier en erreur depuis un mois est effacé (sa fiche reste).
  update public.invoice_files set data = null where status = 'error' and data is not null and created_at < now() - interval '30 days';
  return n;
exception when others then
  return n;
end $$;

-- ---------- Le script Google : le dossier des factures ----------------------------------------------
-- p_files : [{id, name, mime, size, created}], les fichiers du dossier (et de ses sous-dossiers) arrivés ces dernières
-- semaines. Rend les fichiers à envoyer (six en attente de lecture au plus : la suite part au passage suivant).
create or replace function public.invoice_plan(p_key text, p_files jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s         public.invoice_settings;
  f         jsonb;
  v_send    jsonb := '[]'::jsonb;
  v_room    int;
  v_mime    text;
  v_size    bigint;
  v_created timestamptz;
  n_wait    int := 0;
begin
  if not public._invoice_key_ok(p_key) then return jsonb_build_object('ok', false, 'error', 'key'); end if;
  if coalesce(jsonb_typeof(p_files), '') <> 'array' then return jsonb_build_object('ok', false, 'error', 'payload'); end if;
  select * into s from public.invoice_settings;
  v_room := greatest(0, 6 - (select count(*) from public.invoice_files where status in ('new', 'reading'))::int);
  for f in select value from jsonb_array_elements(p_files) limit 3000 loop
    continue when jsonb_typeof(f) <> 'object' or coalesce(f ->> 'id', '') !~ '^[A-Za-z0-9_-]{10,200}$';
    continue when exists (select 1 from public.invoice_files where drive_id = f ->> 'id');
    begin
      v_created := (f ->> 'created')::timestamptz;
    exception when others then
      v_created := null;
    end;
    continue when v_created is null or (v_created at time zone 'Europe/Paris')::date < s.start_on;
    v_mime := lower(coalesce(f ->> 'mime', ''));
    v_size := case when coalesce(f ->> 'size', '') ~ '^\d{1,12}$' then (f ->> 'size')::bigint end;
    if v_mime not in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp') then
      insert into public.invoice_files (drive_id, name, mime, size, file_created, status, note, done_at)
        values (f ->> 'id', public._mtext(f -> 'name', 200), left(v_mime, 100), v_size, v_created, 'other',
                'Format que l''appli ne lit pas (seulement PDF, JPEG, PNG ou WebP).', now())
        on conflict (drive_id) do nothing;
      continue;
    end if;
    if v_size > 4000000 then
      insert into public.invoice_files (drive_id, name, mime, size, file_created, status, error, done_at)
        values (f ->> 'id', public._mtext(f -> 'name', 200), v_mime, v_size, v_created, 'error',
                'Fichier trop lourd pour la lecture (plus de 4 Mo) : si ce sont des marchandises, saisis-les à la main dans Livraisons.', now())
        on conflict (drive_id) do nothing;
      continue;
    end if;
    n_wait := n_wait + 1;
    if jsonb_array_length(v_send) < v_room then v_send := v_send || to_jsonb(f ->> 'id'); end if;
  end loop;
  update public.invoice_settings set synced_at = now() where id;
  return jsonb_build_object('ok', true, 'send', v_send, 'counts', jsonb_build_object('waiting', n_wait, 'send', jsonb_array_length(v_send)));
end $$;

-- p_file : {id, name, mime, created, data (base64)}.
create or replace function public.invoice_add(p_key text, p_file jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_created timestamptz;
  v_id      uuid;
begin
  if not public._invoice_key_ok(p_key) then return jsonb_build_object('ok', false, 'error', 'key'); end if;
  if coalesce(jsonb_typeof(p_file), '') <> 'object' or coalesce(p_file ->> 'id', '') !~ '^[A-Za-z0-9_-]{10,200}$' then
    return jsonb_build_object('ok', false, 'error', 'payload');
  end if;
  begin
    v_created := (p_file ->> 'created')::timestamptz;
  exception when others then
    v_created := null;
  end;
  begin
    v_id := public._invoice_store(p_file ->> 'id', p_file ->> 'name', p_file ->> 'mime', p_file ->> 'data', v_created, 'drive', null);
  exception when sqlstate 'P0001' then
    insert into public.invoice_files (drive_id, name, mime, file_created, status, error, done_at)
      values (p_file ->> 'id', public._mtext(p_file -> 'name', 200), left(lower(coalesce(p_file ->> 'mime', '')), 100), v_created, 'error', sqlerrm, now())
      on conflict (drive_id) do nothing;
    return jsonb_build_object('ok', true, 'status', 'error');
  end;
  return jsonb_build_object('ok', true, 'status', coalesce((select status from public.invoice_files where id = v_id), 'known'));
end $$;

-- ---------- Dans l'appli ----------------------------------------------------------------------------
-- « Ajouter une facture » (Livraisons) : gérant et responsables des stocks, avec leur compte. La lecture part tout de suite.
create or replace function public.invoice_upload(p_name text, p_mime text, p_data text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks, avec leur compte.' using errcode = '42501';
  end if;
  v_id := public._invoice_store(null, p_name, p_mime, p_data, now(), 'app', public.my_profile_id());
  perform public._invoice_scan(v_id);
  return public._invoice_file_json(v_id);
end $$;

-- Les fichiers reçus : tous pour le gérant (avec le dossier), les siens pour un responsable des stocks.
create or replace function public.invoice_files_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me    uuid := public.my_profile_id();
  v_all boolean := public.is_gerant();
begin
  if not v_all and not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'settings', case when v_all then (select jsonb_build_object('folder_url', folder_url, 'start_on', start_on, 'synced_at', synced_at)
                                      from public.invoice_settings) end,
    'read_today', (select count(*) from public.invoice_files where scan_at > now() - interval '24 hours'),
    'files', coalesce((select jsonb_agg(public._invoice_file_json(x.id) order by x.created_at desc)
                       from (select id, created_at from public.invoice_files where v_all or uploaded_by = me
                             order by created_at desc limit 150) x), '[]'::jsonb));
end $$;

-- Le lien du dossier des factures (Administration, Mercuriales) : il entre dans le script Google.
create or replace function public.invoice_folder_set(p_url text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_id text := substring(coalesce(p_url, '') from '/folders/([A-Za-z0-9_-]{10,})');
begin
  if not public.is_gerant() then raise exception 'Réservé au gérant.' using errcode = '42501'; end if;
  if btrim(coalesce(p_url, '')) <> '' and v_id is null then
    raise exception 'Lien du dossier non reconnu : il contient /folders/.' using errcode = 'P0001';
  end if;
  update public.invoice_settings
    set folder_url = case when v_id is null then '' else 'https://drive.google.com/drive/folders/' || v_id end, updated_at = now()
    where id;
end $$;

-- Relire un fichier en erreur (s'il est encore là).
create or replace function public.invoice_retry(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare f public.invoice_files;
begin
  select * into f from public.invoice_files where id = p_id for update;
  if not found or not (public.is_gerant() or (public.can('stocks') and f.uploaded_by = public.my_profile_id())) then
    raise exception 'Fichier introuvable.' using errcode = 'P0001';
  end if;
  if f.status <> 'error' or f.data is null then
    raise exception 'Ce fichier ne peut plus être relu : dépose-le de nouveau.' using errcode = 'P0001';
  end if;
  update public.invoice_files set status = 'new', error = '', note = '', tries = 0, scan_at = null where id = p_id;
  perform public._invoice_scan(p_id);
  return public._invoice_file_json(p_id);
end $$;

-- Relier (ou détacher, p_invoice vide) un bon et une facture à la main ; le stock suit. Accès Stocks, avec un compte.
create or replace function public.delivery_link(p_bon uuid, p_invoice uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := public.my_profile_id();
  b     public.deliveries;
  v_old uuid;
begin
  if not public.can('stocks') then
    raise exception 'Réservé au gérant et aux responsables des stocks.' using errcode = '42501';
  end if;
  select * into b from public.deliveries where id = p_bon and doc_kind = 'bon' for update;
  if not found or b.status <> 'done' then raise exception 'Bon de livraison introuvable ou pas encore réceptionné.' using errcode = 'P0001'; end if;
  if p_invoice is not null and not exists (select 1 from public.deliveries where id = p_invoice and doc_kind = 'facture' and status = 'done') then
    raise exception 'Facture introuvable ou pas encore entrée en stock.' using errcode = 'P0001';
  end if;
  v_old := b.invoice_id;
  if v_old is not distinct from p_invoice then return; end if;
  update public.deliveries set invoice_id = p_invoice, link_how = case when p_invoice is null then 'aucune' else 'main' end where id = p_bon;
  if v_old is not null then perform public._invoice_restate(v_old, me, ' (bon retiré de la facture)'); end if;
  if p_invoice is not null then
    perform public._invoice_restate(p_invoice, me, ' (déjà reçu avec le bon' || case when b.bl_number <> '' then ' n° ' || b.bl_number else '' end || ')');
  end if;
end $$;

-- =================================================================================================
-- 5. La réception : validation, écarts, correction, réparation
-- =================================================================================================
-- Une réception, avec ses lignes (comme en 0044) ; en plus, la facture d'un bon, les bons d'une facture et, une fois
-- réceptionnés, ceux qu'on peut relier à la main.
create or replace function public._delivery_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select to_jsonb(d) - 'scan_request'
    || jsonb_build_object(
      'pages', (select count(*) from public.delivery_photos ph where ph.delivery_id = d.id),
      'received_by_name', (select first_name from public.profiles where id = d.received_by),
      'auto_in', case when d.status = 'draft' and not d.auto_off and d.auto_after is not null
                      then greatest(0, ceil(extract(epoch from d.auto_after - now())))::int end,
      'invoice', (select jsonb_build_object('id', i.id, 'bl_number', i.bl_number, 'bl_date', i.bl_date, 'supplier_name', i.supplier_name)
                  from public.deliveries i where i.id = d.invoice_id),
      'bons', case when d.doc_kind = 'facture' then coalesce((
                select jsonb_agg(jsonb_build_object('id', b.id, 'bl_number', b.bl_number, 'bl_date', b.bl_date, 'received_at', b.received_at,
                                                    'link_how', b.link_how) order by b.received_at)
                from public.deliveries b where b.invoice_id = d.id), '[]'::jsonb) end,
      'link_options', case when d.status <> 'done' then '[]'::jsonb
        when d.doc_kind = 'facture' then coalesce((
          select jsonb_agg(jsonb_build_object('id', x.id, 'bl_number', x.bl_number, 'bl_date', x.day, 'supplier_name', x.supplier_name)
                           order by x.day desc)
          from (select b.id, b.bl_number, b.supplier_name, public._doc_day(b) as day from public.deliveries b
                where b.doc_kind = 'bon' and b.status = 'done' and b.invoice_id is null and public._doc_same_supplier(b.id, d.id)
                  and public._doc_day(b) between public._doc_day(d) - 62 and public._doc_day(d) + 7
                order by public._doc_day(b) desc limit 12) x), '[]'::jsonb)
        when d.invoice_id is null then coalesce((
          select jsonb_agg(jsonb_build_object('id', x.id, 'bl_number', x.bl_number, 'bl_date', x.day, 'supplier_name', x.supplier_name)
                           order by x.day desc)
          from (select i.id, i.bl_number, i.supplier_name, public._doc_day(i) as day from public.deliveries i
                where i.doc_kind = 'facture' and i.status = 'done' and public._doc_same_supplier(d.id, i.id)
                  and public._doc_day(i) between public._doc_day(d) - 7 and public._doc_day(d) + 62
                order by public._doc_day(i) desc limit 12) x), '[]'::jsonb)
        else '[]'::jsonb end,
      'lines', coalesce((select jsonb_agg(to_jsonb(l) || jsonb_build_object(
          'product_name', p.name, 'product_unit', p.unit, 'merc_name', m.name, 'merc_unit', m.unit,
          'product_pack', coalesce(p.pack_size, mp.pack_size), 'product_pack_name', coalesce(p.pack_name, mp.pack_name),
          'product_unit_size', coalesce(p.unit_size, mp.unit_size), 'product_unit_name', coalesce(p.unit_name, mp.unit_name),
          'ref_price', rp.price, 'ref_from', rp.src,
          'unit_issue', case when d.status = 'draft' then public._delivery_unit_issue(l.id) else '' end)
          order by l.position, l.label)
        from public.delivery_lines l
        left join public.products p on p.id = l.product_id
        left join public.merc_products m on m.key = l.merc_key
        left join public.products mp on l.product_id is null and mp.merc_key = l.merc_key
        left join lateral public._price_ref(coalesce(l.product_id, mp.id), coalesce(l.merc_key, p.merc_key), coalesce(d.received_at, now()), d.id) rp on true
        where l.delivery_id = d.id), '[]'::jsonb))
  from public.deliveries d where d.id = p_id
$$;

-- Les écarts (comme en 0044) ; pour une facture, en plus, ce qui n'est pas entré parce que l'inventaire l'avait déjà compté.
create or replace function public._delivery_issues(p_id uuid, p_day date, p_reading boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d     public.deliveries;
  l     record;
  r     record;
  v_sum numeric := 0;
  v_out jsonb := '[]';
  v_counted uuid[] := '{}';
  v_doc text;
begin
  select * into d from public.deliveries where id = p_id;
  v_doc := case when d.doc_kind = 'facture' then 'Facture' else 'Bon de livraison' end;
  for l in
    select x.*, coalesce(p.name, m.name, nullif(btrim(x.new_name), ''), nullif(btrim(x.label), ''), 'Produit') as pname,
           coalesce(nullif(p.unit, ''), nullif(m.unit, ''), x.unit, '') as punit, p.merc_key as pmerc, p.unit as pu,
           coalesce(m.category, '') as mcat
    from public.delivery_lines x
    left join public.products p on p.id = x.product_id
    left join public.merc_products m on m.key = coalesce(x.merc_key, p.merc_key)
    where x.delivery_id = p_id order by x.position, x.label
  loop
    v_sum := v_sum + coalesce(l.quantity, 0) * coalesce(l.unit_price, 0);
    if l.skip then
      if l.unmatched then
        v_out := v_out || jsonb_build_object('kind', 'unmatched', 'product', l.pname,
          'text', 'Pas trouvé dans la mercuriale : pas entré en stock (' || trim_scale(coalesce(l.quantity, 0)) || case when l.unit <> '' then ' ' || l.unit else '' end || ')');
      end if;
      continue;
    end if;
    if l.new_product and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'new', 'product', l.pname,
        'text', 'Nouveau produit ajouté à la mercuriale (' || coalesce(nullif(l.mcat, ''), nullif(l.new_category, ''), 'catégorie à choisir')
          || case when l.unit_price is not null then ', ' || public._eur(l.unit_price) || ' HT / ' || l.punit else '' end
          || ') : allergènes à compléter');
    end if;
    if l.ordered is not null and coalesce(l.quantity, 0) = 0 then
      v_out := v_out || jsonb_build_object('kind', 'missing', 'product', l.pname, 'text', 'Commandé ' || trim_scale(l.ordered) || ' ' || l.punit || ', pas livré');
    elsif l.ordered is not null and abs(l.quantity - l.ordered) > greatest(0.01, l.ordered * 0.02) then
      v_out := v_out || jsonb_build_object('kind', 'quantity', 'product', l.pname,
        'text', 'Commandé ' || trim_scale(l.ordered) || ', livré ' || trim_scale(l.quantity) || ' ' || l.punit);
    elsif d.order_id is not null and l.ordered is null and l.source <> 'order' and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'extra', 'product', l.pname,
        'text', 'Livré sans être commandé (' || trim_scale(l.quantity) || case when l.punit <> '' then ' ' || l.punit else '' end || ')');
    end if;
    if l.product_id is not null and l.unit_price is not null and coalesce(l.quantity, 0) > 0
       and public._prod_key(coalesce(l.unit, '')) = public._prod_key(coalesce(l.pu, '')) then
      select * into r from public._price_ref(l.product_id, l.pmerc, coalesce(d.received_at, now()), p_id);
      if r.price > 0 and abs(l.unit_price - r.price) / r.price > 0.05 then
        v_out := v_out || jsonb_build_object('kind', 'price', 'product', l.pname,
          'text', case when l.unit_price > r.price then 'Prix en hausse de ' else 'Prix en baisse de ' end
                  || round(abs(l.unit_price - r.price) / r.price * 100) || ' % '
                  || case r.src when 'bon' then 'par rapport au dernier bon' when 'mercuriale' then 'par rapport à la mercuriale' else 'par rapport à la fiche' end
                  || ' (' || public._eur(r.price) || ' → ' || public._eur(l.unit_price) || ' / ' || l.punit || ')');
      end if;
    end if;
    if l.use_by is not null and l.use_by < p_day + 2 and coalesce(l.quantity, 0) > 0 then
      v_out := v_out || jsonb_build_object('kind', 'use_by', 'product', l.pname, 'text', 'Date limite courte : ' || to_char(l.use_by, 'DD/MM/YYYY'));
    end if;
    -- Une facture : un produit compté à l'inventaire depuis la livraison n'est pas ajouté une deuxième fois.
    if d.doc_kind = 'facture' and d.status = 'done' and l.product_id is not null and coalesce(l.quantity, 0) > 0
       and not l.product_id = any (v_counted) and public._invoice_counted(p_id, l.product_id) then
      v_counted := v_counted || l.product_id;
      v_out := v_out || jsonb_build_object('kind', 'counted', 'product', l.pname,
        'text', 'Compté à l''inventaire depuis la livraison : la facture ne l''ajoute pas au stock');
    end if;
  end loop;
  if d.bl_total_ht is not null and v_sum > 0 and abs(d.bl_total_ht - v_sum) > 1 then
    v_out := v_out || jsonb_build_object('kind', 'total', 'product', '',
      'text', 'Total ' || case when d.doc_kind = 'facture' then 'de la facture ' else 'du bon ' end || public._eur(d.bl_total_ht) || ', lignes ' || public._eur(round(v_sum, 2)));
  end if;
  if p_reading and btrim(d.scan_note) <> '' then
    v_out := v_out || jsonb_build_object('kind', 'reading', 'product', '', 'text', 'Lecture à vérifier : ' || btrim(d.scan_note));
  end if;
  return v_out;
end $$;

-- Valider (comme en 0044), avec les factures : les produits sont d'abord résolus, la facture et ses bons reliés, puis un
-- bon fait entrer ce qu'il apporte et une facture seulement ce que ses bons n'ont pas apporté.
create or replace function public._delivery_validate(p_id uuid, p_ok boolean, p_temp numeric, p_note text, p_by uuid, p_auto boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d      public.deliveries;
  l      public.delivery_lines;
  p      public.products;
  v_issues jsonb;
  m      public.email_settings;
  v_body text := '';
  v_who  text;
  v_check text;
  v_bill boolean;
  v_bons text;
  n_gap  int;
  n_new  int;
begin
  select * into d from public.deliveries where id = p_id for update;
  if not found then raise exception 'Réception introuvable.' using errcode = 'P0001'; end if;
  if d.status <> 'draft' then raise exception 'Cette livraison est déjà réceptionnée.' using errcode = 'P0001'; end if;
  v_bill := d.doc_kind = 'facture';
  if p_ok is not true and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'Décris le problème constaté à la réception.' using errcode = 'P0001';
  end if;
  v_check := public._delivery_units_check(p_id);
  if v_check <> '' then
    raise exception '%', v_check || case when p_auto then '' else ' Touche « Vérifier » sur la ligne pour indiquer la quantité reçue.' end
      using errcode = 'P0001';
  end if;
  perform public._delivery_new_products(p_id, p_by);
  if p_auto then
    update public.delivery_lines set skip = true, unmatched = not public._delivery_fee(label)
      where delivery_id = p_id and not skip and product_id is null and merc_key is null and coalesce(quantity, 0) > 0;
    if not exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0) then
      raise exception 'Aucun produit de la mercuriale reconnu sur %: vérifie les lignes, puis valide.',
        case when v_bill then 'la facture ' else 'le bon ' end using errcode = 'P0001';
    end if;
  else
    if exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and product_id is null and merc_key is null and coalesce(quantity, 0) > 0) then
      raise exception 'Chaque ligne livrée doit être reliée à un produit de la mercuriale (ou marquée « pas en stock »).' using errcode = 'P0001';
    end if;
    if not exists (select 1 from public.delivery_lines where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0) and p_ok is true then
      raise exception 'Aucune quantité livrée : indique ce qui est arrivé.' using errcode = 'P0001';
    end if;
  end if;

  -- Chaque produit de la mercuriale livré devient suivi en stock.
  for l in select * from public.delivery_lines
           where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0 and product_id is null and merc_key is not null loop
    update public.delivery_lines set product_id = public._stock_from_merc(l.merc_key) where id = l.id;
  end loop;
  -- La facture et ses bons, reliés avant de compter.
  perform public._doc_link(p_id);
  select * into d from public.deliveries where id = p_id;

  for l in select * from public.delivery_lines
           where delivery_id = p_id and not skip and coalesce(quantity, 0) > 0 and product_id is not null order by position loop
    select * into p from public.products where id = l.product_id;
    -- Un bon fait entrer ce qu'il apporte ; une facture, plus bas, ce que ses bons n'ont pas apporté.
    if not v_bill then
      perform public._move_stock(l.product_id, p.quantity + l.quantity, 'reception',
        'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end, p_by);
    end if;
    if l.pack_size > 0 and l.packs > 0 and abs(l.packs * l.pack_size - l.quantity) <= greatest(0.001, l.quantity * 0.01)
       and (select c.cls from public._unit_class(p.unit) c) <> 'colis'
       and (p.pack_size is null or (l.unit_ok and p.pack_size <> l.pack_size)) then
      update public.products set pack_size = l.pack_size, pack_name = left(coalesce(nullif(lower(btrim(l.pack_name)), ''), 'colis'), 30)
        where id = l.product_id;
    end if;
    perform public._delivery_alias_learn(p_id, l.label, l.product_id);
  end loop;

  -- Le dernier prix payé (dans l'unité du stock), sauf s'il en existe un plus récent.
  update public.products pr set last_price = x.unit_price, last_price_at = coalesce(d.bl_date, public.service_day())
    from (select distinct on (l2.product_id) l2.product_id, l2.unit_price
          from public.delivery_lines l2 join public.products q on q.id = l2.product_id
          where l2.delivery_id = p_id and not l2.skip and coalesce(l2.quantity, 0) > 0 and l2.unit_price > 0
            and public._prod_key(coalesce(l2.unit, '')) = public._prod_key(coalesce(q.unit, ''))
          order by l2.product_id, l2.position desc) x
    where pr.id = x.product_id and (pr.last_price_at is null or pr.last_price_at <= coalesce(d.bl_date, public.service_day()));

  if d.order_id is not null then
    update public.order_lines ol set received_quantity = coalesce((select sum(x.quantity) from public.delivery_lines x
        where x.delivery_id = p_id and x.product_id = ol.product_id and not x.skip), 0)
      where ol.order_id = d.order_id;
    update public.orders set status = 'received', received_by = p_by, received_at = now(),
        reception_ok = coalesce(p_ok, false), reception_temp = p_temp, reception_note = left(coalesce(btrim(p_note), ''), 200)
      where id = d.order_id and status = 'sent';
  end if;

  update public.deliveries set status = 'done', ok = coalesce(p_ok, false), temp = p_temp, note = left(coalesce(btrim(p_note), ''), 500),
      received_by = p_by, received_at = now(), auto = p_auto, auto_after = null, auto_error = ''
    where id = p_id;
  -- Ce que la facture ajoute ; ou ce qu'un bon arrivé après sa facture lui retire.
  if v_bill then
    perform public._invoice_restate(p_id, p_by, '');
  elsif d.invoice_id is not null then
    perform public._invoice_restate(d.invoice_id, p_by, ' (déjà reçu avec le bon' || case when d.bl_number <> '' then ' n° ' || d.bl_number else '' end || ')');
  end if;
  v_issues := public._delivery_issues(p_id, public.service_day(), p_auto);
  update public.deliveries set issues = v_issues where id = p_id;

  -- Le gérant est prévenu d'un problème, d'un écart ou d'un nouveau produit.
  select count(*) filter (where i ->> 'kind' <> 'new'), count(*) filter (where i ->> 'kind' = 'new') into n_gap, n_new
    from jsonb_array_elements(v_issues) i;
  select * into m from public.email_settings;
  if (p_ok is not true or jsonb_array_length(v_issues) > 0) and m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
    v_who := coalesce((select first_name from public.profiles where id = p_by), 'l''équipe');
    select string_agg('- ' || case when i ->> 'product' <> '' then (i ->> 'product') || ' : ' else '' end || (i ->> 'text'), E'\n') into v_body
      from jsonb_array_elements(v_issues) i;
    select string_agg(case when b.bl_number <> '' then 'n° ' || b.bl_number else 'du ' || to_char(public._doc_day(b), 'DD/MM') end, ', ' order by b.received_at)
      into v_bons from public.deliveries b where b.invoice_id = p_id;
    perform public._email_queue('livraison', m.notify_email,
      case when v_bill then 'Facture ' || coalesce(nullif(d.supplier_name, ''), 'reçue') else 'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'reçue') end || ' : '
      || case when p_ok is not true then 'problème signalé'
              else concat_ws(', ', case when n_gap > 0 or n_new = 0 then n_gap || ' écart(s)' end,
                             case when n_new > 0 then n_new || case when n_new > 1 then ' nouveaux produits' else ' nouveau produit' end end) end,
      case when v_bill and p_auto then 'Facture entrée en stock toute seule, d''après '
             || case when exists (select 1 from public.invoice_files f where f.delivery_id = d.id and f.source = 'app')
                     then 'la facture ajoutée dans Livraisons' else 'le dossier des factures d''achat' end
           when v_bill then 'Facture entrée en stock par ' || v_who
           when p_auto then 'Réception automatique, d''après la photo du bon prise par ' || v_who
           else 'Réception par ' || v_who end
      || case when d.bl_number <> '' then case when v_bill then ', facture n° ' else ', bon n° ' end || d.bl_number else '' end || E'.\n'
      || case when v_bill and v_bons is not null then 'Déjà reçue en partie avec le bon de livraison ' || v_bons || E' : seul ce qui manquait est entré en stock.\n' else '' end
      || E'\n'
      || case when p_ok is not true then 'Problème signalé : ' || coalesce(btrim(p_note), '') || E'\n\n' else '' end
      || coalesce(v_body, '')
      || case when n_new > 0 then E'\n\nLes nouveaux produits partent en bas de PRIX INGREDIENTS (mercuriale Saveurs Nomades) au prochain passage '
           || 'du script Google, avec leur prix dans HISTORIQUE PRIX. Il te reste leurs allergènes à remplir.' else '' end
      || E'\n\n[[Voir ' || case when v_bill then 'la facture' else 'la livraison' end || '|' || m.app_url || '#/livraisons?l=' || p_id || ']]');
  end if;
  return public._delivery_json(p_id);
end $$;

-- Corriger après coup (comme en 0044). Une ligne de facture ne bouge pas le stock elle-même : la facture refait son
-- compte ; un bon relié à une facture le lui fait refaire aussi.
create or replace function public.delivery_fix_line(p_line uuid, p_quantity numeric, p_product uuid, p_merc_key text, p_skip boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := public._member();
  l      public.delivery_lines;
  d      public.deliveries;
  v_qty  numeric;
  v_new  uuid;
  v_skip boolean := coalesce(p_skip, false);
  v_note text;
  q      numeric;
  v_cancel boolean;
  v_key  text;
begin
  select * into l from public.delivery_lines where id = p_line;
  if not found then raise exception 'Ligne introuvable.' using errcode = 'P0001'; end if;
  select * into d from public.deliveries where id = l.delivery_id for update;
  select * into l from public.delivery_lines where id = p_line for update;
  if d.status <> 'done' then raise exception 'Cette livraison n''est pas encore réceptionnée : corrige la ligne dans la liste.' using errcode = 'P0001'; end if;
  if d.received_at < now() - interval '7 days' then
    raise exception 'Cette livraison date de plus de 7 jours : corrige le stock dans Stocks.' using errcode = 'P0001';
  end if;
  if p_quantity is not null and (p_quantity < 0 or p_quantity > 100000) then raise exception 'Vérifie la quantité.' using errcode = 'P0001'; end if;
  v_qty := round(coalesce(p_quantity, l.quantity, 0), 3);
  v_new := l.product_id;
  if p_product is not null then
    select id into v_new from public.products where id = p_product;
    if not found then raise exception 'Produit introuvable.' using errcode = 'P0001'; end if;
  elsif coalesce(p_merc_key, '') <> '' then
    if not exists (select 1 from public.merc_products where key = p_merc_key) then raise exception 'Produit introuvable.' using errcode = 'P0001'; end if;
    v_new := public._stock_from_merc(p_merc_key);
  end if;
  if not v_skip and v_new is null and v_qty > 0 then
    raise exception 'Choisis le produit de la mercuriale, ou marque la ligne « pas suivie en stock ».' using errcode = 'P0001';
  end if;
  v_cancel := l.new_product and (v_skip or v_new is distinct from l.product_id);

  if d.doc_kind = 'facture' then
    -- Ce que la ligne avait fait entrer sort de son ancien produit ; la facture refait son compte plus bas.
    if coalesce(l.stocked, 0) > 0 and l.product_id is not null and (v_skip or v_new is distinct from l.product_id) then
      select quantity into q from public.products where id = l.product_id;
      perform public._move_stock(l.product_id, q - l.stocked, 'reception',
        left('Facture ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · n° ' || d.bl_number else '' end || ' (correction)', 200), me);
      update public.delivery_lines set stocked = 0 where id = p_line;
    end if;
  else
    v_note := 'Livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur') || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end || ' (correction)';
    if not l.skip and l.product_id is not null and coalesce(l.quantity, 0) > 0
       and (v_skip or v_new is distinct from l.product_id or v_qty <> l.quantity) then
      select quantity into q from public.products where id = l.product_id;
      if v_skip or v_new is distinct from l.product_id then
        perform public._move_stock(l.product_id, q - l.quantity, 'reception', v_note, me);
      else
        perform public._move_stock(l.product_id, q + v_qty - l.quantity, 'reception', v_note, me);
      end if;
    end if;
    if not v_skip and v_new is not null and v_qty > 0
       and (l.skip or l.product_id is null or v_new is distinct from l.product_id or coalesce(l.quantity, 0) = 0) then
      select quantity into q from public.products where id = v_new;
      perform public._move_stock(v_new, q + v_qty, 'reception', v_note, me);
    end if;
  end if;

  update public.delivery_lines set quantity = v_qty, product_id = v_new, merc_key = case when v_new is null then merc_key end,
      skip = v_skip, unmatched = false, new_product = new_product and not v_cancel
    where id = p_line;
  if v_skip or v_new is distinct from l.product_id then
    perform public._delivery_alias_learn(d.id, l.label, case when v_skip then null else v_new end);
  end if;
  if v_cancel then
    update public.merc_additions set status = 'cancelled', message = 'Ligne corrigée dans l''appli'
      where line_id = l.id and status in ('pending', 'error')
      returning key into v_key;
    if v_key is not null then
      update public.products set active = false
        where merc_key = v_key and quantity = 0 and id is distinct from v_new
          and not exists (select 1 from public.delivery_lines x where x.product_id = products.id and x.id <> l.id and not x.skip);
      delete from public.merc_products where key = v_key;
    end if;
  end if;
  if d.order_id is not null then
    update public.order_lines ol set received_quantity = coalesce((select sum(x.quantity) from public.delivery_lines x
        where x.delivery_id = d.id and x.product_id = ol.product_id and not x.skip), 0)
      where ol.order_id = d.order_id;
  end if;
  if d.doc_kind = 'facture' then
    perform public._invoice_restate(d.id, me, ' (correction)');
  elsif d.invoice_id is not null then
    perform public._invoice_restate(d.invoice_id, me, ' (correction du bon' || case when d.bl_number <> '' then ' n° ' || d.bl_number else '' end || ')');
  end if;
  update public.deliveries set issues = public._delivery_issues(d.id, ((d.received_at at time zone 'Europe/Paris') - interval '5 hours')::date, d.auto)
    where id = d.id;
  return public._delivery_json(d.id);
end $$;

-- Réparer les réceptions passées (comme en 0044). Une ligne de facture convertie fait refaire son compte à la facture
-- (sans bouger le stock si un inventaire a eu lieu depuis) ; un bon converti, à sa facture.
create or replace function public._stock_repair(p_product uuid default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  l    public.delivery_lines;
  d    public.deliveries;
  c    record;
  q    numeric;
  q2   numeric;
  v_moved numeric;
  v_inv boolean;
  n    int := 0;
begin
  for l in
    select x.* from public.delivery_lines x
      join public.deliveries y on y.id = x.delivery_id
      join public.products p on p.id = x.product_id
    where y.status = 'done' and not x.skip and coalesce(x.quantity, 0) > 0 and btrim(coalesce(x.unit, '')) <> ''
      and public._prod_key(x.unit) <> public._prod_key(p.unit)
      and (p_product is null or x.product_id = p_product)
      and not exists (select 1 from public.stock_repairs s where s.line_id = x.id and s.done)
    order by y.received_at, x.position
  loop
    select * into d from public.deliveries where id = l.delivery_id;
    select * into c from public._line_convert(l);
    if not c.ok then
      insert into public.stock_repairs (line_id, delivery_id, product_id, before_qty, before_unit, done)
        values (l.id, l.delivery_id, l.product_id, l.quantity, l.unit, false)
        on conflict (line_id) do nothing;
      continue;
    end if;
    if abs(c.qty - l.quantity) < 0.0005 then
      update public.delivery_lines set unit = c.unit, unit_price = c.price where id = l.id;
      delete from public.stock_repairs where line_id = l.id;
      continue;
    end if;
    v_moved := 0;
    v_inv := exists (select 1 from public.stock_moves m where m.product_id = l.product_id and m.reason = 'inventaire' and m.done_at > d.received_at);
    if d.doc_kind = 'facture' then
      if v_inv then
        -- Le compte a été refait depuis : la ligne est convertie, sans bouger le stock.
        update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price,
            stocked = case when stocked is null then null else round(stocked * c.qty / l.quantity, 3) end
          where id = l.id;
      else
        select quantity into q from public.products where id = l.product_id;
        update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price where id = l.id;
        perform public._invoice_restate(d.id, null, ' (correction d''unité)');
        select quantity into q2 from public.products where id = l.product_id;
        v_moved := q2 - q;
      end if;
    else
      if not v_inv then
        select quantity into q from public.products where id = l.product_id for update;
        q2 := public._move_stock(l.product_id, q + c.qty - l.quantity, 'ajustement',
          left('Correction d''unité · livraison ' || coalesce(nullif(d.supplier_name, ''), 'fournisseur')
            || case when d.bl_number <> '' then ' · BL ' || d.bl_number else '' end || ' du ' || to_char(coalesce(d.bl_date, d.received_at::date), 'DD/MM')
            || ' : ' || public._qty_fr(l.quantity) || ' ' || l.unit || ' → ' || public._qty_fr(c.qty) || ' ' || c.unit, 200), null);
        v_moved := q2 - q;
      end if;
      update public.delivery_lines set quantity = c.qty, unit = c.unit, unit_price = c.price where id = l.id;
      if d.invoice_id is not null and not v_inv then
        perform public._invoice_restate(d.invoice_id, null, ' (correction d''unité du bon)');
      end if;
    end if;
    insert into public.stock_repairs (line_id, delivery_id, product_id, before_qty, before_unit, after_qty, after_unit, moved, done, at)
      values (l.id, l.delivery_id, l.product_id, l.quantity, l.unit, c.qty, c.unit, v_moved, true, now())
      on conflict (line_id) do update set after_qty = excluded.after_qty, after_unit = excluded.after_unit, moved = excluded.moved,
        done = true, at = now();
    n := n + 1;
  end loop;
  return n;
end $$;

-- Chaque minute (comme en 0041) : d'abord les factures (lecture, tri), puis les lectures des bons, les validations
-- automatiques et l'alerte d'une réception restée bloquée.
create or replace function public.delivery_auto_run() returns int
language plpgsql security definer set search_path = '' as $$
declare
  r   record;
  n   int := 0;
  m   public.email_settings;
  v_why text;
begin
  begin
    perform public._invoice_auto_run();
  exception when others then null;
  end;
  for r in select id from public.deliveries where status = 'draft' and scan_status = 'pending' and scan_at > now() - interval '1 day' loop
    begin
      perform public._delivery_scan_poll(r.id);
    exception when others then null;
    end;
  end loop;
  for r in select id, created_by from public.deliveries
           where status = 'draft' and scan_status = 'done' and not auto_off and auto_after <= now() order by auto_after loop
    begin
      perform public._delivery_validate(r.id, true, null, '', r.created_by, true);
      n := n + 1;
    exception when others then
      update public.deliveries set auto_after = null, auto_error = left(sqlerrm, 300) where id = r.id;
    end;
  end loop;

  select * into m from public.email_settings;
  for r in select d.* from public.deliveries d
           where d.status = 'draft' and not d.auto_off and d.auto_alert_at is null
             and d.created_at > now() - interval '1 day' and coalesce(d.scan_at, d.created_at) < now() - interval '15 minutes'
             and (d.scan_status = 'error' or d.auto_error <> ''
                  or (d.scan_status = 'none' and exists (select 1 from public.delivery_photos ph where ph.delivery_id = d.id))) loop
    begin
      update public.deliveries set auto_alert_at = now() where id = r.id;
      if m.enabled and coalesce(m.notify_delivery, true) and m.notify_email <> '' then
        v_why := coalesce(nullif(r.auto_error, ''), case when r.scan_status = 'error' then nullif(r.scan_error, '') end,
                          'la lecture automatique n''était pas disponible');
        if r.doc_kind = 'facture' then
          perform public._email_queue('livraison', m.notify_email,
            'Facture ' || coalesce(nullif(r.supplier_name, ''), 'reçue') || ' : à finir dans l''appli',
            'La facture' || case when r.bl_number <> '' then ' n° ' || r.bl_number else '' end
            || ' du dossier des factures d''achat n''a pas pu entrer en stock toute seule : ' || v_why || E'\n\n'
            || 'Le stock n''est pas encore mis à jour. Ouvre la facture dans Livraisons pour vérifier les lignes et valider.'
            || E'\n\n[[Voir la facture|' || m.app_url || '#/livraisons?l=' || r.id || ']]');
        else
          perform public._email_queue('livraison', m.notify_email,
            'Livraison ' || coalesce(nullif(r.supplier_name, ''), 'à finir') || ' : réception à finir dans l''appli',
            'Le bon photographié par ' || coalesce((select first_name from public.profiles where id = r.created_by), 'l''équipe')
            || ' n''a pas pu être réceptionné tout seul : ' || v_why || E'\n\n'
            || 'Le stock n''est pas encore mis à jour. Ouvre la livraison pour vérifier les lignes et valider.'
            || E'\n\n[[Voir la livraison|' || m.app_url || '#/livraisons?l=' || r.id || ']]');
        end if;
      end if;
    exception when others then null;
    end;
  end loop;
  return n;
exception when others then
  return n;
end $$;

-- =================================================================================================
-- 6. Droits
-- =================================================================================================
revoke all on function public._doc_no(text), public._supplier_same_name(text, text), public._doc_same_supplier(uuid, uuid),
  public._doc_day(public.deliveries), public._doc_refs(jsonb), public._doc_match(uuid, uuid), public._doc_link(uuid),
  public._invoice_counted(uuid, uuid), public._invoice_restate(uuid, uuid, text), public._doc_content(uuid),
  public._invoice_schema(), public._invoice_prompt(), public._invoice_key_ok(text),
  public._invoice_store(text, text, text, text, timestamptz, text, uuid), public._invoice_file_json(uuid),
  public._invoice_scan(uuid), public._invoice_apply(uuid, jsonb), public._invoice_poll(uuid), public._invoice_auto_run(),
  public.invoice_plan(text, jsonb), public.invoice_add(text, jsonb), public.invoice_upload(text, text, text),
  public.invoice_files_list(), public.invoice_folder_set(text), public.invoice_retry(uuid), public.delivery_link(uuid, uuid),
  public._delivery_json(uuid), public._delivery_issues(uuid, date, boolean), public._delivery_apply_scan(uuid, jsonb),
  public._delivery_validate(uuid, boolean, numeric, text, uuid, boolean), public._stock_repair(uuid), public.delivery_auto_run()
  from public, anon, authenticated;
-- Le script Google, avec la clé publique de l'appli (rôle anon) puis la clé de synchronisation.
grant execute on function public.invoice_plan(text, jsonb), public.invoice_add(text, jsonb) to anon, authenticated;
-- Avec un compte seulement (gérant, ou responsable des stocks) ; jamais par code PIN.
grant execute on function public.invoice_upload(text, text, text), public.invoice_files_list(), public.invoice_folder_set(text),
  public.invoice_retry(uuid), public.delivery_link(uuid, uuid) to authenticated;
-- L'équipe, avec son compte ou son code PIN (comme avant).
grant execute on function public.delivery_scan(uuid), public.delivery_fix_line(uuid, numeric, uuid, text, boolean) to anon, authenticated;

commit;
