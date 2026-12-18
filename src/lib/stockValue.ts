/**
 * Valeur du stock et inventaire juste (migration 0044). Le prix d'un produit est le dernier payé (bon de livraison
 * validé), sinon celui de la mercuriale ou de la fiche. À l'inventaire, on compte dans l'unité qu'on a sous les yeux
 * (bouteilles de 70 cl, colis de 4, grammes) ; l'appli ramène le compte à l'unité du stock (kg, L, pièce), et signale
 * un compte qui paraît faux avant de l'enregistrer.
 */
import type { Product } from './types';
import { plural } from './deliveries';

type P = Pick<Product, 'unit' | 'quantity' | 'unit_price' | 'threshold' | 'target'> &
  Partial<Pick<Product, 'last_price' | 'pack_size' | 'pack_name' | 'unit_size' | 'unit_name'>>;

const nf = (max: number) => new Intl.NumberFormat('fr-FR', { maximumFractionDigits: max });
const euro = (v: number) => v.toLocaleString('fr-FR', { style: 'currency', currency: 'EUR', maximumFractionDigits: 0 });
const key = (u: string) => u.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();

/** Le prix d'une unité du stock : le dernier payé, sinon la mercuriale ou la fiche. */
export const stockPrice = (p: P) => (p.last_price && p.last_price > 0 ? p.last_price : p.unit_price || 0);
/** La valeur du stock des produits suivis. */
export const stockTotal = (list: (P & { active: boolean })[]) => list.reduce((t, p) => t + (p.active && p.quantity > 0 ? p.quantity * stockPrice(p) : 0), 0);

// Les poids et volumes, dans la plus petite unité (g, ml) : pour passer de l'une à l'autre.
const SCALE: Record<string, [string, number]> = {
  mg: ['g', 0.001], g: ['g', 1], gr: ['g', 1], gramme: ['g', 1], grammes: ['g', 1], kg: ['g', 1000], kilo: ['g', 1000], kilos: ['g', 1000], kgs: ['g', 1000],
  ml: ['ml', 1], cl: ['ml', 10], dl: ['ml', 100], l: ['ml', 1000], litre: ['ml', 1000], litres: ['ml', 1000],
};
const scale = (u: string) => SCALE[key(u)] ?? null;
/** Un stock compté en kg ou en L (comme la famille « kg » ou « L » de _unit_class() dans la base). */
export const isWeightOrVolume = (unit: string) => { const s = scale(unit); return !!s && s[1] >= 1000; };

/** « 70 cl », « 30 L », « 500 g » : la taille d'un contenant, dans l'unité la plus parlante. */
export function sizeText(size: number, unit: string): string {
  const s = scale(unit);
  if (!s) return `${nf(3).format(size)} ${unit}`;
  const base = size * s[1];
  if (s[0] === 'ml') return base < 1000 ? `${nf(1).format(base / 10)} cl` : `${nf(2).format(base / 1000)} L`;
  return base < 1000 ? `${nf(0).format(base)} g` : `${nf(3).format(base / 1000)} kg`;
}

export interface CountOption { key: string; label: string; factor: number }

/**
 * Les unités proposées à l'inventaire, avec ce que vaut une unité comptée dans l'unité du stock : l'unité du stock,
 * le contenant (bouteilles de 70 cl), le colis (paquets de 4), et g ou cl pour un stock en kg ou en L. La première est
 * celle proposée d'abord : le contenant s'il est connu, sinon l'unité du stock.
 */
export function countOptions(p: P): CountOption[] {
  const unit = p.unit || 'unité';
  const own: CountOption = { key: 'unit', label: unit, factor: 1 };
  const out: CountOption[] = [];
  if (p.unit_size && p.unit_size > 0 && p.unit_size !== 1) {
    out.push({ key: 'size', label: `${plural(p.unit_name || 'bouteille', 2)} de ${sizeText(p.unit_size, unit)}`, factor: p.unit_size });
  }
  out.push(own);
  if (p.pack_size && p.pack_size > 0 && p.pack_size !== 1) {
    out.push({ key: 'pack', label: `${plural(p.pack_name || 'colis', 2)} de ${nf(3).format(p.pack_size)} ${plural(unit, p.pack_size)}`, factor: p.pack_size });
  }
  const s = scale(unit);
  if (s) {
    const alt = s[0] === 'g' ? ['g', 'kg'] : ['cl', 'L'];
    for (const a of alt) {
      const f = scale(a)![1] / s[1];
      if (f !== 1) out.push({ key: a, label: a, factor: f });
    }
  }
  return out;
}

/** Ce que vaut un compte dans l'unité du stock (arrondi au millième, comme la base). */
export const toStock = (count: number, factor: number) => Math.round(count * factor * 1000) / 1000;

/**
 * Un compte qui paraît faux, en mots simples (vide : rien à dire). Plus de 1 000 € pour un produit, des grammes
 * comptés comme des kg, ou plus de vingt fois ce qu'on a d'habitude (seuil, quantité voulue, colis, stock actuel).
 */
export function countWarning(p: P, next: number): string {
  if (!(next > 0)) return '';
  const price = stockPrice(p);
  const value = next * price;
  const unit = p.unit || 'unité';
  const said = `${nf(3).format(next)} ${plural(unit, next)}`;
  if (isWeightOrVolume(unit) && next >= 200 && value >= 300) {
    return `${said}, soit ${euro(value)} : n'aurais-tu pas compté en ${scale(unit)![0] === 'g' ? 'grammes' : 'cl ou ml'} ?`;
  }
  if (price > 0 && value >= 1000) return `${said}, soit ${euro(value)} de stock pour ce seul produit.`;
  const usual = Math.max(p.threshold || 0, p.target || 0, p.pack_size || 0, p.unit_size || 0, p.quantity || 0);
  if (usual > 0 && next > usual * 20 && (value >= 150 || (price === 0 && next >= 100))) {
    return `${said} : plus de vingt fois d'habitude (${nf(3).format(usual)}).`;
  }
  return '';
}

/** D'où vient le prix d'un produit, pour la valeur du stock. */
export function priceFromText(from: 'bon' | 'mercuriale' | 'fiche', at?: string | null): string {
  if (from === 'bon') return at ? `dernier bon, le ${at.slice(8, 10)}/${at.slice(5, 7)}` : 'dernier bon';
  return from === 'mercuriale' ? 'mercuriale' : 'prix de la fiche';
}

/**
 * La contenance tapée dans la fiche d'un produit (« 70 cl », « 30 L », « 500 g », « 0,7 »), dans l'unité du stock.
 * Vide : null ; illisible ou d'une autre famille (des g pour un stock en L) : NaN.
 */
export function parseSize(text: string, unit: string): number | null {
  const t = text.trim().replace(/\s+/g, ' ');
  if (!t) return null;
  const m = /^(\d+(?:[.,]\d+)?) ?([a-zA-Z]*)$/.exec(t);
  if (!m) return NaN;
  const v = Number(m[1].replace(',', '.'));
  if (!m[2]) return v > 0 ? v : NaN;
  const from = scale(m[2]);
  const to = scale(unit);
  if (!from || !to || from[0] !== to[0]) return NaN;
  const r = Math.round(((v * from[1]) / to[1]) * 1000) / 1000;
  return r > 0 ? r : NaN;
}

/** Ce que renvoie stock_check() : la valeur du stock produit par produit, et les réceptions corrigées (0044). */
export interface CheckProduct {
  id: string; name: string; unit: string; quantity: number; price: number; price_from: 'bon' | 'mercuriale' | 'fiche'; price_at: string | null;
  value: number; flag: 'grams' | 'high' | 'usual' | null; usual: number | null; unit_size: number | null; unit_name: string | null;
  pack_size: number | null; pack_name: string | null; suggest: number | null;
  move: { delta: number; reason: string; note: string; at: string; by: string | null } | null;
}
export interface CheckRepair {
  product_id: string; product: string; unit: string; before_qty: number; before_unit: string; after_qty: number | null; after_unit: string | null;
  moved: number | null; done: boolean; supplier: string; bl_number: string; day: string | null;
}
export interface StockCheck { total: number; products: CheckProduct[]; repairs: CheckRepair[] }

/** Pourquoi une quantité paraît fausse, en mots simples. */
export function flagText(p: Pick<CheckProduct, 'flag' | 'unit' | 'usual'>): string {
  if (p.flag === 'grams') return scale(p.unit)?.[0] === 'ml' ? 'Ressemble à des cl ou des ml comptés en L' : 'Ressemble à des grammes comptés en kg';
  if (p.flag === 'high') return 'Plus de 1 000 € pour ce seul produit';
  if (p.flag === 'usual') return `Plus de dix fois d'habitude (${nf(3).format(p.usual ?? 0)} ${p.unit})`;
  return '';
}
