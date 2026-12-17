import { useCallback, useMemo, useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { Icon } from '../components/Icon';
import { Chips, Field, Layout, Loading, Section, Sheet, Spinner, useToast } from '../components/ui';
import { ProductPicker, type Picked } from '../components/ProductPicker';
import { useMercProducts, useOrders, useProducts, useRefresh, useStockLinks, useStockMoves, useStockOutlook, useSuppliers, useTeam } from '../lib/data';
import { frError, supabase } from '../lib/supabase';
import type { Product, Supplier } from '../lib/types';
import { packText, plural, type MercProduct } from '../lib/deliveries';
import { useCan } from '../lib/rights';
import { BASE_LABEL, baseOf, fmtBase, fmtStock, forecast, MOVE_LABEL, needsById, needsEquivalence, type Base, type OutlookProduct } from '../lib/stockOut';
import { fmtDateShort, fmtTime } from '../lib/time';

const CATEGORIES = ['Bar', 'Cave', 'Cuisine', 'Consommables'];
export const qty = (v: number) => v.toLocaleString('fr-FR', { maximumFractionDigits: 2 });
const euro = (v: number) => v.toLocaleString('fr-FR', { style: 'currency', currency: 'EUR', maximumFractionDigits: 0 });
const num = (s: string) => Number(s.replace(',', '.'));

/** Stocks : quantités, seuils d'alerte, inventaire. */
export default function Stocks() {
  const can = useCan();
  const editor = can('stocks');
  const toast = useToast();
  const refresh = useRefresh();
  const products = useProducts();
  const suppliers = useSuppliers();
  const orders = useOrders();
  const [cat, setCat] = useState('Tous');
  const [search, setSearch] = useState('');
  const [counting, setCounting] = useState(false);
  const [counts, setCounts] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState('');
  const [edit, setEdit] = useState<Product | 'new' | null>(null);
  const closeEdit = useCallback(() => setEdit(null), []);
  // Ce qui va sortir (commandes Mijote, prestations) : 0040.
  const outlook = useStockOutlook(7);
  const out = outlook.data ?? null;
  const needs = useMemo(() => needsById(out ?? undefined), [out]);
  const links = useStockLinks(editor && !!out);
  const [moves, setMoves] = useState<Product | null>(null);
  const [linkOf, setLinkOf] = useState<{ ingredient: string; unit: string } | null>(null);
  const closeMoves = useCallback(() => setMoves(null), []);
  const closeLink = useCallback(() => setLinkOf(null), []);
  // Ajouter un produit : on le choisit dans la mercuriale Nuba (toute l'équipe, à l'inventaire par exemple).
  const merc = useMercProducts();
  const [adding, setAdding] = useState(false);
  const mercReady = (merc.data ?? []).length > 0;

  async function addFromMerc(p: Picked) {
    setAdding(false);
    if (!p.merc_key) return;
    const { error } = await supabase.rpc('stock_add_from_merc', { p_keys: [p.merc_key] });
    if (error) return toast(frError(error), 'bad');
    await refresh('products', 'tasks');
    setSearch(p.name);
    setCat('Tous');
    toast(`${p.name} est suivi en stock${counting ? ' : saisis sa quantité' : ''}`);
  }

  const all = products.data ?? [];
  const active = all.filter((p) => p.active);
  const supplierName = useMemo(() => new Map((suppliers.data ?? []).map((s) => [s.id, s.name])), [suppliers.data]);
  const onOrder = useMemo(() => {
    const ids = new Set<string>();
    for (const o of orders.data ?? []) if (o.status === 'draft' || o.status === 'sent') for (const l of o.order_lines) ids.add(l.product_id);
    return ids;
  }, [orders.data]);
  const low = active.filter((p) => p.threshold > 0 && p.quantity < p.threshold);
  const needOf = (p: Product) => needs.get(p.id)?.qty ?? 0;
  // À commander : sous le seuil, ou bientôt (ce qui va sortir d'ici la fin de la période).
  const toOrder = active.filter((p) => forecast(p, needOf(p)).low && !onOrder.has(p.id));
  const until = out ? fmtDateShort(out.to) : '';
  const cats = ['Tous', ...Array.from(new Set(active.map((p) => p.category))).sort((a, b) => a.localeCompare(b, 'fr'))];
  const needle = search.trim().toLowerCase();
  const shown = (editor ? all : active)
    .filter((p) => cat === 'Tous' || p.category === cat)
    .filter((p) => !needle || p.name.toLowerCase().includes(needle));
  const changed = Object.entries(counts).filter(([id, v]) => {
    const p = all.find((x) => x.id === id);
    return p && v.trim() !== '' && !Number.isNaN(num(v)) && num(v) >= 0 && num(v) !== p.quantity;
  });

  async function adjust(p: Product, delta: number) {
    setBusy(p.id);
    const { error } = await supabase.rpc('adjust_stock', { p_product: p.id, p_delta: delta });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    await refresh('products', 'tasks');
  }

  async function saveCount() {
    setBusy('count');
    const { data, error } = await supabase.rpc('count_stock', { p_counts: changed.map(([id, v]) => ({ id, quantity: num(v) })) });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    await refresh('products', 'tasks');
    setCounts({});
    setCounting(false);
    const n = data as number;
    toast(n === 0 ? 'Aucune quantité à changer' : `Inventaire enregistré : ${n} quantité${n > 1 ? 's' : ''} mise${n > 1 ? 's' : ''} à jour`);
  }

  return (
    <Layout title="Stocks" right={(editor || mercReady) && <button type="button" className="btn sm pri" onClick={() => (mercReady ? setAdding(true) : setEdit('new'))}><Icon name="plus" size={16} />Produit</button>}>
      {products.isLoading ? <Loading /> : products.error ? <div className="list"><p className="empty err">{frError(products.error)}</p></div> : (
        <>
          <div className="stats">
            <div className="stat"><div className="v">{active.length}</div><div className="k">produits suivis</div></div>
            <div className="stat"><div className="v">{low.length}</div><div className="k">sous le seuil</div></div>
            {editor
              ? <div className="stat"><div className="v">{euro(active.reduce((t, p) => t + p.quantity * p.unit_price, 0))}</div><div className="k">valeur du stock</div></div>
              : <div className="stat"><div className="v">{active.filter((p) => onOrder.has(p.id)).length}</div><div className="k">en commande</div></div>}
          </div>

          {toOrder.length > 0 && !counting && (
            <Link className="btn pri block" to="/commandes"><Icon name="truck" />Préparer les commandes ({toOrder.length} à commander)</Link>
          )}

          <section className="sec">
            <div className="acts">
              <input className="in" id="stock-search" style={{ flex: '2 1 180px' }} type="search" placeholder="Chercher un produit" aria-label="Chercher un produit" value={search} onChange={(e) => setSearch(e.target.value)} />
              {!counting && active.length > 0 && <button type="button" className="btn" onClick={() => { setCounts({}); setCounting(true); }}>Faire l'inventaire</button>}
            </div>
            {cats.length > 2 && <Chips value={cat} options={cats.map((c) => [c, c] as [string, string])} onChange={setCat} label="Catégorie" />}
            {counting && <p className="note">Saisis la quantité comptée pour chaque produit, puis enregistre. Les lignes laissées vides ne changent pas.{mercReady ? ' Un produit manque ? Touche « Produit » et choisis-le dans la mercuriale.' : ''}</p>}

            <div className="list">
              {shown.length === 0 && <p className="empty">{all.length === 0 ? (editor ? 'Aucun produit pour l\'instant. Ajoute le premier avec le bouton « Produit ».' : 'Aucun produit pour l\'instant : le gérant doit créer le catalogue.') : 'Aucun produit ne correspond.'}</p>}
              {shown.map((p) => {
                const need = needOf(p);
                const state: [string, string] | null = !p.active ? ['', 'Retiré'] : p.threshold > 0 && p.quantity === 0 ? ['bad', 'Rupture'] : p.threshold > 0 && p.quantity < p.threshold ? ['warn', 'Bas'] : forecast(p, need).low ? ['warn', 'Bientôt bas'] : null;
                return (
                  <div className="row wrap" key={p.id} data-product={p.name}>
                    <div className="grow">
                      <span className="t">
                        {p.name}{' '}
                        {state && <span className={`pill ${state[0]}`}>{state[1]}</span>}{' '}
                        {p.active && onOrder.has(p.id) && <span className="pill info">Commandé</span>}{' '}
                        {editor && mercReady && p.active && !p.merc_key && <span className="pill warn" data-hors-mercuriale>Hors mercuriale</span>}
                      </span>
                      <span className="sub">{[p.unit, p.pack_size ? packText(p.pack_size, p.pack_name, p.unit) : '', p.threshold > 0 ? `seuil ${qty(p.threshold)}` : 'sans seuil', p.supplier_id ? supplierName.get(p.supplier_id) : 'sans fournisseur'].filter(Boolean).join(' · ')}</span>
                      {p.active && need > 0 && <span className="sub" data-need={p.name}>{fmtStock(need, p.unit)} à sortir d'ici le {until}</span>}
                    </div>
                    <div className="end">
                      {!p.active ? null : counting ? (
                        <input className="in qty num" inputMode="decimal" aria-label={`Quantité comptée de ${p.name}`} placeholder={qty(p.quantity)} value={counts[p.id] ?? ''}
                          onChange={(e) => setCounts((s) => ({ ...s, [p.id]: e.target.value }))} />
                      ) : (
                        <div className="step">
                          <button type="button" disabled={busy === p.id || p.quantity <= 0} onClick={() => void adjust(p, -1)} aria-label={`Retirer 1 ${p.name}`}><Icon name="minus" size={16} /></button>
                          <span className="qty" style={{ display: 'grid', placeItems: 'center', height: 40, padding: '0 8px' }} aria-label={`Quantité de ${p.name}`}>{qty(p.quantity)}</span>
                          <button type="button" disabled={busy === p.id} onClick={() => void adjust(p, 1)} aria-label={`Ajouter 1 ${p.name}`}><Icon name="plus" size={16} /></button>
                        </div>
                      )}
                      {!counting && <button type="button" className="btn sm" onClick={() => setMoves(p)} aria-label={`Mouvements de ${p.name}`}><Icon name="list" size={16} /></button>}
                      {editor && !counting && <button type="button" className="btn sm" onClick={() => setEdit(p)} aria-label={`Modifier ${p.name}`}><Icon name="cog" size={16} /></button>}
                    </div>
                  </div>
                );
              })}
            </div>

            {counting && (
              <div className="acts">
                <button type="button" className="btn" disabled={busy === 'count'} onClick={() => { setCounting(false); setCounts({}); }}>Annuler</button>
                <button type="button" className="btn pri" disabled={busy === 'count' || changed.length === 0} onClick={() => void saveCount()}>
                  {busy === 'count' ? <Spinner /> : `Enregistrer l'inventaire (${changed.length})`}
                </button>
              </div>
            )}
            {!counting && <p className="note">Les boutons − et + ajustent le stock au fil du service. « Faire l'inventaire » sert au comptage complet. Chaque changement est enregistré avec son auteur : touche <Icon name="list" size={14} /> pour voir les mouvements d'un produit.</p>}
          </section>

          {out && !counting && (
            <OutSection out={out} until={until} editor={editor} products={all} links={links.data ?? []} onLink={setLinkOf} />
          )}
        </>
      )}
      {moves && <MovesSheet product={moves} need={needs.get(moves.id)} until={until} onClose={closeMoves} />}
      {linkOf && <LinkFlow ingredient={linkOf.ingredient} unit={linkOf.unit} products={all} merc={merc.data ?? []} onClose={closeLink} />}
      {edit && <ProductSheet product={edit} suppliers={(suppliers.data ?? []).filter((s) => s.active)} categories={Array.from(new Set([...CATEGORIES, ...all.map((p) => p.category)]))} merc={merc.data ?? []} products={all} onClose={closeEdit} />}
      {adding && (
        <ProductPicker title="Ajouter un produit de la mercuriale" products={all} merc={merc.data ?? []} mercOnly onPick={(p) => void addFromMerc(p)} onClose={() => setAdding(false)}
          extra={editor ? <button type="button" className="btn block" onClick={() => { setAdding(false); setEdit('new'); }}>Produit hors mercuriale (consommables…)</button> : undefined} />
      )}
    </Layout>
  );
}

/* ---------- Créer ou modifier un produit (gérant) ---------- */
function ProductSheet({ product, suppliers, categories, merc, products, onClose }: { product: Product | 'new'; suppliers: Supplier[]; categories: string[]; merc: MercProduct[]; products: Product[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const old = product === 'new' ? null : product;
  const [name, setName] = useState(old?.name ?? '');
  const [category, setCategory] = useState(old?.category ?? 'Bar');
  const [unit, setUnit] = useState(old?.unit ?? '');
  const [threshold, setThreshold] = useState(old ? qty(old.threshold) : '');
  const [target, setTarget] = useState(old?.target != null ? qty(old.target) : '');
  const [price, setPrice] = useState(old ? String(old.unit_price).replace('.', ',') : '');
  const [supplier, setSupplier] = useState(old?.supplier_id ?? '');
  // 0043 : le contenu d'un colis, retenu à la réception des livraisons (« 1 paquet = 4 pièces »).
  const [packName, setPackName] = useState(old?.pack_name ?? '');
  const [packSize, setPackSize] = useState(old?.pack_size ? qty(old.pack_size) : '');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [linking, setLinking] = useState(false);
  const linked = old?.merc_key ? merc.find((m) => m.key === old.merc_key) : undefined;
  // Relié à la mercuriale : ces champs la suivent ; seuls le seuil et la quantité voulue se règlent ici.
  const fromMerc = !!old?.merc_key;

  async function run(op: () => PromiseLike<{ error: { message: string } | null }>, done: string) {
    setBusy(true);
    setErr('');
    const { error } = await op();
    setBusy(false);
    if (error) return setErr(frError(error));
    await refresh('products', 'tasks');
    toast(done);
    onClose();
  }

  function save(e: FormEvent) {
    e.preventDefault();
    const th = threshold.trim() === '' ? 0 : num(threshold);
    const tg = target.trim() === '' ? null : num(target);
    const pr = price.trim() === '' ? 0 : num(price);
    if ([th, tg ?? 0, pr].some((v) => Number.isNaN(v) || v < 0)) return setErr('Vérifie les nombres saisis.');
    if (tg !== null && tg < th) return setErr('La quantité voulue doit être au moins égale au seuil.');
    const ps = packSize.trim() === '' ? null : num(packSize);
    if (ps !== null && (Number.isNaN(ps) || ps <= 0)) return setErr('Vérifie le contenu du colis.');
    const packChanged = !!old && (ps !== (old.pack_size ?? null) || (ps !== null && packName.trim().toLowerCase() !== (old.pack_name ?? '')));
    const row = { name: name.trim(), category: category.trim() || 'Bar', unit: unit.trim(), threshold: th, target: tg, unit_price: pr, supplier_id: supplier || null };
    void (old
      ? run(async () => {
        if (packChanged) {
          const r = await supabase.rpc('set_product_pack', { p_product: old.id, p_size: ps, p_name: packName });
          if (r.error) return r;
        }
        return supabase.from('products').update(row).eq('id', old.id);
      }, 'Produit enregistré')
      : run(() => supabase.from('products').insert(row), 'Produit ajouté'));
  }

  return (
    <Sheet title={old ? old.name : 'Ajouter un produit'} onClose={onClose}>
      <form className="form" onSubmit={save}>
        {old && merc.length > 0 && (old.merc_key ? (
          <p className="note" data-testid="prod-merc">
            <span className="pill ok">Mercuriale Nuba</span> Relié à « {linked?.name ?? old.merc_key} » : nom, catégorie, unité, prix et fournisseur suivent la mercuriale.{' '}
            <button type="button" className="link" disabled={busy} onClick={() => void run(() => supabase.rpc('link_product_merc', { p_product: old.id, p_key: '' }), 'Produit délié de la mercuriale')}>Délier</button>
          </p>
        ) : (
          <button type="button" className="btn block" id="prod-link" onClick={() => setLinking(true)}><Icon name="list" />Relier à un produit de la mercuriale</button>
        ))}
        {linking && old && (
          <ProductPicker title={`Relier « ${old.name} »`} products={products} merc={merc} mercOnly onClose={() => setLinking(false)}
            onPick={(p) => { setLinking(false); if (p.merc_key) void run(() => supabase.rpc('link_product_merc', { p_product: old.id, p_key: p.merc_key }), 'Produit relié à la mercuriale'); }} />
        )}
        <Field label="Nom">
          <input className="in" id="prod-name" readOnly={fromMerc} value={name} onChange={(e) => setName(e.target.value)} required maxLength={80} />
        </Field>
        <div className="two">
          <Field label="Catégorie">
            <input className="in" id="prod-category" readOnly={fromMerc} list="prod-categories" value={category} onChange={(e) => setCategory(e.target.value)} maxLength={40} />
            <datalist id="prod-categories">{categories.map((c) => (<option key={c} value={c} />))}</datalist>
          </Field>
          <Field label="Unité" hint="Ce qu'on compte : bouteille 70 cl, kg, fût 30 L…">
            <input className="in" id="prod-unit" readOnly={fromMerc} value={unit} onChange={(e) => setUnit(e.target.value)} maxLength={40} />
          </Field>
        </div>
        <div className="two">
          <Field label="Seuil d'alerte" hint="En dessous, le produit est à commander. Vide : pas d'alerte.">
            <input className="in" id="prod-threshold" inputMode="decimal" value={threshold} onChange={(e) => setThreshold(e.target.value)} />
          </Field>
          <Field label="Quantité voulue" hint="Niveau à retrouver après une commande. Vide : deux fois le seuil.">
            <input className="in" id="prod-target" inputMode="decimal" value={target} onChange={(e) => setTarget(e.target.value)} />
          </Field>
        </div>
        <div className="two">
          <Field label="Prix d'achat par unité (€ HT)">
            <input className="in" id="prod-price" readOnly={fromMerc} inputMode="decimal" value={price} onChange={(e) => setPrice(e.target.value)} />
          </Field>
          <Field label="Fournisseur">
            <select className="in" id="prod-supplier" disabled={fromMerc} value={supplier} onChange={(e) => setSupplier(e.target.value)}>
              <option value="">Aucun</option>
              {suppliers.map((s) => (<option key={s.id} value={s.id}>{s.name}</option>))}
            </select>
          </Field>
        </div>
        {old && (
          <div className="two" data-testid="prod-pack">
            <Field label="Colis" hint="Paquet, carton, sac…">
              <input className="in" id="prod-pack-name" value={packName} onChange={(e) => setPackName(e.target.value)} maxLength={30} placeholder="colis" />
            </Field>
            <Field label={`${plural(unit || 'unité', 2).replace(/^./, (c) => c.toUpperCase())} par colis`} hint="Rempli tout seul par les bons de livraison. Vide : pas de colis.">
              <input className="in num" id="prod-pack-size" inputMode="decimal" value={packSize} onChange={(e) => setPackSize(e.target.value)} />
            </Field>
          </div>
        )}
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : 'Enregistrer'}</button>
        {old && (
          <button type="button" className="btn block" disabled={busy}
            onClick={() => void run(() => supabase.from('products').update({ active: !old.active }).eq('id', old.id), old.active ? 'Produit retiré du suivi' : 'Produit remis dans le suivi')}>
            {old.active ? 'Retirer ce produit du suivi' : 'Remettre ce produit dans le suivi'}
          </button>
        )}
        <p className="note">{old ? "La quantité en stock se change dans la liste, avec − et +, ou par un inventaire." : 'Le produit est créé avec un stock à zéro : compte-le ensuite dans la liste.'}</p>
      </form>
    </Sheet>
  );
}

/* ---------- Sorties automatiques : ce qui va sortir, ingrédients à relier (0040) ---------- */
function OutSection({ out, until, editor, products, links, onLink }: {
  out: NonNullable<ReturnType<typeof useStockOutlook>['data']>; until: string; editor: boolean; products: Product[];
  links: { ingredient_key: string; ingredient: string; product_id: string | null; per_unit: number | null; per_base: '' | Base }[];
  onLink: (x: { ingredient: string; unit: string }) => void;
}) {
  const toast = useToast();
  const refresh = useRefresh();
  const [busy, setBusy] = useState('');
  const name = new Map(products.map((p) => [p.id, p]));
  async function unlink(ingredient: string) {
    setBusy(ingredient);
    const { error } = await supabase.rpc('set_stock_link', { p_ingredient: ingredient, p_product: null });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    await refresh('products');
    toast(`« ${ingredient} » : recherche automatique`);
  }
  return (
    <Section title="Sorties automatiques">
      <p className="note">
        {out.out_from ? `Depuis le ${fmtDateShort(out.out_from)}, l` : 'L'}es commandes Mijote et les menus des prestations sortent leurs ingrédients du stock le lendemain, d'après les fiches techniques.
        Les livraisons validées les font entrer. Les ventes Zelty viendront ensuite.
      </p>
      <div className="list" data-testid="out-sources">
        <div className="row"><span className="grow"><span className="t">Prévu d'ici le {until}</span><span className="sub">Compté dans « Bientôt bas » et dans Commandes.</span></span></div>
        {out.sources.length === 0 && <p className="empty">Aucune commande Mijote ni prestation avec un menu.</p>}
        {out.sources.map((s) => (
          <div className="row" key={`${s.source}|${s.ref}`} data-out-source={s.label}>
            <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{s.label}</span><span className="sub">{fmtDateShort(s.day)}{s.source === 'prestation' ? ' · menu de la prestation' : ' · onglet PRESTATIONS'}</span></span>
          </div>
        ))}
      </div>
      {out.unlinked.length > 0 && (
        <div className="list" data-testid="out-unlinked">
          <div className="row"><span className="grow"><span className="t">Ingrédients sans produit du stock ({out.unlinked.length})</span>
            <span className="sub">{editor ? "Relie-les à un produit suivi, ou dis qu'ils ne sont pas suivis : sinon ils ne sortent pas du stock." : 'Le gérant ou un responsable des stocks les relie à un produit.'}</span></span></div>
          {out.unlinked.map((u) => (
            <div className="row wrap" key={u.ingredient} data-unlinked={u.ingredient}>
              <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{u.ingredient}</span><span className="sub">{fmtBase(u.qty, u.unit)} pour {u.labels.join(', ')}</span></span>
              {editor && <button type="button" className="btn sm" aria-label={`Relier ${u.ingredient}`} onClick={() => onLink({ ingredient: u.ingredient, unit: u.unit })}>Relier</button>}
            </div>
          ))}
        </div>
      )}
      {out.problems.length > 0 && (
        <div className="list" data-testid="out-problems">
          <div className="row"><span className="grow"><span className="t">À régler ({out.problems.length})</span><span className="sub">Ces quantités ne sortent pas du stock tant que ce n'est pas réglé. Une fiche se corrige dans la mercuriale.</span></span></div>
          {out.problems.map((pb) => (
            <div className="row wrap" key={pb.text} data-problem={pb.text}>
              <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{pb.ingredient ? `« ${pb.ingredient} » : unités différentes` : pb.text}</span><span className="sub">{pb.ingredient ? `${pb.text}. ` : ''}Pour {pb.labels.join(', ')}</span></span>
              {editor && pb.ingredient && <button type="button" className="btn sm" aria-label={`Régler ${pb.ingredient}`} onClick={() => onLink({ ingredient: pb.ingredient!, unit: pb.unit ?? '' })}>Régler</button>}
            </div>
          ))}
        </div>
      )}
      {editor && links.length > 0 && (
        <details className="guide" data-testid="out-links">
          <summary>Ingrédients reliés à la main ({links.length})</summary>
          <div className="list">
            {links.map((l) => {
              const p = l.product_id ? name.get(l.product_id) : null;
              return (
                <div className="row wrap" key={l.ingredient_key} data-link={l.ingredient}>
                  <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{l.ingredient}</span>
                    <span className="sub">{!l.product_id ? 'Pas suivi en stock' : `→ ${p?.name ?? 'produit retiré'}${l.per_unit && l.per_base ? ` · 1 ${p?.unit || 'unité'} = ${qty(l.per_unit)} ${BASE_LABEL[l.per_base]}` : ''}`}</span></span>
                  <button type="button" className="btn sm" disabled={busy === l.ingredient} onClick={() => void unlink(l.ingredient)}>Annuler</button>
                </div>
              );
            })}
          </div>
        </details>
      )}
    </Section>
  );
}

/* ---------- Mouvements d'un produit (toute l'équipe) ---------- */
function MovesSheet({ product, need, until, onClose }: { product: Product; need: OutlookProduct | undefined; until: string; onClose: () => void }) {
  const moves = useStockMoves(product.id);
  const team = useTeam();
  const who = new Map((team.data ?? []).map((p) => [p.id, p.first_name]));
  const sign = (v: number) => `${v > 0 ? '+' : '−'}${qty(Math.abs(v))}`;
  return (
    <Sheet title={product.name} onClose={onClose}>
      <p className="note">En stock : <b className="num">{fmtStock(product.quantity, product.unit)}</b></p>
      {need && need.qty > 0 && (
        <Section title={`À sortir d'ici le ${until}`}>
          <div className="list" data-testid="moves-need">
            {need.by.map((b, k) => (
              <div className="row" key={k}><span className="grow"><span className="t" style={{ fontWeight: 500 }}>{b.label}</span><span className="sub">{fmtDateShort(b.day)}</span></span><span className="t num">{fmtStock(b.qty, product.unit)}</span></div>
            ))}
          </div>
        </Section>
      )}
      <Section title="Derniers mouvements">
        <div className="list" data-testid="moves">
          {moves.isLoading && <Loading />}
          {moves.error && <p className="empty err">{frError(moves.error)}</p>}
          {moves.data?.length === 0 && <p className="empty">Aucun mouvement pour l'instant.</p>}
          {(moves.data ?? []).map((m) => (
            <div className="row" key={m.id} data-move={m.reason}>
              <span className="grow">
                <span className="t" style={{ fontWeight: 500 }}>{MOVE_LABEL[m.reason] ?? m.reason}{m.note && !['mijote', 'prestation'].includes(m.reason) ? ` · ${m.note}` : ''}</span>
                <span className="sub">{['mijote', 'prestation'].includes(m.reason) ? `${m.note.replace(/^[^·]*·\s*/, '')} · ` : ''}{fmtDateShort(new Date(m.done_at))} à {fmtTime(m.done_at)}{m.done_by ? ` · ${who.get(m.done_by) ?? 'un ancien membre'}` : ''} · reste {qty(m.quantity_after)}</span>
              </span>
              <span className={`t num ${m.delta < 0 ? '' : ''}`}>{sign(m.delta)}</span>
            </div>
          ))}
        </div>
      </Section>
    </Sheet>
  );
}

/* ---------- Relier un ingrédient des fiches à un produit du stock ---------- */
function LinkFlow({ ingredient, unit, products, merc, onClose }: { ingredient: string; unit: string; products: Product[]; merc: MercProduct[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const [picked, setPicked] = useState<{ id: string; name: string; unit: string } | null>(null);
  const [per, setPer] = useState('');
  const known = baseOf(unit);
  const [base, setBase] = useState<Base>(known || 'g');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);

  async function save(p: { id: string; name: string }, perUnit: number | null) {
    setBusy(true);
    setErr('');
    const { error } = await supabase.rpc('set_stock_link', { p_ingredient: ingredient, p_product: p.id, p_per_unit: perUnit, p_per_base: perUnit ? base : '' });
    setBusy(false);
    if (error) return setErr(frError(error));
    await refresh('products');
    toast(`« ${ingredient} » relié à ${p.name}`);
    onClose();
  }
  async function ignore() {
    setBusy(true);
    const { error } = await supabase.rpc('set_stock_link', { p_ingredient: ingredient, p_product: null, p_ignore: true });
    setBusy(false);
    if (error) return toast(frError(error), 'bad');
    await refresh('products');
    toast(`« ${ingredient} » n'est pas suivi en stock`);
    onClose();
  }
  async function pick(p: Picked) {
    let id = p.product_id;
    if (!id && p.merc_key) {
      const { data, error } = await supabase.rpc('stock_add_from_merc', { p_keys: [p.merc_key] });
      if (error) return toast(frError(error), 'bad');
      id = (data as string[] | null)?.[0] ?? null;
    }
    if (!id) return toast('Ce produit ne peut pas être suivi.', 'bad');
    const chosen = { id, name: p.name, unit: p.unit };
    // Les unités se convertissent toutes seules (g et kg, ml et L, pièce et bouteille) : relié tout de suite.
    if (known && !needsEquivalence(known, p.unit)) return void save(chosen, null);
    setPicked(chosen);
  }
  function submit(e: FormEvent) {
    e.preventDefault();
    const v = num(per);
    if (!(v > 0)) return setErr('Indique combien vaut une unité du stock.');
    void save(picked!, v);
  }

  if (!picked) {
    return (
      <ProductPicker title={`Relier « ${ingredient} »`} products={products} merc={merc} onPick={(p) => void pick(p)} onClose={onClose}
        extra={<button type="button" className="btn block" id="link-ignore" disabled={busy} onClick={() => void ignore()}>Ne pas suivre cet ingrédient en stock</button>} />
    );
  }
  return (
    <Sheet title={`Relier « ${ingredient} »`} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <p className="note">Les fiches comptent « {ingredient} »{known ? ` en ${BASE_LABEL[known]}` : ''} ; le stock de {picked.name} se compte en « {picked.unit || 'unité'} ». Dis combien vaut une unité du stock.</p>
        <div className="two">
          <Field label={`1 ${picked.unit || 'unité'} =`} hint="Un fût de 30 L : 30000 ml. Un carton de 24 bouteilles : 24 pièces.">
            <input className="in" id="link-per" inputMode="decimal" value={per} onChange={(e) => setPer(e.target.value)} autoFocus />
          </Field>
          <Field label="Unité des fiches">
            <select className="in" id="link-base" value={base} onChange={(e) => setBase(e.target.value as Base)} disabled={!!known}>
              {(Object.keys(BASE_LABEL) as Base[]).map((b) => <option key={b} value={b}>{BASE_LABEL[b]}</option>)}
            </select>
          </Field>
        </div>
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : 'Relier'}</button>
        <button type="button" className="btn block" disabled={busy} onClick={() => setPicked(null)}>Choisir un autre produit</button>
      </form>
    </Sheet>
  );
}
