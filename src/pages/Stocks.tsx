import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { Icon } from '../components/Icon';
import { Chips, Field, Layout, Loading, Section, Sheet, Spinner, useToast } from '../components/ui';
import { ProductPicker, type Picked } from '../components/ProductPicker';
import { useMercProducts, useOrders, useProducts, useRefresh, useSales, useStockCheck, useStockLinks, useStockMoves, useStockOutlook, useSuppliers, useTeam } from '../lib/data';
import { SalesSection } from '../components/SalesStock';
import { frError, supabase } from '../lib/supabase';
import type { Product, Supplier } from '../lib/types';
import { packText, plural, type MercProduct } from '../lib/deliveries';
import { useCan } from '../lib/rights';
import { useSession } from '../lib/session';
import { BASE_LABEL, baseOf, fmtBase, fmtStock, forecast, MOVE_LABEL, needsById, needsEquivalence, type Base, type OutlookProduct } from '../lib/stockOut';
import { fmtDateShort, fmtTime } from '../lib/time';
import { countedToday, draftSize, readDraft, savedText, untrackedMerc, writeDraft } from '../lib/inventory';
import { countOptions, countWarning, flagText, isWeightOrVolume, parseSize, priceFromText, sizeText, stockTotal, toStock, type CheckProduct } from '../lib/stockValue';

const CATEGORIES = ['Bar', 'Cave', 'Cuisine', 'Consommables'];
export const qty = (v: number) => v.toLocaleString('fr-FR', { maximumFractionDigits: 2 });
const euro = (v: number) => v.toLocaleString('fr-FR', { style: 'currency', currency: 'EUR', maximumFractionDigits: 0 });
const num = (s: string) => Number(s.replace(',', '.'));

/** Stocks : quantités, seuils d'alerte, inventaire. */
export default function Stocks() {
  const can = useCan();
  const editor = can('stocks');
  const { profile, pin } = useSession();
  const boss = !pin && profile?.role === 'gerant';
  const [resetOpen, setResetOpen] = useState(false);
  const toast = useToast();
  const refresh = useRefresh();
  const products = useProducts();
  const suppliers = useSuppliers();
  const orders = useOrders();
  const [cat, setCat] = useState('Tous');
  const [search, setSearch] = useState('');
  // 0050 : un comptage commencé reste sur l'appareil (l'appli peut se recharger pendant l'inventaire) et reprend tout seul.
  const [draft0] = useState(() => readDraft());
  const [counting, setCounting] = useState(draft0 !== null);
  const [resumed, setResumed] = useState(draftSize(draft0));
  const [counts, setCounts] = useState<Record<string, string>>(draft0?.counts ?? {});
  // 0044 : l'unité comptée pour chaque produit (bouteilles, colis, g…), ramenée à l'unité du stock.
  const [countUnit, setCountUnit] = useState<Record<string, string>>(draft0?.units ?? {});
  // 0050 : l'heure où chaque produit a été compté (la base rajoute ce qui a bougé depuis).
  const [countAt, setCountAt] = useState<Record<string, string>>(draft0?.times ?? {});
  const [onlyLeft, setOnlyLeft] = useState(false);
  const [clearAsk, setClearAsk] = useState(false);
  useEffect(() => { writeDraft({ counts, units: countUnit, times: countAt }); }, [counts, countUnit, countAt]);
  const [doubts, setDoubts] = useState<{ p: Product; quantity: number; text: string }[] | null>(null);
  const [valueOpen, setValueOpen] = useState(false);
  const [busy, setBusy] = useState('');
  const [edit, setEdit] = useState<Product | 'new' | null>(null);
  const closeEdit = useCallback(() => setEdit(null), []);
  // Ce qui va sortir (commandes Mijote, prestations) : 0040.
  const outlook = useStockOutlook(7);
  const out = outlook.data ?? null;
  const sales = useSales(7);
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

  // La liste de l'inventaire, c'est toute la mercuriale Nuba (demande du gérant, 31/12) : en commençant l'inventaire,
  // les produits de la mercuriale pas encore suivis le deviennent (à 0), par paquets de 50 (le code PIN a peu de temps
  // par demande). Un produit retiré du suivi n'est pas repris ; chaque produit n'est tenté qu'une fois par visite.
  const toTrack = useMemo(() => (products.data && merc.data ? untrackedMerc(merc.data, products.data) : []), [products.data, merc.data]);
  const tried = useRef(new Set<string>());
  const [tracking, setTracking] = useState(0);
  useEffect(() => {
    if (!counting || tracking > 0) return;
    const keys = toTrack.filter((k) => !tried.current.has(k));
    if (keys.length === 0) return;
    keys.forEach((k) => tried.current.add(k));
    setTracking(keys.length);
    void (async () => {
      let added = 0;
      let failed = 0;
      for (let i = 0; i < keys.length; i += 50) {
        const part = keys.slice(i, i + 50);
        const { data, error } = await supabase.rpc('stock_add_from_merc', { p_keys: part });
        if (error) failed += part.length;
        else added += (data as string[] | null)?.length ?? part.length;
      }
      await refresh('products', 'tasks');
      setTracking(0);
      if (failed > 0) toast(`${added} produit${added > 1 ? 's' : ''} de la mercuriale ajouté${added > 1 ? 's' : ''} à la liste, ${failed} pas encore : rouvre l'inventaire plus tard pour réessayer.`, 'bad');
      else toast(`${added} produit${added > 1 ? 's' : ''} de la mercuriale ajouté${added > 1 ? 's' : ''} à la liste : toute la mercuriale Nuba est à compter.`);
    })();
  }, [counting, toTrack, tracking, refresh, toast]);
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
    .filter((p) => !counting || !onlyLeft || (p.active && !countedToday(p.counted_at)))
    .filter((p) => cat === 'Tous' || p.category === cat)
    .filter((p) => !needle || p.name.toLowerCase().includes(needle));
  const optionOf = (p: Product) => { const o = countOptions(p); return o.find((x) => x.key === countUnit[p.id]) ?? o[0]; };
  // Les comptes saisis, dans l'unité du stock : 3 bouteilles de 70 cl font 2,1 L.
  const counted = (p: Product) => { const v = counts[p.id]; if (v === undefined || v.trim() === '') return null; const n = num(v); return Number.isNaN(n) || n < 0 ? null : toStock(n, optionOf(p).factor); };
  // Tout ce qui est compté part à la base, même sans changement : le comptage reste noté (0050).
  const entered = active.flatMap((p) => { const q = counted(p); return q === null ? [] : [{ p, quantity: q }]; });
  const changed = entered.filter((c) => Math.round(c.quantity * 100) !== Math.round(c.p.quantity * 100));
  const doneToday = active.filter((p) => countedToday(p.counted_at)).length;
  const left = active.filter((p) => !countedToday(p.counted_at) && counted(p) === null).length;
  const typed = draftSize({ counts });
  function setCount(id: string, v: string) {
    setCounts((s) => ({ ...s, [id]: v }));
    setCountAt((s) => ({ ...s, [id]: new Date().toISOString() }));
  }
  function clearCount() {
    setCounts({});
    setCountUnit({});
    setCountAt({});
    setResumed(0);
  }

  async function adjust(p: Product, delta: number) {
    setBusy(p.id);
    const { error } = await supabase.rpc('adjust_stock', { p_product: p.id, p_delta: delta });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    await refresh('products', 'tasks');
  }

  async function saveCount(force = false) {
    // Un compte qui paraît faux (des grammes saisis comme des kg, plus de 1 000 €) : on le montre avant d'enregistrer.
    const odd = changed.map((c) => ({ ...c, text: countWarning(c.p, c.quantity) })).filter((c) => c.text);
    if (odd.length > 0 && !force) return setDoubts(odd);
    setDoubts(null);
    setBusy('count');
    const now = new Date().toISOString();
    const { data, error } = await supabase.rpc('count_stock', {
      p_counts: entered.map((c) => ({ id: c.p.id, quantity: c.quantity, at: countAt[c.p.id] ?? now })),
    });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    clearCount();
    setCounting(false);
    setOnlyLeft(false);
    await refresh('products', 'tasks');
    toast(savedText(data as number, entered.length));
  }

  return (
    <Layout title="Stocks" right={(editor || mercReady) && <button type="button" className="btn sm pri" onClick={() => (mercReady ? setAdding(true) : setEdit('new'))}><Icon name="plus" size={16} />Produit</button>}>
      {products.isLoading ? <Loading /> : products.error ? <div className="list"><p className="empty err">{frError(products.error)}</p></div> : (
        <>
          <div className="stats">
            <div className="stat"><div className="v">{active.length}</div><div className="k">produits suivis</div></div>
            <div className="stat"><div className="v">{low.length}</div><div className="k">sous le seuil</div></div>
            {editor
              ? <button type="button" className="stat" id="stock-value" onClick={() => setValueOpen(true)}><div className="v">{euro(stockTotal(active))}</div><div className="k">valeur du stock</div></button>
              : <div className="stat"><div className="v">{active.filter((p) => onOrder.has(p.id)).length}</div><div className="k">en commande</div></div>}
          </div>

          {toOrder.length > 0 && !counting && (
            <Link className="btn pri block" to="/commandes"><Icon name="truck" />Préparer les commandes ({toOrder.length} à commander)</Link>
          )}

          <section className="sec">
            <div className="acts">
              <input className="in" id="stock-search" style={{ flex: '2 1 180px' }} type="search" placeholder="Chercher un produit" aria-label="Chercher un produit" value={search} onChange={(e) => setSearch(e.target.value)} />
              {!counting && active.length > 0 && <button type="button" className="btn" onClick={() => setCounting(true)}>{typed > 0 ? `Reprendre l'inventaire (${typed})` : "Faire l'inventaire"}</button>}
            </div>
            {cats.length > 2 && <Chips value={cat} options={cats.map((c) => [c, c] as [string, string])} onChange={setCat} label="Catégorie" />}
            {counting && <p className="note">Saisis la quantité comptée pour chaque produit, puis enregistre. Compte dans l'unité que tu as sous les yeux (bouteilles, colis, grammes) : l'appli la ramène à celle du stock. Les lignes laissées vides ne changent pas : tu peux enregistrer zone par zone, ou à plusieurs, chacun sur son appareil. Ce que tu saisis reste sur cet appareil jusqu'à l'enregistrement, même si l'appli se ferme.{mercReady ? ` La liste reprend toute la mercuriale Nuba : un produit qui n'y est pas manque dans l'onglet PRIX INGREDIENTS${editor ? ' (ou ajoute-le avec « Produit », hors mercuriale)' : ' : dis-le au gérant'}.` : ''}</p>}
            {counting && tracking > 0 && <p className="note" data-testid="count-tracking"><Spinner /> Ajout de {tracking} produit{tracking > 1 ? 's' : ''} de la mercuriale à la liste…</p>}
            {counting && resumed > 0 && <p className="note" data-testid="count-resumed">Comptage repris : {resumed} produit{resumed > 1 ? 's' : ''} déjà saisi{resumed > 1 ? 's' : ''} sur cet appareil.</p>}
            {counting && (
              <div className="acts" data-testid="count-progress">
                <span className="sub grow">{doneToday > 0 ? `${doneToday} compté${doneToday > 1 ? 's' : ''} aujourd'hui · ` : ''}{left === 0 ? 'tout est compté ou saisi' : `reste ${left} à compter`}</span>
                <button type="button" className={`btn sm${onlyLeft ? ' pri' : ''}`} aria-pressed={onlyLeft} onClick={() => setOnlyLeft((v) => !v)}>Pas encore comptés</button>
              </div>
            )}

            <div className="list">
              {shown.length === 0 && <p className="empty">{all.length === 0 ? (editor ? 'Aucun produit pour l\'instant. Ajoute le premier avec le bouton « Produit ».' : 'Aucun produit pour l\'instant : le gérant doit créer le catalogue.') : 'Aucun produit ne correspond.'}</p>}
              {shown.map((p) => {
                const need = needOf(p);
                const opts = counting && p.active ? countOptions(p) : [];
                const opt = counting && p.active ? optionOf(p) : null;
                const got = counting && p.active ? counted(p) : null;
                const state: [string, string] | null = !p.active ? ['', 'Retiré'] : p.threshold > 0 && p.quantity === 0 ? ['bad', 'Rupture'] : p.threshold > 0 && p.quantity < p.threshold ? ['warn', 'Bas'] : forecast(p, need).low ? ['warn', 'Bientôt bas'] : null;
                return (
                  <div className="row wrap" key={p.id} data-product={p.name}>
                    <div className="grow">
                      <span className="t">
                        {p.name}{' '}
                        {state && <span className={`pill ${state[0]}`}>{state[1]}</span>}{' '}
                        {p.active && onOrder.has(p.id) && <span className="pill info">Commandé</span>}{' '}
                        {p.active && countedToday(p.counted_at) && <span className="pill ok" data-counted={p.name}>Compté</span>}{' '}
                        {editor && mercReady && p.active && !p.merc_key && <span className="pill warn" data-hors-mercuriale>Hors mercuriale</span>}
                      </span>
                      <span className="sub">{[p.unit, p.unit_size ? `${p.unit_name || 'bouteille'} de ${sizeText(p.unit_size, p.unit)}` : '', p.pack_size ? packText(p.pack_size, p.pack_name, p.unit) : '', p.threshold > 0 ? `seuil ${qty(p.threshold)}` : 'sans seuil', p.supplier_id ? supplierName.get(p.supplier_id) : 'sans fournisseur'].filter(Boolean).join(' · ')}</span>
                      {p.active && need > 0 && <span className="sub" data-need={p.name}>{fmtStock(need, p.unit)} à sortir d'ici le {until}</span>}
                      {got !== null && opt && opt.factor !== 1 && <span className="sub" data-count-hint={p.name}>Soit {fmtStock(got, p.unit)} en stock</span>}
                    </div>
                    <div className="end">
                      {!p.active ? null : counting && opt ? (
                        <span className="count">
                          <input className="in qty num" inputMode="decimal" aria-label={`Quantité comptée de ${p.name}`} placeholder={qty(Math.round((p.quantity / opt.factor) * 100) / 100)} value={counts[p.id] ?? ''}
                            onChange={(e) => setCount(p.id, e.target.value)} />
                          {opts.length > 1
                            ? <select className="in unit" aria-label={`Unité comptée de ${p.name}`} value={opt.key} onChange={(e) => setCountUnit((s) => ({ ...s, [p.id]: e.target.value }))}>
                              {opts.map((o) => <option key={o.key} value={o.key}>{o.label}</option>)}
                            </select>
                            : <span className="sub">{opt.label}</span>}
                        </span>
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
                <button type="button" className="btn" disabled={busy === 'count'} onClick={() => { setCounting(false); setClearAsk(false); setOnlyLeft(false); }}>{typed > 0 ? 'Plus tard' : 'Annuler'}</button>
                {typed > 0 && !clearAsk && <button type="button" className="btn" disabled={busy === 'count'} onClick={() => setClearAsk(true)}>Effacer</button>}
                <button type="button" className="btn pri" disabled={busy === 'count' || entered.length === 0} onClick={() => void saveCount()}>
                  {busy === 'count' ? <Spinner /> : `Enregistrer l'inventaire (${entered.length})`}
                </button>
              </div>
            )}
            {counting && clearAsk && (
              <div className="acts">
                <span className="sub grow">Effacer les {typed} quantité{typed > 1 ? 's' : ''} saisie{typed > 1 ? 's' : ''} sur cet appareil ?</span>
                <button type="button" className="btn" onClick={() => setClearAsk(false)}>Non</button>
                <button type="button" className="btn pri" onClick={() => { clearCount(); setClearAsk(false); }}>Oui, effacer</button>
              </div>
            )}
            {!counting && <p className="note">Les boutons − et + ajustent le stock au fil du service. « Faire l'inventaire » sert au comptage complet. Chaque changement est enregistré avec son auteur : touche <Icon name="list" size={14} /> pour voir les mouvements d'un produit.</p>}
          </section>

          {out && !counting && (
            <OutSection out={out} until={until} editor={editor} products={all} links={links.data ?? []} onLink={setLinkOf} />
          )}
          {sales.data && !counting && (
            <SalesSection sales={sales.data} editor={editor} products={all} onLink={setLinkOf} />
          )}
          {boss && !counting && (
            <Section title="Repartir de zéro">
              <p className="note">Avant un inventaire complet fait de zéro : les livraisons et les factures reçues sont supprimées, l'historique des mouvements effacé et chaque produit remis à 0. L'inventaire remplit ensuite le stock.</p>
              <button type="button" className="btn" id="stock-reset" onClick={() => setResetOpen(true)}>Repartir de zéro</button>
            </Section>
          )}
        </>
      )}
      {resetOpen && <ResetSheet onClose={() => setResetOpen(false)} />}
      {doubts && (
        <Sheet title="Vérifie ces quantités" onClose={() => setDoubts(null)}>
          <p className="note">Ces comptes paraissent faux. Corrige-les, ou enregistre quand même s'ils sont justes.</p>
          <div className="list" data-testid="count-doubts">
            {doubts.map((d) => (
              <div className="row" key={d.p.id} data-doubt={d.p.name}><span className="grow"><span className="t">{d.p.name}</span><span className="sub">{d.text}</span></span></div>
            ))}
          </div>
          <div className="acts">
            <button type="button" className="btn" onClick={() => setDoubts(null)}>Corriger</button>
            <button type="button" className="btn pri" id="count-force" disabled={busy === 'count'} onClick={() => void saveCount(true)}>Enregistrer quand même</button>
          </div>
        </Sheet>
      )}
      {valueOpen && <ValueSheet products={all} onMoves={(p) => { setValueOpen(false); setMoves(p); }} onEdit={(p) => { setValueOpen(false); setEdit(p); }} onClose={() => setValueOpen(false)} />}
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
  // 0044 : le contenant d'un produit compté en kg ou en L (« bouteille » de 70 cl), pour compter et recevoir en bouteilles.
  const [sizeName, setSizeName] = useState(old?.unit_size ? old.unit_name ?? '' : '');
  const [sizeIn, setSizeIn] = useState(old?.unit_size ? sizeText(old.unit_size, old.unit) : '');
  const showSize = !!old && isWeightOrVolume(unit);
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
    const us = showSize ? parseSize(sizeIn, unit) : null;
    if (us !== null && Number.isNaN(us)) return setErr(`Vérifie la contenance : 70 cl, 30 L, 500 g… (le stock se compte en ${unit}).`);
    // Une contenance devinée et laissée telle quelle est confirmée en enregistrant la fiche.
    const sizeChanged = showSize && (us !== (old?.unit_size ?? null) || (us !== null && (sizeName.trim() !== (old?.unit_name ?? '') || !!old?.unit_size_guess)));
    const row = { name: name.trim(), category: category.trim() || 'Bar', unit: unit.trim(), threshold: th, target: tg, unit_price: pr, supplier_id: supplier || null };
    void (old
      ? run(async () => {
        const r = await supabase.from('products').update(row).eq('id', old.id);
        if (r.error) return r;
        if (packChanged) {
          const r2 = await supabase.rpc('set_product_pack', { p_product: old.id, p_size: ps, p_name: packName });
          if (r2.error) return r2;
        }
        if (sizeChanged) {
          const r3 = await supabase.rpc('set_product_unit_size', { p_product: old.id, p_size: us, p_name: sizeName });
          if (r3.error) return r3;
        }
        return r;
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
        {showSize && (
          <div className="two" data-testid="prod-size">
            <Field label="Contenant" hint="Bouteille, fût, bidon, sac…">
              <input className="in" id="prod-size-name" value={sizeName} onChange={(e) => setSizeName(e.target.value)} maxLength={30} placeholder="bouteille" />
            </Field>
            <Field label="Contenance" hint={old?.unit_size_guess && old.unit_size ? "Devinée d'après le nom : vérifie-la, puis enregistre." : `70 cl, 30 L, 500 g… Pour compter et recevoir en ${sizeName.trim() ? plural(sizeName.trim().toLowerCase(), 2) : 'bouteilles'}. Vide : pas de contenant.`}>
              <input className="in" id="prod-size" value={sizeIn} onChange={(e) => setSizeIn(e.target.value)} maxLength={20} />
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
        Les livraisons validées les font entrer, les ventes Zelty les font sortir (plus bas).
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

/* ---------- Valeur du stock, produit par produit, et ce qui paraît faux (0044 ; gérant et responsables) ---------- */
// « Livraison Primeur Test · BL 12 » plutôt que « Livraison · Livraison Primeur Test · BL 12 ».
const moveText = (reason: string, note: string) => { const label = MOVE_LABEL[reason] ?? reason; return !note ? label : note.toLowerCase().startsWith(label.toLowerCase()) ? note : `${label} · ${note}`; };
const money = (v: number) => v.toLocaleString('fr-FR', { style: 'currency', currency: 'EUR', minimumFractionDigits: 2, maximumFractionDigits: v > 0 && v < 1 ? 3 : 2 });

function ValueSheet({ products, onMoves, onEdit, onClose }: { products: Product[]; onMoves: (p: Product) => void; onEdit: (p: Product) => void; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const check = useStockCheck(true);
  const [fixing, setFixing] = useState('');
  const [val, setVal] = useState('');
  const [busy, setBusy] = useState('');
  const [more, setMore] = useState(false);
  const byId = new Map(products.map((p) => [p.id, p]));
  const data = check.data;
  const flagged = (data?.products ?? []).filter((c) => c.flag);
  const others = (data?.products ?? []).filter((c) => !c.flag);
  const todo = (data?.repairs ?? []).filter((r) => !r.done);
  const done = (data?.repairs ?? []).filter((r) => r.done);

  async function correct(c: CheckProduct, q: number, note: string) {
    setBusy(c.id);
    const { error } = await supabase.rpc('stock_correct', { p_product: c.id, p_quantity: q, p_note: note });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    setFixing('');
    setVal('');
    await refresh('products', 'tasks');
    toast(`${c.name} : ${fmtStock(q, c.unit)} en stock`);
  }
  function submit(e: FormEvent, c: CheckProduct) {
    e.preventDefault();
    const q = num(val);
    if (val.trim() === '' || Number.isNaN(q) || q < 0) return toast('Vérifie la quantité.', 'bad');
    void correct(c, q, 'Valeur du stock : quantité corrigée');
  }
  const row = (c: CheckProduct) => {
    const p = byId.get(c.id);
    return (
      <div className="row wrap" key={c.id} data-value={c.name}>
        <span className="grow">
          <span className="t">{c.name}{c.flag ? <> <span className="pill bad">À vérifier</span></> : null}</span>
          {c.flag && <span className="sub" data-flag={c.flag}>{flagText(c)}</span>}
          <span className="sub">{fmtStock(c.quantity, c.unit)} × {money(c.price)} ({priceFromText(c.price_from, c.price_at)})</span>
          {c.flag && c.move && <span className="sub">Plus grosse entrée : +{qty(c.move.delta)} {c.unit} · {moveText(c.move.reason, c.move.note)} · {fmtDateShort(new Date(c.move.at))}{c.move.by ? ` · ${c.move.by}` : ''}</span>}
        </span>
        <span className="t num">{money(c.value)}</span>
        {fixing === c.id ? (
          <form className="acts" style={{ flexBasis: '100%' }} onSubmit={(e) => submit(e, c)}>
            <input className="in qty num" id="value-qty" inputMode="decimal" autoFocus aria-label={`Quantité de ${c.name} en ${c.unit}`} value={val} onChange={(e) => setVal(e.target.value)} />
            <span className="sub">{c.unit}</span>
            <button className="btn sm pri" disabled={busy === c.id}>{busy === c.id ? <Spinner /> : 'Enregistrer'}</button>
            <button type="button" className="btn sm" onClick={() => setFixing('')}>Annuler</button>
          </form>
        ) : (
          <div className="acts" style={{ flexBasis: '100%' }}>
            {c.suggest != null && (
              <button type="button" className="btn sm pri" disabled={busy === c.id} data-suggest={c.name}
                onClick={() => void correct(c, c.suggest!, `Valeur du stock : ${flagText(c).replace(/^./, (x) => x.toLowerCase())}`)}>Corriger en {fmtStock(c.suggest, c.unit)}</button>
            )}
            <button type="button" className="btn sm" onClick={() => { setFixing(c.id); setVal(''); }}>Autre quantité</button>
            {p && <button type="button" className="btn sm" style={{ flex: 'none' }} onClick={() => onMoves(p)} aria-label={`Mouvements de ${c.name}`}><Icon name="list" size={16} /></button>}
          </div>
        )}
      </div>
    );
  };

  return (
    <Sheet title="Valeur du stock" onClose={onClose}>
      {check.isLoading && <Loading />}
      {check.error && <p className="empty err">{frError(check.error)}</p>}
      {data && (
        <>
          <p className="note" data-testid="value-total">
            <b className="num">{euro(data.total)}</b> : chaque quantité × le dernier prix payé (bon de livraison validé), sinon le prix de la mercuriale.
            Les ventes Zelty ne sortent pas encore du stock : un inventaire régulier le garde juste.
          </p>
          {flagged.length > 0 && (
            <Section title={`À vérifier (${flagged.length})`}>
              <div className="list" data-testid="value-flagged">{flagged.map(row)}</div>
            </Section>
          )}
          {todo.length > 0 && (
            <Section title={`Réceptions à régler (${todo.length})`}>
              <p className="note">L'unité du bon ne se ramène pas à celle du stock. Donne le contenant ou le colis du produit : la réception se corrige alors toute seule.</p>
              <div className="list" data-testid="value-todo">
                {todo.map((r, k) => {
                  const p = byId.get(r.product_id);
                  return (
                    <div className="row wrap" key={k} data-repair-todo={r.product}>
                      <span className="grow"><span className="t">{r.product}</span>
                        <span className="sub">Reçu {qty(r.before_qty)} {r.before_unit || 'sans unité'} · stock en {r.unit || 'unité'} · {r.supplier}{r.bl_number ? ` · BL ${r.bl_number}` : ''}{r.day ? ` du ${fmtDateShort(r.day)}` : ''}</span></span>
                      {p && <button type="button" className="btn sm" onClick={() => onEdit(p)} aria-label={`Régler ${r.product}`}><Icon name="cog" size={16} /></button>}
                    </div>
                  );
                })}
              </div>
            </Section>
          )}
          <Section title={flagged.length > 0 ? 'Les autres produits' : 'Produit par produit'}>
            <div className="list" data-testid="value-products">
              {others.length === 0 && <p className="empty">Rien d'autre en stock.</p>}
              {(more ? others : others.slice(0, 12)).map(row)}
            </div>
            {!more && others.length > 12 && <button type="button" className="btn block" onClick={() => setMore(true)}>Voir les {others.length} produits</button>}
          </Section>
          {done.length > 0 && (
            <details className="guide" data-testid="value-repairs">
              <summary>Réceptions corrigées ({done.length})</summary>
              <div className="list">
                {done.map((r, k) => (
                  <div className="row" key={k} data-repair={r.product}>
                    <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{r.product} : {qty(r.before_qty)} {r.before_unit || 'sans unité'} → {qty(r.after_qty ?? 0)} {r.after_unit}</span>
                      <span className="sub">{r.supplier}{r.bl_number ? ` · BL ${r.bl_number}` : ''}{r.day ? ` du ${fmtDateShort(r.day)}` : ''} · {r.moved ? `stock ${r.moved > 0 ? '+' : '−'}${qty(Math.abs(r.moved))} ${r.unit}` : 'stock déjà recompté par un inventaire'}</span></span>
                  </div>
                ))}
              </div>
            </details>
          )}
        </>
      )}
    </Sheet>
  );
}

/* ---------- Mouvements d'un produit (toute l'équipe) ---------- */
function MovesSheet({ product, need, until, onClose }: { product: Product; need: OutlookProduct | undefined; until: string; onClose: () => void }) {
  const moves = useStockMoves(product.id);
  const team = useTeam();
  const who = new Map((team.data ?? []).map((p) => [p.id, p.first_name]));
  const sign = (v: number) => (v === 0 ? '0' : `${v > 0 ? '+' : '−'}${qty(Math.abs(v))}`);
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

/* ---------- Repartir de zéro (0051, gérant) ---------- */
function ResetSheet({ onClose }: { onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const [word, setWord] = useState('');
  const [busy, setBusy] = useState(false);
  async function go(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    const { data, error } = await supabase.rpc('stock_reset', { p_confirm: word.trim().toUpperCase() });
    setBusy(false);
    if (error) return toast(frError(error), 'bad');
    const r = data as { bons: number; factures: number; mouvements: number; produits: number; gardes?: number };
    await refresh('products', 'deliveries', 'stock', 'orders');
    toast(`Stock remis à zéro : ${r.bons} ${plural('livraison', r.bons)} et ${r.factures} ${plural('facture', r.factures)} supprimées${r.gardes ? `, ${r.gardes} ${plural('produit', r.gardes)} déjà ${r.gardes > 1 ? 'comptés gardent' : 'compté garde'} ${r.gardes > 1 ? 'leur' : 'son'} compte` : ''}. Place à l'inventaire.`);
    onClose();
  }
  return (
    <Sheet title="Repartir de zéro" onClose={onClose}>
      <form onSubmit={go}>
        <p className="note">À faire juste avant de compter. Tout de suite :</p>
        <ul className="note" style={{ margin: '0 0 12px', paddingLeft: 20 }}>
          <li>toutes les livraisons et les factures reçues sont supprimées (les factures du dossier ne reviennent pas) ;</li>
          <li>l'historique des mouvements de stock est effacé ;</li>
          <li>chaque produit est remis à 0 : un produit que personne ne compte reste à 0.</li>
        </ul>
        <p className="note">Un produit déjà compté aujourd'hui garde son compte. Les produits, leurs réglages et les commandes en cours restent. Les quantités tapées sur les téléphones et pas encore enregistrées restent aussi : enregistre-les après. Ensuite, les livraisons et les factures datées de demain ou après entrent en stock comme d'habitude.</p>
        <Field label="Écris ZERO pour confirmer">
          <input className="in" id="reset-word" autoComplete="off" autoCapitalize="characters" value={word} onChange={(e) => setWord(e.target.value)} />
        </Field>
        <div className="acts">
          <button type="button" className="btn" onClick={onClose}>Annuler</button>
          <button type="submit" className="btn pri" disabled={busy || word.trim().toUpperCase() !== 'ZERO'}>{busy ? <Spinner /> : 'Tout remettre à zéro'}</button>
        </div>
      </form>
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
