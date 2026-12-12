-- La migration 0035 se relance sans risque et complète une 0031 passée en partie
-- (cas vu chez le gérant : la table des factures existait, pas ses fonctions). Données inventées.
\set ON_ERROR_STOP on
reset role;
reset request.headers;
delete from public.cash_closings where true;
delete from public.cash_sync where true;

-- Ce qu'il faut garder : réglage, lecture déjà faite, dépenses (l'une sans identifiant, l'autre avec sa facture).
update public.cash_auto set usual_float = 123, method_kinds = '{"7": "cheque"}' where id;
insert into public.cash_sync (day, status, zelty) values ('2026-01-04', 'done', '{"ok": true, "ca_ttc": 99}');
insert into public.cash_closings (day, expenses) values
  ('2026-01-05', '[{"label": "Glaçons", "amount": 12.5}]'),
  ('2026-01-06', '[{"id": "abc123def", "label": "Pain", "amount": 4, "receipt": false}]');
insert into public.cash_expense_photos (closing_id, expense_id, mime, data)
  select id, 'abc123def', 'image/jpeg', 'QUJD' from public.cash_closings where day = '2026-01-06';

-- La 0031 à moitié : la table sans ses règles, sans ses fonctions.
drop function public._expenses_with_receipts(uuid, jsonb);
drop function public.set_expense_photo(date, text, text, text);
drop function public.expense_photo(date, text);
alter table public.cash_expense_photos disable row level security;
grant all on public.cash_expense_photos to anon, authenticated;

-- Relancée deux fois : la seconde ne change rien.
\ir ../migrations/0035_caisse_automatique.sql
create temp table t_relance as select day, expenses, updated_at from public.cash_closings;
\ir ../migrations/0035_caisse_automatique.sql

do $$
declare e jsonb;
begin
  assert to_regprocedure('public._expenses_with_receipts(uuid, jsonb)') is not null
     and to_regprocedure('public.set_expense_photo(date, text, text, text)') is not null
     and to_regprocedure('public.expense_photo(date, text)') is not null, 'fonctions de la 0031 recréées';
  assert (select relrowsecurity from pg_class where oid = 'public.cash_expense_photos'::regclass), 'règles RLS remises';
  assert not has_table_privilege('anon', 'public.cash_expense_photos', 'select')
     and not has_table_privilege('authenticated', 'public.cash_expense_photos', 'insert'), 'aucun accès direct à la table';
  assert has_function_privilege('anon', 'public.set_expense_photo(date, text, text, text)', 'execute')
     and not has_function_privilege('anon', 'public._expenses_with_receipts(uuid, jsonb)', 'execute'), 'droits des fonctions';

  select expenses -> 0 into e from public.cash_closings where day = '2026-01-05';
  assert e ->> 'id' ~ '^[0-9a-f]{12}$' and e ->> 'receipt' = 'false' and e ->> 'label' = 'Glaçons', 'identifiant donné : ' || e::text;
  select expenses -> 0 into e from public.cash_closings where day = '2026-01-06';
  assert e ->> 'id' = 'abc123def' and e ->> 'receipt' = 'true', 'facture retrouvée : ' || e::text;
  assert not exists (select 1 from public.cash_closings c join t_relance t using (day)
                     where c.expenses is distinct from t.expenses or c.updated_at <> t.updated_at), 'la seconde fois ne touche à rien';

  assert (select count(*) from public.cash_auto) = 1, 'un seul réglage';
  assert (select usual_float = 123 and method_kinds = '{"7": "cheque"}' from public.cash_auto), 'réglage gardé';
  assert (select zelty ->> 'ca_ttc' = '99' from public.cash_sync where day = '2026-01-04'), 'lecture gardée';
  assert exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cash_closings' and column_name = 'tpe_total'), 'colonnes là';
end $$;

-- Remise en état
drop table t_relance;
delete from public.cash_closings where true;
delete from public.cash_sync where true;
update public.cash_auto set usual_float = null, method_kinds = '{}' where id;
