/** Ventes Zelty sorties du stock (migration 0052) : textes de l'écran Stocks. */
import type { MenuKind } from './carte';

export type SaleState = 'fiche' | 'produit' | 'ignore' | 'a_relier';
export interface SaleArticle {
  key: string; name: string; kind: 'dish' | 'menu' | 'option'; qty: number; last_day: string | null;
  menu_kind: MenuKind | null; menu_name: string | null; product_id: string | null; per_sale: number | null;
  ignored: boolean; auto: boolean; state: SaleState; problems: string[];
}
export interface SalesOverview {
  seen: boolean; last_read: string | null; from: string;
  days: { day: string; qty: number }[];
  articles: SaleArticle[];
  unlinked: { ingredient: string; unit: string; labels: string[] }[];
  moved: number;
  /** 0053 : les jours depuis la remise à zéro lus sans les articles, relus tout seuls. */
  unread?: string[];
}

const nf = new Intl.NumberFormat('fr-FR', { maximumFractionDigits: 2 });
const KIND_LABEL: Record<MenuKind, string> = { plat: 'plat', boisson: 'boisson', preparation: 'préparation' };

/** À quoi un article est relié, en une ligne. */
export function linkText(a: SaleArticle, product?: { name: string; unit: string }): string {
  if (a.state === 'ignore') return 'Pas suivi en stock';
  if (a.state === 'fiche') return `Fiche ${KIND_LABEL[a.menu_kind ?? 'plat']} « ${a.menu_name} » : une portion par vente`;
  if (a.state === 'produit') {
    const q = a.per_sale ?? 1;
    return product ? `${product.name} : ${nf.format(q)}${product.unit ? ` ${product.unit}` : ''} par vente` : 'Produit retiré du stock';
  }
  return a.kind === 'menu' ? 'Formule sans le détail de ses plats : relie-la à une fiche, ou « pas suivi »' : 'Pas encore relié : ne sort pas du stock';
}

/** « 12 vendus » sur la période. */
export const soldText = (n: number) => `${nf.format(n)} vendu${n > 1 ? 's' : ''}`;

/** Articles vendus par jour : « Aujourd'hui 80 · hier 245 · 29/12 230 ». */
export function daysText(days: { day: string; qty: number }[], today: string): string {
  const y = new Date(`${today}T12:00:00Z`);
  y.setUTCDate(y.getUTCDate() - 1);
  const yesterday = y.toISOString().slice(0, 10);
  return days.slice(0, 3).map((d) => {
    const label = d.day === today ? 'aujourd\'hui' : d.day === yesterday ? 'hier' : `${d.day.slice(8, 10)}/${d.day.slice(5, 7)}`;
    return `${label} ${nf.format(d.qty)}`;
  }).join(' · ').replace(/^./, (c) => c.toUpperCase());
}

/** Les articles à relier d'abord (les plus vendus en tête), puis les autres. */
export function splitArticles(list: SaleArticle[]) {
  return { todo: list.filter((a) => a.state === 'a_relier'), done: list.filter((a) => a.state !== 'a_relier') };
}

/** Les jours lus avant la fonction qui rend les articles (0053) : « 31/12 et 01/01 ». */
export function unreadText(days: string[]): string {
  const d = days.map((x) => `${x.slice(8, 10)}/${x.slice(5, 7)}`);
  const list = d.length > 1 ? `${d.slice(0, -1).join(', ')} et ${d[d.length - 1]}` : d[0] ?? '';
  return `Ventes du ${list} pas encore sorties du stock : l'appli relit ${d.length > 1 ? 'ces jours' : 'ce jour'} avec le détail des articles, tout seule, dans l'heure.`;
}
