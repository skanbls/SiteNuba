-- Tests de la migration 0031 : la facture de chaque achat payé en espèces. Montants inventés.
\set ON_ERROR_STOP on
\set boss   '''{"sub":"00000000-0000-0000-0000-000000000001"}'''
\set theo   '''{"sub":"00000000-0000-0000-0000-000000000002"}'''
\set compta '''{"sub":"00000000-0000-0000-0000-000000000018"}'''
reset role;
reset request.headers;
insert into auth.users (id, email, email_confirmed_at) values ('00000000-0000-0000-0000-000000000018', 'factures@compta.fr', now());
insert into public.accountants (email, name) values ('factures@compta.fr', 'Cabinet factures');
update public.profiles set active = true where email = 'theo@nuba.fr';
delete from public.cash_closings where true;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'boss@nuba.fr', notify_closing = true where true;
delete from public.email_outbox where kind = 'fermeture_caisse';
create temp table t_fac as select public.service_day() as d;
grant select on t_fac to anon, authenticated;

-- 1. Théo note deux achats ; l'un sans identifiant en reçoit un
set role authenticated;
set request.jwt.claims = :theo;
do $$
declare
  r jsonb;
  e jsonb;
begin
  r := public.save_cash_closing(null, '{"expenses": [{"id": "achat-glacons", "label": "Glaçons", "amount": 8}, {"label": "Pain", "amount": 4.5}]}', false);
  e := r #> '{closing,expenses}';
  assert jsonb_array_length(e) = 2 and e #>> '{0,id}' = 'achat-glacons' and e #>> '{1,id}' ~ '^[0-9a-f]{12}$'
     and not (e #>> '{0,receipt}')::boolean and (r #>> '{closing,expenses_total}')::numeric = 12.5, 'dépenses : ' || e::text;
  -- La photo du ticket des glaçons.
  perform public.set_expense_photo(null, 'achat-glacons', 'image/jpeg', 'QUJD');
  assert public.expense_photo((select d from t_fac), 'achat-glacons') ->> 'data' = 'QUJD', 'il revoit la facture';
  r := public.cash_closing_get(null);
  assert (r #>> '{closing,expenses,0,receipt}')::boolean and not (r #>> '{closing,expenses,1,receipt}')::boolean, 'facture jointe aux glaçons seulement';
  begin perform public.set_expense_photo(null, 'pas bon !', 'image/jpeg', 'QUJD'); raise exception 'TEST: identifiant illisible accepté';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  begin perform public.set_expense_photo(null, 'achat-glacons', 'application/pdf', 'QUJD'); raise exception 'TEST: un PDF accepté';
  exception when sqlstate 'P0001' then if sqlerrm like 'TEST:%' then raise; end if; end;
  begin perform public.set_expense_photo((select d - 1 from t_fac), 'achat-glacons', 'image/jpeg', 'QUJD'); raise exception 'TEST: un autre jour';
  exception when insufficient_privilege then null; end;
  -- Un nouvel enregistrement garde la facture ; une dépense retirée emporte la sienne.
  r := public.save_cash_closing(null, jsonb_build_object('expenses', jsonb_build_array(
         jsonb_build_object('id', 'achat-glacons', 'label', 'Glaçons', 'amount', 8, 'receipt', false),
         jsonb_build_object('id', 'achat-citron', 'label', 'Citrons', 'amount', 3))), false);
  e := r #> '{closing,expenses}';
  assert (e #>> '{0,receipt}')::boolean and not (e #>> '{1,receipt}')::boolean and e #>> '{1,label}' = 'Citrons', 'la facture reste : ' || e::text;
  perform public.set_expense_photo(null, 'achat-citron', 'image/png', 'Q0lU');
  r := public.save_cash_closing(null, '{"expenses": [{"id": "achat-glacons", "label": "Glaçons", "amount": 8}]}', false);
  assert jsonb_array_length(r #> '{closing,expenses}') = 1, 'citrons retirés';
  assert public.expense_photo((select d from t_fac), 'achat-citron') is null, 'leur facture aussi';
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.cash_expense_photos) = 1, 'une seule facture en base';
end $$;

-- 2. À la clôture, le récapitulatif dit quelles dépenses ont leur facture
set role authenticated;
set request.jwt.claims = :theo;
do $$ begin
  perform public.save_cash_closing(null, '{"z_total": 300, "z_cash": 100, "z_card": 200, "float_start": 100, "cash_counts": {"10000": 1, "5000": 1, "2000": 2},
    "float_end": 100, "card_counted": 200, "note": "",
    "expenses": [{"id": "achat-glacons", "label": "Glaçons", "amount": 8}, {"id": "achat-sel01", "label": "Sel", "amount": 2}]}', true);
  begin perform public.set_expense_photo(null, 'achat-sel01', 'image/jpeg', 'QUJD'); raise exception 'TEST: facture ajoutée après la clôture';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.email_outbox where kind = 'fermeture_caisse'
          and body like '%Dépenses en espèces :%- Glaçons : 8,00 € (facture jointe)%- Sel : 2,00 € (sans facture)%') = 1,
    'récapitulatif : ' || coalesce((select body from public.email_outbox where kind = 'fermeture_caisse'), 'rien');
end $$;

-- 3. Le gérant ajoute la facture manquante ; la comptable la voit ; un inconnu non
set role authenticated;
set request.jwt.claims = :boss;
do $$ begin
  perform public.set_expense_photo((select d from t_fac), 'achat-sel01', 'image/jpeg', 'U0VM');
  assert (select (expenses #>> '{1,receipt}')::boolean from public.cash_closings where day = (select d from t_fac)), 'facture du sel jointe';
end $$;
set request.jwt.claims = :compta;
do $$ begin
  assert public.accountant_me() is not null, 'la comptable est reconnue';
  assert public.expense_photo((select d from t_fac), 'achat-sel01') ->> 'data' = 'U0VM', 'la comptable voit la facture';
  begin perform public.set_expense_photo((select d from t_fac), 'achat-sel01', 'image/jpeg', 'QUJD'); raise exception 'TEST: la comptable a changé une facture';
  exception when insufficient_privilege then null; end;
end $$;
set role anon;
set request.jwt.claims = '';
do $$ begin
  begin perform public.expense_photo((select d from t_fac), 'achat-sel01'); raise exception 'TEST: un inconnu a vu une facture';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.cash_expense_photos; raise exception 'TEST: la table est lisible';
  exception when insufficient_privilege then null; end;
end $$;

-- Remise en état
reset role;
delete from public.cash_closings where true;
delete from public.accountants where email = 'factures@compta.fr';
delete from public.email_outbox where kind = 'fermeture_caisse';
update public.email_settings set enabled = false, sender_email = '' where true;
