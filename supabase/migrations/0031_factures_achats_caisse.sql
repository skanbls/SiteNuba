-- =====================================================================
-- Nuba Gestion · migration 0031 · fermeture de caisse : la facture de chaque achat payé en espèces
--
-- À exécuter une seule fois dans Supabase, après la 0030 :
--   SQL Editor > New query > coller tout ce fichier > Run.
-- Supabase doit répondre « Success. No rows returned ».
-- Tout passe ou rien ne passe : en cas d'erreur, la base reste comme avant.
--
-- Quand l'équipe achète quelque chose avec l'argent de la caisse (glaçons, pain, citrons…), elle note la dépense
-- à la fermeture et peut maintenant prendre en photo la facture ou le ticket. La photo est rangée avec la
-- fermeture (en base, pour marcher sur l'iPad avec le code PIN), reliée à sa dépense. Le gérant, l'accès
-- « Caisse » et la comptable la retrouvent dans l'historique ; le récapitulatif envoyé au gérant dit, pour
-- chaque dépense, si sa facture est jointe.
-- =====================================================================
begin;

do $$ begin
  if to_regprocedure('public.save_cash_closing(date, jsonb, boolean)') is null or to_regprocedure('public.closing_photo(date)') is null then
    raise exception 'Il manque la mise à jour 0026 (fermeture de caisse). Exécute-la d''abord, puis relance celle-ci (0031).';
  end if;
end $$;

-- Une photo par dépense : le ticket ou la facture.
create table public.cash_expense_photos (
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
create function public._expenses_with_receipts(p_closing uuid, p_expenses jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(e || jsonb_build_object('receipt', exists (
      select 1 from public.cash_expense_photos ph where ph.closing_id = p_closing and ph.expense_id = e ->> 'id')) order by ord), '[]')
  from jsonb_array_elements(case when jsonb_typeof(p_expenses) = 'array' then p_expenses else '[]' end) with ordinality x(e, ord)
$$;

-- Les anciennes dépenses reçoivent un identifiant, pour pouvoir y joindre une facture.
update public.cash_closings c set expenses = (
    select coalesce(jsonb_agg(case when coalesce(e ->> 'id', '') = '' then e || jsonb_build_object('id', substr(md5(c.id::text || ord::text), 1, 12)) else e end
                              || jsonb_build_object('receipt', false) order by ord), '[]')
    from jsonb_array_elements(c.expenses) with ordinality x(e, ord))
  where jsonb_typeof(c.expenses) = 'array' and jsonb_array_length(c.expenses) > 0;

-- ---------- Enregistrer la fermeture : comme la 0026, en gardant l'identifiant de chaque dépense ----------
create or replace function public.save_cash_closing(p_day date, p jsonb, p_close boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := public._member();
  d   date := coalesce(p_day, public.service_day());
  c   public.cash_closings;
  n   numeric;
  m   public.email_settings;
  v_body text;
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
            -- 0031 : chaque dépense garde son identifiant, auquel s'attache la photo de sa facture.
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

  if coalesce(p_close, false) then
    if c.z_total is null or c.z_cash is null or c.z_card is null then
      raise exception 'Recopie le ticket Z : CA TTC, espèces et carte bancaire.' using errcode = 'P0001';
    end if;
    if c.cash_counted is null or c.float_start is null or c.float_end is null then
      raise exception 'Compte les espèces et indique le fond de caisse de départ et celui laissé pour demain.' using errcode = 'P0001';
    end if;
    if c.card_counted is null then
      raise exception 'Indique le total du ticket de fin de journée du terminal CB.' using errcode = 'P0001';
    end if;
    if c.float_end > c.cash_counted then
      raise exception 'Le fond laissé pour demain est plus grand que les espèces comptées.' using errcode = 'P0001';
    end if;
    n := greatest(abs(coalesce(c.cash_gap, 0)), abs(coalesce(c.card_gap, 0)), abs(coalesce(c.meal_gap, 0)), abs(coalesce(c.cheque_gap, 0)));
    if n > 2 and c.note = '' then
      raise exception 'Il y a un écart de plus de 2 € : explique-le dans la note avant de clôturer.' using errcode = 'P0001';
    end if;
    update public.cash_closings set status = 'closed', closed_by = coalesce(closed_by, me), closed_at = coalesce(closed_at, now())
      where id = c.id returning * into c;

    -- E-mail au gérant : jamais bloquant.
    begin
      select * into m from public.email_settings;
      if m.enabled and m.notify_closing and m.notify_email <> '' then
        v_body := 'Caisse fermée par ' || coalesce((select first_name from public.profiles where id = c.closed_by), 'l''équipe') || '.'
          || E'\n\nCA TTC : ' || public._eur(c.z_total)
          || coalesce(' · ' || c.z_covers || ' couverts', '')
          || case when coalesce(c.z_covers, 0) > 0 then ' · ticket moyen ' || public._eur(c.z_total / c.z_covers) else '' end
          || E'\nEspèces ' || public._eur(c.z_cash) || ' · CB ' || public._eur(c.z_card)
          || coalesce(' · titres-restaurant ' || public._eur(c.z_meal), '') || coalesce(' · chèques ' || public._eur(c.z_cheque), '')
          || E'\n\nÉcart espèces : ' || public._eur(coalesce(c.cash_gap, 0), true)
          || ' · écart CB : ' || public._eur(coalesce(c.card_gap, 0), true)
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

-- ---------- Photo de la facture d'une dépense ------------------------------------------------
-- Comme la photo du Z : l'équipe pour la caisse du jour, tant qu'elle n'est pas clôturée ; le gérant et l'accès
-- « Caisse » tous les jours. p_data vide : la photo est retirée.
create function public.set_expense_photo(p_day date, p_expense text, p_mime text, p_data text) returns void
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

-- La facture d'une dépense : mêmes règles que la photo du Z (l'équipe pour le jour même ; le gérant,
-- l'accès « Caisse » et la comptable pour tous les jours).
create function public.expense_photo(p_day date, p_expense text) returns jsonb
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

commit;
