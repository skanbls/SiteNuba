-- 0053 : les ventes depuis l'inventaire, même lues avant la nouvelle fonction « caisse »
--
-- Le gérant : « L'inventaire a été fait le 31 décembre. Les offerts sont tous tapés dans Zelty. En principe il y a toutes
-- les données concernant les ventes Zelty et l'inventaire est à jour depuis le 31 décembre. »
--
-- Un jour déjà lu par l'ancienne fonction « caisse » (sans les articles : cash_sync.items vide) n'était plus relu après sa
-- fin : ses ventes ne sortaient jamais du stock. cash_sync_auto relit maintenant, une fois, chaque jour fini depuis
-- stock_settings.out_from (le jour de la remise à zéro), sept jours au plus, lu sans les articles, dès que la fonction
-- « caisse-3 » a rendu des articles pour un jour (un jour relu avec elle a toujours un nombre d'articles, même 0).
-- sales_overview rend aussi `unread` : ces jours en attente, pour l'écran Stocks.

begin;

do $$
begin
  if to_regprocedure('public.sales_overview(integer)') is null then
    raise exception 'Colle d''abord la migration 0052 (ventes Zelty en stock).';
  end if;
end $$;

create or replace function public.cash_sync_auto() returns int
language plpgsql security definer set search_path = '' as $$
declare
  v_n     int := 0;
  v_from  date;
  v_items boolean;
begin
  if not public._cash_configured() then return 0; end if;
  v_items := exists (select 1 from public.cash_sync where items is not null);
  select out_from into v_from from public.stock_settings where id;
  insert into public.cash_sync (day, status, requested_at, tries)
    select g.d, 'queued', now() - make_interval(secs => g.i), 0
    from (select public.service_day() - i as d, i from generate_series(0, 7) i) g
    left join public.cash_sync s on s.day = g.d
    where (g.i <= 3 and (
              s.day is null
           or (g.i > 0 and s.status = 'done' and s.finished_at < (((g.d + 1) + time '05:10') at time zone 'Europe/Paris'))
           or (g.i > 0 and s.status = 'error' and s.finished_at < now() - interval '3 hours')
           or (g.i = 0 and s.status in ('done', 'error') and s.finished_at < now() - interval '45 minutes')))
       or (s.status in ('queued', 'running') and s.requested_at < now() - interval '10 minutes')
       -- 0053 : lu avant la fonction qui rend les articles : relu une fois pour ses ventes.
       or (v_items and g.i > 0 and v_from is not null and g.d >= v_from
           and s.status = 'done' and s.items is null and s.finished_at < now() - interval '1 hour')
    order by g.d
    on conflict (day) do update set status = 'queued', requested_at = excluded.requested_at, started_at = null, tries = 0;
  get diagnostics v_n = row_count;
  if v_n > 0 then perform public._cash_kick(); end if;
  return v_n;
exception when others then
  return 0;
end $$;

create or replace function public.sales_overview(p_days int default 7) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 7), 1), 31);
  v_from date := public.service_day() - v_days;
begin
  if public.my_profile_id() is null then
    raise exception 'Connecte-toi d''abord.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'seen', exists (select 1 from public.cash_sync where items is not null) or exists (select 1 from public.sale_lines),
    'last_read', (select max(finished_at) from public.cash_sync where items is not null),
    'from', v_from,
    'days', coalesce((select jsonb_agg(jsonb_build_object('day', d.day, 'qty', d.qty) order by d.day desc)
                      from (select l.day, sum(l.qty) as qty from public.sale_lines l where l.day >= v_from group by l.day) d), '[]'),
    -- 0053 : les jours depuis la remise à zéro lus sans les articles (relus tout seuls par cash_sync_auto).
    'unread', coalesce((
      select jsonb_agg(s.day order by s.day) from public.cash_sync s
      where s.day >= greatest((select ss.out_from from public.stock_settings ss where ss.id), public.service_day() - 7)
        and s.day < public.service_day() and s.status = 'done' and s.items is null), '[]'),
    'articles', coalesce((
      select jsonb_agg(jsonb_build_object(
          'key', a.key, 'name', a.name, 'kind', a.kind, 'qty', s.qty, 'last_day', a.last_day,
          'menu_kind', a.menu_kind, 'menu_name', a.menu_name, 'product_id', a.product_id, 'per_sale', a.per_sale,
          'ignored', a.ignored, 'auto', a.auto,
          'state', case when a.ignored then 'ignore' when a.product_id is not null then 'produit'
                        when a.menu_name is not null then 'fiche' else 'a_relier' end,
          'problems', coalesce((select jsonb_agg(distinct u.problem) from public._sale_needs(a.key) u
                                where u.problem is not null and u.state not in ('a_relier', 'sans_produit')), '[]'))
        order by (a.menu_name is null and a.product_id is null and not a.ignored) desc, s.qty desc, a.name)
      from public.sale_articles a
      join (select l.article_key, sum(l.qty) as qty from public.sale_lines l where l.day >= v_from group by l.article_key) s
        on s.article_key = a.key), '[]'),
    -- Les ingrédients des fiches vendues sans produit du stock : à relier comme pour Mijote et les prestations.
    'unlinked', coalesce((
      select jsonb_agg(jsonb_build_object('ingredient', x.ingredient, 'unit', x.unit, 'labels', x.labels) order by x.ingredient)
      from (
        select min(g.ingredient) as ingredient, g.unit, jsonb_agg(distinct a.name) as labels
        from public.sale_articles a
        join (select distinct l.article_key from public.sale_lines l where l.day >= v_from) s on s.article_key = a.key
        cross join lateral public._needs_carte(a.menu_kind, a.menu_name, 1) g
        cross join lateral public._stock_match(g.ingredient, g.unit, g.qty) m
        where a.menu_name is not null and a.product_id is null and not a.ignored
          and g.problem is null and g.ingredient is not null and g.qty is not null and m.state = 'sans_produit'
        group by public._prod_key(g.ingredient), g.unit) x), '[]'),
    'moved', (select count(*) from public.stock_moves m where m.reason = 'vente' and m.done_at >= now() - make_interval(days => v_days)));
end $$;

revoke all on function public.cash_sync_auto() from public, anon, authenticated;
revoke all on function public.sales_overview(int) from public;
grant execute on function public.sales_overview(int) to anon, authenticated;

commit;
