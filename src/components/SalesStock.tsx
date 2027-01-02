import { useMemo, useState, type FormEvent } from 'react';
import { Chips, Field, Section, Sheet, Spinner, useToast } from './ui';
import { useMenuItems, useRefresh } from '../lib/data';
import { frError, supabase } from '../lib/supabase';
import type { Product } from '../lib/types';
import type { MenuKind } from '../lib/carte';
import { BASE_LABEL, type Base } from '../lib/stockOut';
import { daysText, linkText, soldText, splitArticles, unreadText, type SaleArticle, type SalesOverview } from '../lib/sales';
import { fmtDateShort, fmtTime } from '../lib/time';
import { serviceDay } from '../lib/planningHours';

/** Ventes Zelty (0052) : ce qui sort du stock à chaque vente, et les articles à relier. */
export function SalesSection({ sales, editor, products, onLink }: {
  sales: SalesOverview; editor: boolean; products: Product[];
  onLink: (x: { ingredient: string; unit: string }) => void;
}) {
  const [edit, setEdit] = useState<SaleArticle | null>(null);
  const [showDone, setShowDone] = useState(false);
  const byId = useMemo(() => new Map(products.map((p) => [p.id, p])), [products]);
  const { todo, done } = splitArticles(sales.articles);
  const today = serviceDay(new Date().toISOString());
  return (
    <Section title="Ventes Zelty">
      {!sales.seen ? (
        <p className="note" data-testid="sales-wait">
          Les ventes du restaurant sortiront du stock dès que la fonction « caisse » lira les articles vendus.
          {editor ? ' Le gérant recolle son code une fois : Administration, Caisse automatique, « Réglages », « Copier le code ».' : ''}
        </p>
      ) : (
        <>
          <p className="note">
            Chaque vente sort du stock les ingrédients de sa fiche technique, environ une heure après. Après un inventaire, seules les ventes réglées après le comptage comptent.
            {sales.last_read ? ` Dernière lecture : ${fmtDateShort(sales.last_read.slice(0, 10))} à ${fmtTime(sales.last_read)}.` : ''}
          </p>
          <div className="list" data-testid="sales-days">
            <div className="row"><span className="grow"><span className="t">Articles vendus</span>
              <span className="sub">{sales.days.length ? daysText(sales.days, today) : 'Aucune vente lue ces derniers jours.'}</span></span></div>
          </div>
          {(sales.unread ?? []).length > 0 && <p className="note" data-testid="sales-unread">{unreadText(sales.unread ?? [])}</p>}
        </>
      )}
      {todo.length > 0 && (
        <div className="list" data-testid="sales-todo">
          <div className="row"><span className="grow"><span className="t">À relier ({todo.length})</span>
            <span className="sub">{editor ? 'Dis à quoi correspond chaque article : sa fiche technique, un produit du stock, ou « pas suivi ».' : 'Le gérant ou un responsable des stocks les relie.'}</span></span></div>
          {todo.map((a) => (
            <div className="row wrap" key={a.key} data-sale={a.name}>
              <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{a.name}</span><span className="sub">{soldText(a.qty)} · {linkText(a)}</span></span>
              {editor && <button type="button" className="btn sm" aria-label={`Relier ${a.name}`} onClick={() => setEdit(a)}>Relier</button>}
            </div>
          ))}
        </div>
      )}
      {sales.unlinked.length > 0 && (
        <div className="list" data-testid="sales-unlinked">
          <div className="row"><span className="grow"><span className="t">Ingrédients vendus sans produit du stock ({sales.unlinked.length})</span>
            <span className="sub">Ils ne sortent pas du stock tant qu'ils ne sont pas reliés à un produit.</span></span></div>
          {sales.unlinked.map((u) => (
            <div className="row wrap" key={`${u.ingredient}|${u.unit}`} data-sale-unlinked={u.ingredient}>
              <span className="grow"><span className="t" style={{ fontWeight: 500 }}>{u.ingredient}</span><span className="sub">En {BASE_LABEL[u.unit as Base] ?? u.unit} dans les fiches · {u.labels.slice(0, 3).join(', ')}{u.labels.length > 3 ? '…' : ''}</span></span>
              {editor && <button type="button" className="btn sm" aria-label={`Relier ${u.ingredient}`} onClick={() => onLink({ ingredient: u.ingredient, unit: u.unit })}>Relier</button>}
            </div>
          ))}
        </div>
      )}
      {done.length > 0 && (
        <div className="list" data-testid="sales-done">
          <button type="button" className="row" style={{ width: '100%', textAlign: 'left', background: 'none', border: 0, cursor: 'pointer' }} aria-expanded={showDone} onClick={() => setShowDone(!showDone)}>
            <span className="grow"><span className="t">Articles reliés ({done.length})</span><span className="sub">{showDone ? 'Touche pour masquer' : 'Touche pour voir à quoi chacun est relié'}</span></span>
          </button>
          {showDone && done.map((a) => {
            const p = a.product_id ? byId.get(a.product_id) : undefined;
            return (
              <div className="row wrap" key={a.key} data-sale={a.name}>
                <span className="grow">
                  <span className="t" style={{ fontWeight: 500 }}>{a.name}</span>
                  <span className="sub">{soldText(a.qty)} · {linkText(a, p)}{a.auto ? ' (relié tout seul)' : ''}</span>
                  {a.problems.length > 0 && <span className="sub" style={{ color: 'var(--bad, #8B3E3B)' }}>{a.problems.slice(0, 2).join(' · ')}</span>}
                </span>
                {editor && <button type="button" className="btn sm" aria-label={`Changer ${a.name}`} onClick={() => setEdit(a)}>Changer</button>}
              </div>
            );
          })}
        </div>
      )}
      {edit && <SaleLinkSheet article={edit} products={products} onClose={() => setEdit(null)} />}
    </Section>
  );
}

type Target = 'fiche' | 'produit' | 'ignore';
const KINDS: [MenuKind, string][] = [['plat', 'Plats'], ['boisson', 'Boissons'], ['preparation', 'Préparations']];

function SaleLinkSheet({ article, products, onClose }: { article: SaleArticle; products: Product[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const items = useMenuItems(true);
  const [target, setTarget] = useState<Target>(article.state === 'produit' ? 'produit' : article.state === 'ignore' ? 'ignore' : 'fiche');
  const [fiche, setFiche] = useState(article.menu_name ? `${article.menu_kind}|${article.menu_name}` : '');
  const [product, setProduct] = useState(article.product_id ?? '');
  const [per, setPer] = useState(article.per_sale != null ? String(article.per_sale).replace('.', ',') : '1');
  const [busy, setBusy] = useState(false);
  const active = useMemo(() => products.filter((p) => p.active).sort((a, b) => a.name.localeCompare(b.name, 'fr')), [products]);
  const unit = active.find((p) => p.id === product)?.unit ?? '';
  const perNum = Number(per.replace(',', '.'));
  const ok = target === 'ignore' || (target === 'fiche' && !!fiche) || (target === 'produit' && !!product && perNum > 0);

  async function save(e: FormEvent) {
    e.preventDefault();
    if (!ok) return;
    setBusy(true);
    const [kind, ...rest] = fiche.split('|');
    const { error } = await supabase.rpc('set_sale_article', {
      p_key: article.key, p_target: target,
      p_menu_kind: target === 'fiche' ? kind : null, p_menu_name: target === 'fiche' ? rest.join('|') : null,
      p_product: target === 'produit' ? product : null, p_per_sale: target === 'produit' ? perNum : null,
    });
    setBusy(false);
    if (error) return toast(frError(error), 'bad');
    await refresh('products');
    toast(target === 'ignore' ? `« ${article.name} » : pas suivi en stock` : `« ${article.name} » relié : ses ventes sortent du stock`);
    onClose();
  }

  return (
    <Sheet title={`Relier « ${article.name} »`} onClose={onClose}>
      <form onSubmit={save}>
        <p className="note">{soldText(article.qty)} ces 7 derniers jours. À chaque vente, ce qui est relié sort du stock.</p>
        <Chips value={target} options={[['fiche', 'Une fiche technique'], ['produit', 'Un produit du stock'], ['ignore', 'Pas suivi']]} onChange={setTarget} label="Relier à" />
        {target === 'fiche' && (
          <Field label="Fiche technique (une portion par vente)">
            <select className="in" id="sale-fiche" value={fiche} onChange={(e) => setFiche(e.target.value)}>
              <option value="">{items.isLoading ? 'Chargement…' : 'Choisis une fiche'}</option>
              {KINDS.map(([k, label]) => (
                <optgroup key={k} label={label}>
                  {(items.data ?? []).filter((i) => i.kind === k).sort((a, b) => a.name.localeCompare(b.name, 'fr')).map((i) => (
                    <option key={`${k}|${i.name}`} value={`${k}|${i.name}`}>{i.name}</option>
                  ))}
                </optgroup>
              ))}
            </select>
          </Field>
        )}
        {target === 'produit' && (
          <>
            <Field label="Produit du stock">
              <select className="in" id="sale-product" value={product} onChange={(e) => setProduct(e.target.value)}>
                <option value="">Choisis un produit</option>
                {active.map((p) => <option key={p.id} value={p.id}>{p.name}{p.unit ? ` (${p.unit})` : ''}</option>)}
              </select>
            </Field>
            <Field label={`Quantité sortie à chaque vente${unit ? ` (en ${unit})` : ''}`}>
              <input className="in num" id="sale-per" inputMode="decimal" value={per} onChange={(e) => setPer(e.target.value)} />
            </Field>
          </>
        )}
        {target === 'ignore' && <p className="note">Rien ne sort du stock quand cet article est vendu (un service, un café offert, une formule dont les plats sont déjà comptés…).</p>}
        <div className="acts">
          <button type="button" className="btn" onClick={onClose}>Annuler</button>
          <button type="submit" className="btn pri" disabled={busy || !ok}>{busy ? <Spinner /> : 'Enregistrer'}</button>
        </div>
      </form>
    </Sheet>
  );
}
