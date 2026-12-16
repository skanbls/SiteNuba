/**
 * Sorties de stock (migration 0040) : commandes Mijote et menus des prestations sortent leurs ingrédients
 * du stock une fois le jour terminé ; stock_outlook() dit ce qui sortira les prochains jours.
 * Ici : la prévision pour Stocks et Commandes, et l'écriture des quantités.
 */
import type { Product } from './types';

export type OutSource = 'mijote' | 'prestation' | 'vente';
export interface OutlookBy { label: string; day: string; source: OutSource; qty: number }
export interface OutlookProduct { id: string; qty: number; by: OutlookBy[] }
export interface OutlookSource { source: OutSource; ref: string; day: string; label: string }
/** Un ingrédient des fiches sans produit du stock : unité de base (g, ml, piece) et quantité. */
export interface Unlinked { ingredient: string; unit: string; qty: number; labels: string[] }
export interface OutProblem { ingredient: string | null; unit?: string | null; text: string; labels: string[] }
export interface Outlook {
  from: string; to: string; out_from: string | null; moved: number;
  sources: OutlookSource[]; products: OutlookProduct[]; unlinked: Unlinked[]; problems: OutProblem[];
}
/** Ligne de event_stock_needs : ce que sortira le menu d'une prestation. */
export interface EventNeed {
  ingredient: string | null; unit: string | null; qty: number | null; product_id: string | null; stock_qty: number | null;
  state: 'ok' | 'ignore' | 'sans_produit' | 'unite' | 'fiche'; problem: string | null;
}
export interface StockLink { ingredient_key: string; ingredient: string; product_id: string | null; per_unit: number | null; per_base: '' | Base }
export interface StockMove { id: number; product_id: string; delta: number; quantity_after: number; reason: string; note: string; done_by: string | null; done_at: string }
export interface MenuLineIn { source: 'carte' | 'saveurs_nomades' | 'comptoir'; kind: '' | 'plat' | 'boisson' | 'preparation'; name: string; qty: number }

export type Base = 'g' | 'ml' | 'piece';
export const BASE_LABEL: Record<Base, string> = { g: 'g', ml: 'ml', piece: 'pièces' };

export const MOVE_LABEL: Record<string, string> = {
  ajustement: 'Ajusté', inventaire: 'Inventaire', reception: 'Livraison', perte: 'Perte',
  mijote: 'Commande Mijote', prestation: 'Prestation', vente: 'Ventes',
};

const nf = (max: number) => new Intl.NumberFormat('fr-FR', { maximumFractionDigits: max });

/** Quantité des fiches, lisible : 2,4 kg, 750 ml, 1,5 L, 12 pièces. */
export function fmtBase(qty: number, unit: string): string {
  if (unit === 'g') return qty >= 1000 ? `${nf(2).format(qty / 1000)} kg` : `${nf(0).format(qty)} g`;
  if (unit === 'ml') return qty >= 1000 ? `${nf(2).format(qty / 1000)} L` : `${nf(0).format(qty)} ml`;
  if (unit === 'piece') return `${nf(1).format(qty)} ${qty > 1 ? 'pièces' : 'pièce'}`;
  return `${nf(2).format(qty)} ${unit}`.trim();
}

/** Quantité dans l'unité du produit : 2,18 kg, 0,83 fût. */
export const fmtStock = (qty: number, unit: string) => `${nf(2).format(qty)}${unit ? ` ${unit}` : ''}`;

/**
 * Unité de base d'une unité du stock, comme _ubase() dans la base : g, ml, piece, ou vide si on ne la
 * connaît pas (fût, carton, bidon 5 L…).
 */
export function baseOf(unit: string): '' | Base {
  const u = unit.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim().replace(/s$/, '');
  if (['g', 'gr', 'gramme', 'kg', 'kilo', 'mg'].includes(u)) return 'g';
  if (['ml', 'cl', 'dl', 'l', 'litre'].includes(u)) return 'ml';
  if (['piece', 'pc', 'u', 'unite', 'portion'].includes(u)) return 'piece';
  return '';
}

/** Faut-il dire combien de g, ml ou pièces vaut une unité du produit ? */
export function needsEquivalence(need: string, productUnit: string): boolean {
  const b = baseOf(productUnit);
  if (b !== '' && b === need) return false;
  if (need === 'piece' && b === '' && (productUnit.trim() === '' || /^(bouteille|canette|can|boite|boîte|pot|sachet|brique|bocal|flacon|tube|barquette|botte|bouquet|poche)s?\b/i.test(productUnit.trim()))) return false;
  return true;
}

/**
 * Le produit avec ce qui va sortir : stock attendu, bas avant la fin de la période, quantité à commander
 * (la quantité à retrouver après la commande, plus ce qui va sortir, moins ce qu'il y a).
 */
export function forecast(p: Pick<Product, 'quantity' | 'threshold' | 'target'>, need: number) {
  const after = p.quantity - need;
  const low = (p.threshold > 0 && after < p.threshold) || (need > 0 && after < 0);
  const base = p.target ?? p.threshold * 2;
  return { after, low, toOrder: Math.max(1, Math.ceil(base + need - p.quantity - 1e-9)) };
}

/** Ce qui va sortir, par produit. */
export const needsById = (o: Outlook | undefined) => new Map((o?.products ?? []).map((p) => [p.id, p]));
