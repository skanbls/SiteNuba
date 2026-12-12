-- =====================================================================
-- Nuba Gestion · migration 0035 · fermeture de caisse automatique : Zelty (caisse) et Yavin (terminal CB)
--
-- À exécuter dans Supabase, après la 0034 :
--   SQL Editor > New query > coller tout ce fichier > Run.
-- Supabase doit répondre « Success. No rows returned ».
-- Tout passe ou rien ne passe : en cas d'erreur, la base reste comme avant.
-- La relancer ne casse rien : elle ne crée rien deux fois et n'efface aucune donnée.
-- Elle complète aussi la 0031 (factures des achats) si celle-ci n'est passée qu'en partie.
--
-- Le soir, l'équipe ne compte plus que les espèces. Le chiffre d'affaires, les tickets, les couverts et le
-- détail par moyen de paiement viennent de Zelty ; le total du terminal CB et les pourboires viennent de Yavin.
-- La base relève les écarts : espèces comptées contre espèces attendues (Zelty), terminal Yavin contre cartes
-- encaissées dans Zelty. Le fond de caisse se préremplit (celui laissé la veille, puis le fond habituel).
--
-- La lecture est faite par la fonction Edge « caisse » (supabase/functions/caisse/index.ts), que le gérant
-- colle une fois dans Supabase, comme « push ». Les deux clés d'accès vont dans le coffre (Vault) :
-- « zelty_api_key » et « yavin_api_key ». Elles ne passent jamais par l'appli ni par le dépôt.
-- La base demande une lecture quand l'équipe ouvre la fermeture, puis chaque heure pour les trois jours
-- précédents (tâche planifiée « nuba-caisse ») : le chiffre définitif d'une journée arrive après 5 h.
--
-- Le script Google recopie chaque jour terminé dans l'onglet « Ventes du jour » du tableau de bord
-- (closings_daily) : CA TTC, CB, espèces, titres-restaurant et autres, tickets, couverts.
-- =====================================================================
begin;

do $$ begin
  if to_regprocedure('public.save_cash_closing(date, jsonb, boolean)') is null or to_regprocedure('public.closing_photo(date)') is null then
    raise exception 'Il manque la mise à jour 0026 (fermeture de caisse). Exécute-la d''abord, puis relance celle-ci (0035).';
  end if;
  if to_regprocedure('public._email_queue(text, text, text, text)') is null then
    raise exception 'Il manque la mise à jour 0022 (e-mails). Exécute-la d''abord, puis relance celle-ci (0035).';
  end if;
end $$;

-- ---------- La 0031 (factures des achats payés en espèces), complétée si besoin --------------------
-- Même contenu que la 0031, écrit pour pouvoir repasser : ce qui existe déjà est gardé tel quel.
create table if not exists public.cash_expense_photos (
  closing_id uuid not null references public.cash_closings (id) on delete cascade,
  expense_id text not null check (expense_id ~ '^[A-Za-z0-9-]{6,40}$'),
  mime       text not null check (mime in ('image/jpeg', 'image/png', 'image/webp')),
  data       text not null check (length(data) <= 820000),   -- base64
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (closing_id, expense_id)
);
alter table public.cash_expense_photos enable row level security;
revoke all on public.cash_expense_photos from anon, authenticated;
-- Lecture et écriture par les fonctions ci-dessous seulement.

-- Les dépenses, chacune avec « receipt » : sa facture est-elle jointe ?
create or replace function public._expenses_with_receipts(p_closing uuid, p_expenses jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(e || jsonb_build_object('receipt', exists (
      select 1 from public.cash_expense_photos ph where ph.closing_id = p_closing and ph.expense_id = e ->> 'id')) order by ord), '[]')
  from jsonb_array_elements(case when jsonb_typeof(p_expenses) = 'array' then p_expenses else '[]' end) with ordinality x(e, ord)
$$;

-- Les anciennes dépenses reçoivent un identifiant, pour pouvoir y joindre une facture (seulement celles qui n'en ont pas).
update public.cash_closings c set expenses = x.fixed
  from (select c2.id, public._expenses_with_receipts(c2.id, (
            select coalesce(jsonb_agg(case when coalesce(e ->> 'id', '') = '' then e || jsonb_build_object('id', substr(md5(c2.id::text || ord::text), 1, 12)) else e end
                                      order by ord), '[]')
            from jsonb_array_elements(c2.expenses) with ordinality y(e, ord))) as fixed
        from public.cash_closings c2
        where jsonb_typeof(c2.expenses) = 'array' and c2.expenses <> '[]'::jsonb) x
  where x.id = c.id and x.fixed is distinct from c.expenses;

-- Photo de la facture d'une dépense : comme la photo du Z.
create or replace function public.set_expense_photo(p_day date, p_expense text, p_mime text, p_data text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  d    date := coalesce(p_day, public.service_day());
  v_id uuid;
  st   text;
begin
  perform public._member();
  if d <> public.service_day() and not public.can('caisse') then
    raise exception 'Seuls le gérant et les responsables de la caisse corrigent un autre jour.' using errcode = '42501';
  end if;
  if coalesce(p_expense, '') !~ '^[A-Za-z0-9-]{6,40}$' then
    raise exception 'Dépense introuvable : enregistre d''abord le brouillon.' using errcode = 'P0001';
  end if;
  select c.id, c.status into v_id, st from public.cash_closings c where c.day = d;
  if v_id is null then
    insert into public.cash_closings (day, updated_by) values (d, public.my_profile_id()) returning cash_closings.id into v_id;
  elsif st = 'closed' and not public.can('caisse') then
    raise exception 'La caisse de ce jour est déjà clôturée.' using errcode = '42501';
  end if;
  if coalesce(p_data, '') = '' then
    delete from public.cash_expense_photos where closing_id = v_id and expense_id = p_expense;
  else
    if p_mime not in ('image/jpeg', 'image/png', 'image/webp') or length(p_data) > 820000 or p_data !~ '^[A-Za-z0-9+/=]+$' then
      raise exception 'Photo refusée : JPEG, PNG ou WebP de 600 ko au plus.' using errcode = 'P0001';
    end if;
    insert into public.cash_expense_photos (closing_id, expense_id, mime, data, created_by)
      values (v_id, p_expense, p_mime, p_data, public.my_profile_id())
      on conflict (closing_id, expense_id) do update set mime = excluded.mime, data = excluded.data, created_by = excluded.created_by, created_at = now();
  end if;
  update public.cash_closings set expenses = public._expenses_with_receipts(v_id, expenses) where id = v_id;
end $$;

create or replace function public.expense_photo(p_day date, p_expense text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r record;
begin
  if not (public.can('caisse') or public.is_accountant() or (public.my_profile_id() is not null and p_day = public.service_day())) then
    raise exception 'Accès refusé.' using errcode = '42501';
  end if;
  select ph.mime, ph.data into r from public.cash_expense_photos ph join public.cash_closings c on c.id = ph.closing_id
    where c.day = p_day and ph.expense_id = p_expense;
  if not found then return null; end if;
  return jsonb_build_object('mime', r.mime, 'data', r.data);
end $$;

revoke all on function public._expenses_with_receipts(uuid, jsonb), public.set_expense_photo(date, text, text, text),
  public.expense_photo(date, text) from public, anon, authenticated;
grant execute on function public.set_expense_photo(date, text, text, text), public.expense_photo(date, text) to anon, authenticated;

-- ---------- Ce que Zelty et Yavin ajoutent à la fermeture ------------------------------------
alter table public.cash_closings
  add column if not exists z_meal_card numeric(10, 2) check (z_meal_card >= 0),  -- titres-restaurant payés par carte (passent par le terminal)
  add column if not exists tpe_total numeric(10, 2),                           -- total du terminal Yavin (ventes, remboursements déduits)
  add column if not exists tpe_detail jsonb,                                    -- par réseau, nombre de paiements, remboursements
  add column if not exists z_detail jsonb,                                    -- moyens de paiement lus dans Zelty ; null : Z recopié à la main
  add column if not exists auto_at timestamptz;                              -- dernière mise à jour par Zelty ou Yavin

-- ---------- Réglage unique de la caisse automatique ------------------------------------------
-- Rien de secret ici : les clés restent dans le coffre.
create table if not exists public.cash_auto (
  id              boolean primary key default true check (id),
  function_url    text not null default '',
  usual_float     numeric(10, 2) check (usual_float >= 0),          -- fond de caisse laissé chaque soir
  tips_in_amount  boolean not null default false,                    -- le montant Yavin comprend-il le pourboire ?
  yavin_serials   text[] not null default '{}',                      -- terminaux de la Nuba (vide : tous ceux du compte)
  method_kinds    jsonb not null default '{}',                       -- moyen de paiement Zelty (id) → cash, card, meal_card…
  zelty_methods   jsonb not null default '[]',                       -- [{id, name, guess}] lus dans Zelty
  yavin_terminals jsonb not null default '[]',                       -- numéros de série vus chez Yavin
  zelty_ok_at     timestamptz,
  yavin_ok_at     timestamptz,
  zelty_error     text not null default '',
  yavin_error     text not null default '',
  updated_at      timestamptz not null default now()
);
insert into public.cash_auto default values on conflict (id) do nothing;
alter table public.cash_auto enable row level security;
revoke all on public.cash_auto from anon, authenticated;

-- Une lecture par jour de service : demandée, en cours, faite ou en erreur, avec ce qui a été lu (en euros).
create table if not exists public.cash_sync (
  day          date primary key,
  status       text not null default 'queued' check (status in ('queued', 'running', 'done', 'error')),
  requested_at timestamptz not null default now(),
  started_at   timestamptz,
  finished_at  timestamptz,
  tries        smallint not null default 0,
  zelty        jsonb,      -- {ok, ca_ttc, ca_ht, tickets, covers, open_orders, z_number, payments: [{id, name, amount, guess}]}
  yavin        jsonb,      -- {ok, total, gifts, count, refunds, card, meal, other, by_scheme, terminals}
  error        text not null default '',
  diag         jsonb       -- forme des réponses (noms des champs seulement), pour le réglage
);
alter table public.cash_sync enable row level security;
revoke all on public.cash_sync from anon, authenticated;
-- Lecture et écriture par les fonctions ci-dessous seulement.

-- ---------- Petites fonctions ----------------------------------------------------------------
-- La caisse automatique est-elle prête ? (adresse de la fonction et au moins une clé au coffre)
create or replace function public._cash_configured() returns boolean
language plpgsql stable security definer set search_path = '' as $$
begin
  return exists (select 1 from public.cash_auto where function_url <> '')
     and exists (select 1 from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key') and coalesce(decrypted_secret, '') <> '');
exception when others then
  return false;
end $$;

-- Appelle la fonction de lecture. Ne lève jamais d'erreur.
create or replace function public._cash_kick() returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_url text;
begin
  select function_url into v_url from public.cash_auto;
  if coalesce(v_url, '') = '' then return false; end if;
  perform net.http_post(url := v_url, body := '{}'::jsonb, headers := '{"Content-Type": "application/json"}'::jsonb);
  return true;
exception when others then
  return false;
end $$;

-- Les paiements lus dans Zelty, rangés par sorte : le réglage du gérant d'abord, sinon ce que le nom laisse deviner.
-- cash : espèces · card : carte bancaire · meal_card : titre-restaurant par carte (terminal) ·
-- meal_paper : titre-restaurant papier · cheque : chèque · other : le reste (chèques-vacances, avoirs…).
create or replace function public._cash_kinds(p_zelty jsonb, p_kinds jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object(
    'cash',       coalesce(sum(x.amt) filter (where x.kind = 'cash'), 0),
    'card',       coalesce(sum(x.amt) filter (where x.kind = 'card'), 0),
    'meal_card',  coalesce(sum(x.amt) filter (where x.kind = 'meal_card'), 0),
    'meal_paper', coalesce(sum(x.amt) filter (where x.kind = 'meal_paper'), 0),
    'cheque',     coalesce(sum(x.amt) filter (where x.kind = 'cheque'), 0),
    'other',      coalesce(sum(x.amt) filter (where x.kind = 'other'), 0))
  from (
    select round(case when coalesce(p ->> 'amount', '') ~ '^-?\d+(\.\d+)?$' then (p ->> 'amount')::numeric else 0 end, 2) as amt,
           case when k.v in ('cash', 'card', 'meal_card', 'meal_paper', 'cheque', 'other') then k.v else 'other' end as kind
    from jsonb_array_elements(case when jsonb_typeof(p_zelty -> 'payments') = 'array' then p_zelty -> 'payments' else '[]' end) p
    cross join lateral (select coalesce(nullif(coalesce(p_kinds, '{}') ->> (p ->> 'id'), ''), nullif(p ->> 'guess', ''), 'other') as v) k
  ) x
$$;

-- Recopie dans la fermeture du jour ce qui a été lu (s'il y a une fermeture). Ne touche ni au comptage
-- des espèces, ni aux fonds de caisse, ni aux dépenses, ni à la note.
create or replace function public._cash_apply(d date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.cash_sync;
  a public.cash_auto;
  k jsonb;
begin
  select * into s from public.cash_sync where day = d;
  if not found then return; end if;
  select * into a from public.cash_auto;
  if coalesce((s.zelty ->> 'ok')::boolean, false) then
    k := public._cash_kinds(s.zelty, a.method_kinds);
    update public.cash_closings c set
        z_number    = coalesce(nullif(left(s.zelty ->> 'z_number', 40), ''), c.z_number),
        z_total     = greatest(0, round(coalesce((s.zelty ->> 'ca_ttc')::numeric, 0), 2)),
        z_tickets   = case when coalesce(s.zelty ->> 'tickets', '') ~ '^\d{1,6}$' then (s.zelty ->> 'tickets')::int else c.z_tickets end,
        -- Couverts : seulement si Zelty en compte, sinon ceux saisis par l'équipe restent.
        z_covers    = case when coalesce(s.zelty ->> 'covers', '') ~ '^[1-9]\d{0,5}$' then (s.zelty ->> 'covers')::int else c.z_covers end,
        z_cash      = greatest(0, (k ->> 'cash')::numeric),
        z_card      = greatest(0, (k ->> 'card')::numeric),
        z_meal      = greatest(0, (k ->> 'meal_card')::numeric + (k ->> 'meal_paper')::numeric),
        z_meal_card = greatest(0, (k ->> 'meal_card')::numeric),
        z_cheque    = greatest(0, (k ->> 'cheque')::numeric),
        z_other     = greatest(0, (k ->> 'other')::numeric),
        z_detail    = k || jsonb_build_object('open_orders', coalesce((s.zelty ->> 'open_orders')::int, 0),
                                              'payments', coalesce(s.zelty -> 'payments', '[]'), 'read_at', s.finished_at),
        auto_at     = now()
      where c.day = d;
  end if;
  if coalesce((s.yavin ->> 'ok')::boolean, false) then
    update public.cash_closings c set
        tpe_total  = round(coalesce((s.yavin ->> 'total')::numeric, 0)
                           - case when a.tips_in_amount then coalesce((s.yavin ->> 'gifts')::numeric, 0) else 0 end, 2),
        tips       = greatest(0, round(coalesce((s.yavin ->> 'gifts')::numeric, 0), 2)),
        tpe_detail = jsonb_build_object('count', s.yavin -> 'count', 'refunds', s.yavin -> 'refunds', 'gifts', s.yavin -> 'gifts',
                                        'by_scheme', s.yavin -> 'by_scheme', 'read_at', s.finished_at),
        auto_at    = now()
      where c.day = d;
  end if;
end $$;

-- ---------- Calculs : l'écart CB devient l'écart du terminal Yavin quand il est lu ------------
create or replace function public._closing_calc() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.cash_counted := public._cash_total(new.cash_counts);
  new.expenses_total := coalesce((select round(sum(greatest(0, coalesce((e ->> 'amount')::numeric, 0))), 2)
                                  from jsonb_array_elements(case when jsonb_typeof(new.expenses) = 'array' then new.expenses else '[]' end) e), 0);
  -- Espèces attendues = fond de départ + espèces encaissées (Z) − dépenses payées en espèces.
  new.cash_expected := case when new.float_start is not null and new.z_cash is not null
                            then new.float_start + new.z_cash - new.expenses_total end;
  new.cash_gap := new.cash_counted - new.cash_expected;
  -- 0035 : terminal Yavin contre cartes bancaires et titres-restaurant par carte encaissés dans Zelty ;
  -- sans Yavin, comme avant : ticket du terminal recopié contre CB du Z.
  new.card_gap := case when new.tpe_total is not null and new.z_card is not null
                       then new.tpe_total - new.z_card - coalesce(new.z_meal_card, 0)
                       else new.card_counted - new.z_card end;
  new.meal_gap := new.meal_counted - new.z_meal;
  new.cheque_gap := new.cheque_counted - new.z_cheque;
  -- Remise en banque : ce qui est compté, moins le fond laissé pour demain.
  new.bank_deposit := case when new.cash_counted is not null and new.float_end is not null
                           then greatest(0, new.cash_counted - new.float_end) end;
  new.updated_at := now();
  return new;
end $$;

-- ---------- La fermeture du jour : comme la 0026, avec la lecture automatique ------------------
create or replace function public.cash_closing_get(p_day date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  d    date := coalesce(p_day, public.service_day());
  c    public.cash_closings;
  s    public.cash_sync;
  a    public.cash_auto;
  prev numeric;
begin
  perform public._member();
  if d <> public.service_day() and not public.can('caisse') then
    raise exception 'Seuls le gérant et les responsables de la caisse ouvrent un autre jour.' using errcode = '42501';
  end if;
  select * into c from public.cash_closings where day = d;
  select * into s from public.cash_sync where day = d;
  select * into a from public.cash_auto;
  select float_end into prev from public.cash_closings where day < d and status = 'closed' and float_end is not null order by day desc limit 1;
  return jsonb_build_object(
    'day', d,
    'closing', case when c.id is null then null else to_jsonb(c) - 'updated_by' end,
    'previous_float', coalesce(prev, a.usual_float),
    'usual_float', a.usual_float,
    'closed_by_name', (select first_name from public.profiles where id = c.closed_by),
    'can_edit', c.id is null or c.status = 'draft' or public.can('caisse'),
    'auto', jsonb_build_object(
      'configured', public._cash_configured(),
      'status', s.status,
      'requested_at', s.requested_at,
      'finished_at', s.finished_at,
      -- Calculés par la base : l'horloge d'un iPad peut avoir quelques minutes d'écart.
      'pending', coalesce(s.status in ('queued', 'running') and s.requested_at > now() - interval '2 minutes', false),
      'age', floor(extract(epoch from now() - s.finished_at)),
      'error', coalesce(s.error, ''),
      'zelty', case when coalesce((s.zelty ->> 'ok')::boolean, false)
                    then (s.zelty - 'diag') || jsonb_build_object('kinds', public._cash_kinds(s.zelty, a.method_kinds)) end,
      'yavin', case when coalesce((s.yavin ->> 'ok')::boolean, false) then s.yavin - 'diag' end,
      'tips_in_amount', a.tips_in_amount));
end $$;

-- ---------- Demander une lecture (l'écran de fermeture, « Actualiser ») -------------------------
-- Toute l'équipe (code PIN compris) pour le jour en cours ; le gérant et l'accès « Caisse » pour un autre jour.
-- Une lecture en cours depuis moins de 2 minutes, ou faite il y a moins d'une minute, n'est pas relancée.
create or replace function public.cash_sync_request(p_day date, p_force boolean default false) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := public._member();
  d  date := coalesce(p_day, public.service_day());
  s  public.cash_sync;
begin
  if d <> public.service_day() and not public.can('caisse') then
    raise exception 'Seuls le gérant et les responsables de la caisse lisent un autre jour.' using errcode = '42501';
  end if;
  if d > public.service_day() then
    return jsonb_build_object('configured', true, 'queued', false);
  end if;
  if not public._cash_configured() then
    return jsonb_build_object('configured', false, 'queued', false);
  end if;
  select * into s from public.cash_sync where day = d for update;
  if found and ((s.status in ('queued', 'running') and s.requested_at > now() - interval '2 minutes')
                or (not coalesce(p_force, false) and s.status in ('done', 'error') and s.finished_at > now() - interval '1 minute')) then
    return jsonb_build_object('configured', true, 'queued', false, 'status', s.status);
  end if;
  insert into public.cash_sync (day, status, requested_at, tries)
    values (d, 'queued', now(), 0)
    on conflict (day) do update set status = 'queued', requested_at = now(), started_at = null, tries = 0;
  return jsonb_build_object('configured', true, 'queued', true, 'kicked', public._cash_kick());
end $$;

-- ---------- Côté fonction Edge (clé de service seulement) -------------------------------------
-- Prend les jours à lire (une lecture réclamée sans réponse depuis 3 minutes est reprise, 5 essais au plus),
-- avec les clés du coffre et la fenêtre du jour de service (heure de Paris, 5 h – 5 h, pas plus tard que maintenant).
create or replace function public.cash_sync_batch(p_limit int default 3) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v  jsonb;
  a  public.cash_auto;
  zk text;
  yk text;
begin
  update public.cash_sync set status = 'error', finished_at = now(),
      error = coalesce(nullif(error, ''), 'La lecture n''a pas abouti (5 essais).')
    where status in ('queued', 'running') and tries >= 5 and coalesce(started_at, requested_at) < now() - interval '3 minutes';
  with picked as (
    select s.day from public.cash_sync s
    where s.tries < 5 and (s.status = 'queued' or (s.status = 'running' and s.started_at < now() - interval '3 minutes'))
    order by s.requested_at limit greatest(1, least(coalesce(p_limit, 3), 7))
    for update skip locked
  ), upd as (
    update public.cash_sync s set status = 'running', started_at = now(), tries = s.tries + 1
    from picked where s.day = picked.day
    returning s.day
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'day', u.day,
      'from_local', u.day::text || ' 05:00:00',
      'until_local', to_char(least((now() at time zone 'Europe/Paris') - interval '1 minute', (u.day + 1) + time '05:00'), 'YYYY-MM-DD HH24:MI:SS'))
    order by u.day), '[]'::jsonb) into v
  from upd u;
  if jsonb_array_length(v) = 0 then
    return jsonb_build_object('jobs', v);
  end if;
  select * into a from public.cash_auto;
  select decrypted_secret into zk from vault.decrypted_secrets where name = 'zelty_api_key';
  select decrypted_secret into yk from vault.decrypted_secrets where name = 'yavin_api_key';
  return jsonb_build_object('jobs', v, 'zelty_key', nullif(btrim(coalesce(zk, '')), ''), 'yavin_key', nullif(btrim(coalesce(yk, '')), ''),
                            'serials', to_jsonb(a.yavin_serials));
end $$;

-- Ce que la fonction a lu. Une source en erreur garde sa dernière lecture réussie.
-- p = {results: [{day, zelty: {ok, …, diag}, yavin: {ok, …, diag}}], methods: [{id, name, guess}], terminals: ["…"]}
create or replace function public.cash_sync_done(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r   jsonb;
  d   date;
  zok boolean;
  yok boolean;
  err text;
begin
  for r in select * from jsonb_array_elements(case when jsonb_typeof(p -> 'results') = 'array' then p -> 'results' else '[]' end) loop
    begin
      d := (r ->> 'day')::date;
      zok := coalesce((r -> 'zelty' ->> 'ok')::boolean, false);
      yok := coalesce((r -> 'yavin' ->> 'ok')::boolean, false);
      err := concat_ws(' · ',
        case when not zok and coalesce(r -> 'zelty' ->> 'error', '') <> '' then 'Zelty : ' || left(r -> 'zelty' ->> 'error', 200) end,
        case when not yok and coalesce(r -> 'yavin' ->> 'error', '') <> '' then 'Yavin : ' || left(r -> 'yavin' ->> 'error', 200) end);
      update public.cash_sync s set
          status      = case when err = '' then 'done' else 'error' end,
          finished_at = now(),
          zelty       = case when zok then (r -> 'zelty') - 'diag' else s.zelty end,
          yavin       = case when yok then (r -> 'yavin') - 'diag' else s.yavin end,
          error       = err,
          diag        = jsonb_strip_nulls(jsonb_build_object('zelty', r -> 'zelty' -> 'diag', 'yavin', r -> 'yavin' -> 'diag'))
        where s.day = d;
      update public.cash_auto set
          zelty_ok_at = case when zok then now() else zelty_ok_at end,
          yavin_ok_at = case when yok then now() else yavin_ok_at end,
          zelty_error = case when zok then '' when coalesce(r -> 'zelty' ->> 'error', '') <> '' then left(r -> 'zelty' ->> 'error', 300) else zelty_error end,
          yavin_error = case when yok then '' when coalesce(r -> 'yavin' ->> 'error', '') <> '' then left(r -> 'yavin' ->> 'error', 300) else yavin_error end
        where id;
      perform public._cash_apply(d);
    exception when others then
      null;
    end;
  end loop;
  -- Les moyens de paiement de Zelty et les terminaux vus chez Yavin, pour le réglage.
  if jsonb_typeof(p -> 'methods') = 'array' and jsonb_array_length(p -> 'methods') > 0 then
    update public.cash_auto set zelty_methods = (
        select coalesce(jsonb_agg(jsonb_build_object('id', left(m ->> 'id', 40), 'name', left(coalesce(m ->> 'name', ''), 80),
                                                     'guess', left(coalesce(m ->> 'guess', 'other'), 20))), '[]')
        from (select m from jsonb_array_elements(p -> 'methods') m limit 60) x), updated_at = now()
      where id;
  end if;
  if jsonb_typeof(p -> 'terminals') = 'array' and jsonb_array_length(p -> 'terminals') > 0 then
    update public.cash_auto set yavin_terminals = (
        select coalesce(jsonb_agg(distinct t), '[]') from (
          select t from jsonb_array_elements(yavin_terminals) t
          union select t from jsonb_array_elements(p -> 'terminals') t where jsonb_typeof(t) = 'string' and length(t #>> '{}') <= 40) x)
      where id;
  end if;
end $$;

-- ---------- Toutes les heures : les trois jours précédents ------------------------------------
-- Relit un jour jamais lu, lu avant sa fin (5 h, plus 10 minutes), en erreur depuis 3 heures ou bloqué.
create or replace function public.cash_sync_auto() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int := 0;
begin
  if not public._cash_configured() then return 0; end if;
  insert into public.cash_sync (day, status, requested_at, tries)
    select g.d, 'queued', now(), 0
    from (select public.service_day() - i as d from generate_series(1, 3) i) g
    left join public.cash_sync s on s.day = g.d
    where s.day is null
       or (s.status = 'done' and s.finished_at < (((g.d + 1) + time '05:10') at time zone 'Europe/Paris'))
       or (s.status = 'error' and s.finished_at < now() - interval '3 hours')
       or (s.status in ('queued', 'running') and s.requested_at < now() - interval '10 minutes')
    on conflict (day) do update set status = 'queued', requested_at = now(), started_at = null, tries = 0;
  get diagnostics v_n = row_count;
  if v_n > 0 then perform public._cash_kick(); end if;
  return v_n;
exception when others then
  return 0;
end $$;

-- La tâche planifiée « nuba-caisse » rejoint les autres (bouton de la section E-mails d'Administration).
-- nuba-planning reste à 5 minutes (0033).
create or replace function public._schedule_booking_reminders() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if to_regclass('cron.job') is null then
    begin
      create extension if not exists pg_cron with schema pg_catalog;
    exception when others then
      begin
        create extension if not exists pg_cron;
      exception when others then
        null;
      end;
    end;
  end if;
  if to_regclass('cron.job') is null then return false; end if;
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-rappels-reservations', '5 * * * *', 'select public.send_booking_reminders()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-rappels-taches', '35 * * * *', 'select public.send_task_reminders()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-planning', '*/5 * * * *', 'select public.send_shift_notices()';
  execute 'select cron.schedule($1, $2, $3)' using 'nuba-caisse', '7 * * * *', 'select public.cash_sync_auto()';
  return true;
exception when others then
  return false;
end $$;

do $$ begin
  if to_regclass('cron.job') is not null then
    execute 'select cron.schedule($1, $2, $3)' using 'nuba-caisse', '7 * * * *', 'select public.cash_sync_auto()';
  end if;
exception when others then null;
end $$;

-- ---------- Réglage (Administration) ------------------------------------------------------------
-- Le gérant enregistre l'adresse de la fonction (l'appli la connaît : adresse du projet + /functions/v1/caisse).
create or replace function public.cash_auto_setup(p_function_url text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_gerant() then raise exception 'Réservé au gérant.' using errcode = '42501'; end if;
  if coalesce(p_function_url, '') !~ '^(https://[a-z0-9-]+\.supabase\.co|http://(127\.0\.0\.1|localhost)(:[0-9]+)?)/functions/v1/caisse$' then
    raise exception 'Adresse de fonction inattendue.' using errcode = '22023';
  end if;
  update public.cash_auto set function_url = p_function_url, updated_at = now() where id;
end $$;

-- État du réglage, et la lecture d'un jour (avec la forme des réponses) pour le bouton « Tester ».
create or replace function public.cash_auto_status(p_day date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  a   public.cash_auto;
  s   public.cash_sync;
  v_z boolean := false;
  v_y boolean := false;
  v_c boolean := false;
begin
  if not public.can('caisse') then raise exception 'Réservé au gérant et aux responsables de la caisse.' using errcode = '42501'; end if;
  select * into a from public.cash_auto;
  begin
    v_z := exists (select 1 from vault.decrypted_secrets where name = 'zelty_api_key' and coalesce(decrypted_secret, '') <> '');
    v_y := exists (select 1 from vault.decrypted_secrets where name = 'yavin_api_key' and coalesce(decrypted_secret, '') <> '');
  exception when others then null;
  end;
  if to_regclass('cron.job') is not null then
    execute 'select exists (select 1 from cron.job where jobname = $1)' into v_c using 'nuba-caisse';
  end if;
  if p_day is not null then select * into s from public.cash_sync where day = p_day; end if;
  return jsonb_build_object(
    'function_url', a.function_url,
    'zelty_key', v_z,
    'yavin_key', v_y,
    'configured', a.function_url <> '' and (v_z or v_y),
    'scheduled', v_c,
    'usual_float', a.usual_float,
    'tips_in_amount', a.tips_in_amount,
    'serials', to_jsonb(a.yavin_serials),
    'method_kinds', a.method_kinds,
    'methods', a.zelty_methods,
    'terminals', a.yavin_terminals,
    'zelty_ok_at', a.zelty_ok_at,
    'yavin_ok_at', a.yavin_ok_at,
    'zelty_error', a.zelty_error,
    'yavin_error', a.yavin_error,
    'recent', coalesce((select jsonb_agg(jsonb_build_object('day', r.day, 'status', r.status, 'finished_at', r.finished_at, 'error', r.error,
                                                           'ca_ttc', r.zelty -> 'ca_ttc', 'tpe', r.yavin -> 'total') order by r.day desc)
                        from (select * from public.cash_sync order by day desc limit 10) r), '[]'::jsonb),
    'day', case when s.day is null then null else jsonb_build_object(
      'day', s.day, 'status', s.status, 'requested_at', s.requested_at, 'finished_at', s.finished_at, 'error', s.error,
      'zelty', s.zelty, 'yavin', s.yavin, 'diag', s.diag,
      'kinds', case when s.zelty is not null then public._cash_kinds(s.zelty, a.method_kinds) end) end);
end $$;

-- Fond habituel, pourboires, terminaux et sorte de chaque moyen de paiement. Les fermetures des 60 derniers jours
-- sont recalculées avec le nouveau réglage.
create or replace function public.cash_auto_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_kinds jsonb;
  v_ser   text[];
  d       date;
begin
  if not public.can('caisse') then raise exception 'Réservé au gérant et aux responsables de la caisse.' using errcode = '42501'; end if;
  if jsonb_typeof(coalesce(p, '{}')) <> 'object' then raise exception 'Contenu illisible.' using errcode = 'P0001'; end if;
  select coalesce(jsonb_object_agg(k.key, k.value #>> '{}'), '{}') into v_kinds
    from jsonb_each(case when jsonb_typeof(p -> 'method_kinds') = 'object' then p -> 'method_kinds' else '{}' end) k
    where k.key ~ '^[A-Za-z0-9_-]{1,40}$' and (k.value #>> '{}') in ('cash', 'card', 'meal_card', 'meal_paper', 'cheque', 'other');
  select coalesce(array_agg(distinct btrim(t)), '{}') into v_ser
    from jsonb_array_elements_text(case when jsonb_typeof(p -> 'serials') = 'array' then p -> 'serials' else '[]' end) t
    where btrim(t) ~ '^[A-Za-z0-9_-]{3,40}$';
  update public.cash_auto set
      usual_float    = case when p ? 'usual_float' then nullif(p ->> 'usual_float', '')::numeric else usual_float end,
      tips_in_amount = coalesce((p ->> 'tips_in_amount')::boolean, tips_in_amount),
      method_kinds   = case when p ? 'method_kinds' then v_kinds else method_kinds end,
      yavin_serials  = case when p ? 'serials' then v_ser else yavin_serials end,
      updated_at     = now()
    where id;
  for d in select day from public.cash_sync where day > public.service_day() - 60 loop
    perform public._cash_apply(d);
  end loop;
  return public.cash_auto_status(null);
end $$;

-- ---------- Enregistrer la fermeture : comme la 0031, avec Zelty et Yavin ----------------------
create or replace function public.save_cash_closing(p_day date, p jsonb, p_close boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := public._member();
  d      date := coalesce(p_day, public.service_day());
  c      public.cash_closings;
  n      numeric;
  m      public.email_settings;
  v_body text;
  v_auto boolean;
  v_prev numeric;
  v_us   numeric;
begin
  if d <> public.service_day() and not public.can('caisse') then
    raise exception 'Seuls le gérant et les responsables de la caisse corrigent un autre jour.' using errcode = '42501';
  end if;
  select * into c from public.cash_closings where day = d;
  if c.status = 'closed' and not public.can('caisse') then
    raise exception 'La caisse de ce jour est déjà clôturée : demande au gérant ou à un responsable pour la corriger.' using errcode = '42501';
  end if;
  if jsonb_typeof(coalesce(p, '{}')) <> 'object' then
    raise exception 'Contenu illisible.' using errcode = 'P0001';
  end if;

  insert into public.cash_closings (day, z_number, z_total, z_covers, z_tickets, z_cash, z_card, z_meal, z_cheque, z_other,
                                    float_start, cash_counts, expenses, float_end, card_counted, meal_counted, cheque_counted, tips,
                                    note, updated_by)
    values (d, left(btrim(coalesce(p ->> 'z_number', '')), 40),
            nullif(p ->> 'z_total', '')::numeric, nullif(p ->> 'z_covers', '')::int, nullif(p ->> 'z_tickets', '')::int,
            nullif(p ->> 'z_cash', '')::numeric, nullif(p ->> 'z_card', '')::numeric, nullif(p ->> 'z_meal', '')::numeric,
            nullif(p ->> 'z_cheque', '')::numeric, nullif(p ->> 'z_other', '')::numeric,
            nullif(p ->> 'float_start', '')::numeric, coalesce(p -> 'cash_counts', '{}'),
            case when jsonb_typeof(p -> 'expenses') = 'array' then (
              select coalesce(jsonb_agg(jsonb_build_object(
                  'id', case when coalesce(e ->> 'id', '') ~ '^[A-Za-z0-9-]{6,40}$' then e ->> 'id' else substr(md5(random()::text || clock_timestamp()::text), 1, 12) end,
                  'label', left(btrim(e ->> 'label'), 80), 'amount', round((e ->> 'amount')::numeric, 2)) order by ord), '[]')
              from jsonb_array_elements(p -> 'expenses') with ordinality x(e, ord)
              where btrim(coalesce(e ->> 'label', '')) <> '' and coalesce(e ->> 'amount', '') ~ '^\d+(\.\d+)?$') else '[]' end,
            nullif(p ->> 'float_end', '')::numeric, nullif(p ->> 'card_counted', '')::numeric,
            nullif(p ->> 'meal_counted', '')::numeric, nullif(p ->> 'cheque_counted', '')::numeric, nullif(p ->> 'tips', '')::numeric,
            left(btrim(coalesce(p ->> 'note', '')), 1000), me)
    on conflict (day) do update
      set z_number = excluded.z_number, z_total = excluded.z_total, z_covers = excluded.z_covers, z_tickets = excluded.z_tickets,
          z_cash = excluded.z_cash, z_card = excluded.z_card, z_meal = excluded.z_meal, z_cheque = excluded.z_cheque, z_other = excluded.z_other,
          float_start = excluded.float_start, cash_counts = excluded.cash_counts, expenses = excluded.expenses, float_end = excluded.float_end,
          card_counted = excluded.card_counted, meal_counted = excluded.meal_counted, cheque_counted = excluded.cheque_counted,
          tips = excluded.tips, note = excluded.note, updated_by = excluded.updated_by
    returning * into c;

  -- Les factures des dépenses retirées partent avec elles ; chaque dépense dit si sa facture est jointe.
  delete from public.cash_expense_photos ph
    where ph.closing_id = c.id and not exists (select 1 from jsonb_array_elements(c.expenses) e where e ->> 'id' = ph.expense_id);
  update public.cash_closings set expenses = public._expenses_with_receipts(c.id, c.expenses) where id = c.id returning * into c;

  -- 0035 : ce qui a été lu dans Zelty et Yavin remplace le Z recopié et le total du terminal.
  begin
    perform public._cash_apply(d);
  exception when others then
    null;
  end;
  select * into c from public.cash_closings where id = c.id;
  v_auto := c.z_detail is not null;

  if coalesce(p_close, false) then
    -- Les fonds de caisse se préremplissent : celui laissé la veille, sinon le fond habituel.
    select usual_float into v_us from public.cash_auto;
    select float_end into v_prev from public.cash_closings where day < d and status = 'closed' and float_end is not null order by day desc limit 1;
    if c.float_start is null or c.float_end is null then
      update public.cash_closings set float_start = coalesce(float_start, v_prev, v_us), float_end = coalesce(float_end, v_us)
        where id = c.id returning * into c;
    end if;
    if c.z_total is null or c.z_cash is null or c.z_card is null then
      if public._cash_configured() then
        raise exception 'Les chiffres de Zelty ne sont pas encore arrivés : appuie sur « Actualiser », ou recopie le ticket Z (CA TTC, espèces et carte bancaire).' using errcode = 'P0001';
      end if;
      raise exception 'Recopie le ticket Z : CA TTC, espèces et carte bancaire.' using errcode = 'P0001';
    end if;
    if c.cash_counted is null or c.float_start is null or c.float_end is null then
      raise exception 'Compte les espèces et indique le fond de caisse de départ et celui laissé pour demain.' using errcode = 'P0001';
    end if;
    if c.card_counted is null and c.tpe_total is null and not v_auto then
      raise exception 'Indique le total du ticket de fin de journée du terminal CB.' using errcode = 'P0001';
    end if;
    if c.float_end > c.cash_counted then
      raise exception 'Le fond laissé pour demain est plus grand que les espèces comptées.' using errcode = 'P0001';
    end if;
    n := greatest(abs(coalesce(c.cash_gap, 0)), abs(coalesce(c.card_gap, 0)), abs(coalesce(c.meal_gap, 0)), abs(coalesce(c.cheque_gap, 0)));
    -- Avec Zelty, seule l'équipe compte les espèces : seul leur écart demande une explication.
    if (case when v_auto then abs(coalesce(c.cash_gap, 0)) else n end) > 2 and c.note = '' then
      raise exception 'Il y a un écart de plus de 2 € : explique-le dans la note avant de clôturer.' using errcode = 'P0001';
    end if;
    update public.cash_closings set status = 'closed', closed_by = coalesce(closed_by, me), closed_at = coalesce(closed_at, now())
      where id = c.id returning * into c;

    -- E-mail au gérant : jamais bloquant.
    begin
      select * into m from public.email_settings;
      if m.enabled and m.notify_closing and m.notify_email <> '' then
        v_body := 'Caisse fermée par ' || coalesce((select first_name from public.profiles where id = c.closed_by), 'l''équipe') || '.'
          || case when v_auto then ' Chiffres lus dans Zelty' || case when c.tpe_total is not null then ' et Yavin' else '' end || '.' else '' end
          || E'\n\nCA TTC : ' || public._eur(c.z_total)
          || coalesce(' · ' || c.z_covers || ' couverts', '')
          || case when coalesce(c.z_covers, 0) > 0 then ' · ticket moyen ' || public._eur(c.z_total / c.z_covers) else '' end
          || coalesce(' · ' || c.z_tickets || ' tickets', '')
          || E'\nEspèces ' || public._eur(c.z_cash) || ' · CB ' || public._eur(c.z_card)
          || coalesce(' · titres-restaurant ' || public._eur(nullif(c.z_meal, 0)), '') || coalesce(' · chèques ' || public._eur(nullif(c.z_cheque, 0)), '')
          || coalesce(' · autres ' || public._eur(nullif(c.z_other, 0)), '')
          || case when c.tpe_total is not null then E'\nTerminal Yavin : ' || public._eur(c.tpe_total)
                    || case when coalesce(c.tips, 0) > 0 then ' · pourboires CB ' || public._eur(c.tips) else '' end else '' end
          || E'\n\nÉcart espèces : ' || public._eur(coalesce(c.cash_gap, 0), true)
          || case when c.tpe_total is not null and c.z_card is not null then ' · écart terminal Yavin : ' else ' · écart CB : ' end
          || public._eur(coalesce(c.card_gap, 0), true)
          || E'\nRemise en banque : ' || public._eur(coalesce(c.bank_deposit, 0))
          || ' · fond laissé : ' || public._eur(c.float_end)
          || case when jsonb_array_length(c.expenses) > 0 then E'\n\nDépenses en espèces :' || (
               select string_agg(E'\n- ' || (e ->> 'label') || ' : ' || public._eur((e ->> 'amount')::numeric)
                                 || case when (e ->> 'receipt')::boolean then ' (facture jointe)' else ' (sans facture)' end, '' order by ord)
               from jsonb_array_elements(c.expenses) with ordinality x(e, ord)) else '' end
          || case when c.note <> '' then E'\n\nNote : ' || c.note else '' end
          || E'\n\n[[Voir la fermeture|' || m.app_url || '#/caisse?j=' || c.day || ']]';
        perform public._email_queue('fermeture_caisse', m.notify_email,
          case when n > 2 then 'Écart de caisse, ' else 'Caisse du ' end || public._fr_day(c.day) || ' : ' || public._eur(c.z_total) || ' TTC', v_body);
      end if;
    exception when others then
      null;
    end;
  end if;
  return public.cash_closing_get(d);
end $$;

-- ---------- Chaque jour terminé, pour l'onglet « Ventes du jour » du tableau de bord -----------------
-- Appelé par le script Google avec la clé des mercuriales. Une fermeture clôturée ou lue dans Zelty d'abord,
-- sinon la lecture Zelty du jour (une journée sans fermeture garde ses ventes). Les 120 derniers jours.
create or replace function public.closings_daily(p_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s public.merc_sync;
  a public.cash_auto;
begin
  select * into s from public.merc_sync;
  if s.key_hash is null or coalesce(p_key, '') = '' or sha256(convert_to(p_key, 'UTF8')) <> s.key_hash then
    return jsonb_build_object('ok', false, 'error', 'key');
  end if;
  select * into a from public.cash_auto;
  return jsonb_build_object('ok', true, 'days', coalesce((
    select jsonb_agg(x.j order by x.day) from (
      select c.day, jsonb_build_object('day', c.day, 'ca_ttc', c.z_total, 'card', c.z_card, 'cash', c.z_cash,
               'meal_other', coalesce(c.z_meal, 0) + coalesce(c.z_cheque, 0) + coalesce(c.z_other, 0),
               'tickets', c.z_tickets, 'covers', c.z_covers, 'tpe', c.tpe_total,
               'source', case when c.z_detail is not null then 'zelty' else 'fermeture' end) as j
      from public.cash_closings c
      where c.day < public.service_day() and c.day >= public.service_day() - 120
        and (c.status = 'closed' or c.z_detail is not null) and c.z_total is not null
      union all
      select y.day, jsonb_build_object('day', y.day, 'ca_ttc', round((y.zelty ->> 'ca_ttc')::numeric, 2),
               'card', (k ->> 'card')::numeric, 'cash', (k ->> 'cash')::numeric,
               'meal_other', (k ->> 'meal_card')::numeric + (k ->> 'meal_paper')::numeric + (k ->> 'cheque')::numeric + (k ->> 'other')::numeric,
               'tickets', (y.zelty ->> 'tickets')::int, 'covers', nullif(y.zelty ->> 'covers', '')::int,
               'tpe', (y.yavin ->> 'total')::numeric, 'source', 'zelty')
      from public.cash_sync y
      cross join lateral (select public._cash_kinds(y.zelty, a.method_kinds) as k) kk
      where y.day < public.service_day() and y.day >= public.service_day() - 120
        and coalesce((y.zelty ->> 'ok')::boolean, false)
        and not exists (select 1 from public.cash_closings c where c.day = y.day
                        and (c.status = 'closed' or c.z_detail is not null) and c.z_total is not null)
    ) x), '[]'::jsonb));
end $$;

-- ---------- Droits ------------------------------------------------------------------------
revoke all on function public._cash_configured(), public._cash_kick(), public._cash_kinds(jsonb, jsonb), public._cash_apply(date),
  public.cash_sync_request(date, boolean), public.cash_sync_batch(int), public.cash_sync_done(jsonb), public.cash_sync_auto(),
  public.cash_auto_setup(text), public.cash_auto_status(date), public.cash_auto_save(jsonb), public.closings_daily(text)
  from public, anon, authenticated;
-- La fermeture du jour se fait aussi sur l'iPad avec le code PIN (rôle anon).
grant execute on function public.cash_sync_request(date, boolean) to anon, authenticated;
grant execute on function public.cash_auto_setup(text), public.cash_auto_status(date), public.cash_auto_save(jsonb) to authenticated;
-- La fonction Edge, avec la clé de service.
grant execute on function public.cash_sync_batch(int), public.cash_sync_done(jsonb) to service_role;
-- Le script Google appelle avec la clé publique de l'appli, puis la clé de synchronisation.
grant execute on function public.closings_daily(text) to anon, authenticated;

commit;
