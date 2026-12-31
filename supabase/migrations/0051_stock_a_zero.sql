-- Nuba Gestion · 0051 : repartir de zéro avant l'inventaire complet.
-- À exécuter après la 0050. Se relance sans risque : elle ne fait qu'ajouter le bouton, rien n'est effacé en la collant.
--
-- Demande du gérant : « L'inventaire va être fait de 0. On peut supprimer toutes les livraisons reçues et partir sur la base
-- d'aujourd'hui. La nouvelle base qu'on va remplir aujourd'hui servira pour la gestion du stock au propre. »
--
-- stock_reset('ZERO'), gérant seulement (bouton « Repartir de zéro » dans Stocks) :
-- - supprime toutes les réceptions (bons de livraison et factures, avec leurs lignes et leurs photos) et les réparations ;
-- - les factures du dossier déjà lues restent connues (le script Google ne les renvoie pas) et passent « avant l'inventaire » ;
--   les factures datées du jour de la remise à zéro ou d'avant ne comptent plus (le compte les couvre) ;
-- - efface l'historique des mouvements de stock et des sorties (Mijote, prestations) ; les sorties repartent du jour même ;
-- - met chaque produit à 0 : l'inventaire remplit le stock, un produit pas compté reste à 0. Un produit déjà compté
--   aujourd'hui (jour de service) garde sa quantité et son compte : appuyer après avoir commencé ne perd rien.
-- Les produits, leurs réglages (seuil, contenant, colis, dernier prix), les commandes fournisseurs et les produits retenus
-- par fournisseur (delivery_aliases) restent.

begin;

do $$
begin
  if to_regprocedure('public._counted_since(uuid, timestamp with time zone)') is null then
    raise exception 'Il manque la mise à jour 0050 (inventaire sans doublon). Exécute-la d''abord, puis relance celle-ci (0051).';
  end if;
end $$;

alter table public.stock_settings add column if not exists reset_at timestamptz;
alter table public.stock_settings add column if not exists reset_by uuid references public.profiles (id) on delete set null;

create or replace function public.stock_reset(p_confirm text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_day   date := public.service_day();
  n_bons  int;
  n_bills int;
  n_moves int;
  n_prod  int;
  v_kept  uuid[];
begin
  if not public.is_gerant() then
    raise exception 'Seul le gérant remet le stock à zéro.' using errcode = '42501';
  end if;
  if coalesce(p_confirm, '') <> 'ZERO' then
    raise exception 'Écris ZERO pour confirmer.' using errcode = 'P0001';
  end if;
  perform pg_advisory_xact_lock(hashtext('nuba-stock-out'));
  select count(*) filter (where doc_kind <> 'facture'), count(*) filter (where doc_kind = 'facture') into n_bons, n_bills from public.deliveries;
  select count(*) into n_moves from public.stock_moves;
  -- Déjà comptés aujourd'hui : ils gardent leur compte (et leur ligne « Inventaire » du jour).
  select coalesce(array_agg(distinct m.product_id), '{}') into v_kept from public.stock_moves m
    where m.reason = 'inventaire' and ((coalesce(m.counted_at, m.done_at) at time zone 'Europe/Paris') - interval '5 hours')::date >= v_day;
  select count(*) into n_prod from public.products p where p.quantity <> 0 and not (p.id = any (v_kept));

  -- Les factures du dossier restent connues : le script Google ne les renvoie pas, elles ne rentrent pas une deuxième fois.
  update public.invoice_files set status = 'old', delivery_id = null,
      note = 'Lue avant l''inventaire du ' || to_char(v_day, 'DD/MM/YYYY') || ' (stock remis à zéro) : pas en stock.'
    where status = 'goods' or delivery_id is not null;
  update public.invoice_settings set start_on = greatest(start_on, v_day + 1) where id;

  delete from public.stock_repairs where true;
  delete from public.deliveries where true;
  delete from public.stock_out where true;
  delete from public.stock_moves m
    where not (m.reason = 'inventaire' and m.product_id = any (v_kept)
               and ((coalesce(m.counted_at, m.done_at) at time zone 'Europe/Paris') - interval '5 hours')::date >= v_day);
  update public.products set quantity = 0, counted_at = null
    where (quantity <> 0 or counted_at is not null) and not (id = any (v_kept));
  update public.stock_settings set out_from = v_day, reset_at = now(), reset_by = public.my_profile_id() where id;

  return jsonb_build_object('bons', n_bons, 'factures', n_bills, 'mouvements', n_moves, 'produits', n_prod, 'gardes', cardinality(v_kept), 'day', v_day);
end $$;

revoke all on function public.stock_reset(text) from public, anon;
grant execute on function public.stock_reset(text) to authenticated;

commit;
