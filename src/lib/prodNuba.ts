/**
 * Production du jour de la cuisine Nuba (migration 0036) : à partir des besoins écrits par la cheffe,
 * ce qu'il faut faire et les ingrédients à sortir, rangés par famille ou par fournisseur comme la liste
 * de courses Mijote. Le calcul des quantités est celui de la carte (`plan` dans carte.ts).
 */
import { fmtAmount, type MenuKind, type Plan, type RawNeed, type Want } from './carte';
import type { MercProduct } from './deliveries';
import { familyOf, familyRank, norm } from './production';

export interface NeedRow { kind: MenuKind; name: string; qty: number; ready: number; note: string }

/** Les besoins écrits, pour le calcul. */
export const wantsOf = (needs: NeedRow[]): Want[] => needs.map((n) => ({ kind: n.kind, name: n.name, qty: Number(n.qty) || 0, ready: Number(n.ready) || 0 }));

/** Repères des cases à cocher (gardés en base, 200 caractères au plus). */
export const prepKey = (name: string) => `preparation|${norm(name)}`.slice(0, 200);
export const dishKey = (kind: MenuKind, name: string) => `${kind}|${norm(name)}`.slice(0, 200);
export const rawKey = (r: Pick<RawNeed, 'ingredient' | 'unit'>) => `ingredient|${norm(r.ingredient)}|${r.unit}`.slice(0, 200);

/** Ce qu'il y a à faire dans la journée : préparations et plats dont il reste quelque chose à faire. */
export function tasks(p: Plan): string[] {
  return [
    ...p.preps.filter((x) => x.make > 1e-9).map((x) => prepKey(x.item.name)),
    ...p.dishes.filter((d) => d.make > 1e-9).map((d) => dishKey(d.item.kind, d.item.name)),
  ];
}

export interface IngredientRow extends RawNeed { key: string; family: string; buyer: string }

/** Les ingrédients, avec la famille et le fournisseur de PRIX INGREDIENTS quand on les y retrouve. */
export function ingredients(raw: RawNeed[], products: MercProduct[]): IngredientRow[] {
  const byName = new Map<string, MercProduct>();
  for (const m of products) {
    byName.set(norm(m.name), m);
    if (m.label) byName.set(norm(m.label), m);
  }
  return raw.map((r) => {
    const m = byName.get(norm(r.ingredient));
    return { ...r, key: rawKey(r), family: familyOf(m?.category ?? ''), buyer: m?.supplier || r.supplier || 'Sans fournisseur' };
  });
}

/** Groupes de la liste, dans l'ordre d'un passage en réserve ou chez les fournisseurs. */
export function groups(rows: IngredientRow[], by: 'family' | 'supplier'): [string, IngredientRow[]][] {
  const of = (r: IngredientRow) => (by === 'family' ? r.family : r.buyer);
  const names = Array.from(new Set(rows.map(of))).sort((a, b) => (by === 'family' ? familyRank(a) - familyRank(b) : (a === 'Sans fournisseur' ? 1 : 0) - (b === 'Sans fournisseur' ? 1 : 0)) || a.localeCompare(b, 'fr'));
  return names.map((g) => [g, rows.filter((r) => of(r) === g).sort((a, b) => a.ingredient.localeCompare(b.ingredient, 'fr'))]);
}

const fr = (v: number) => v.toLocaleString('fr-FR', { maximumFractionDigits: 2 });

/** La journée en texte, pour un message ou une impression. Ce qui est coché n'y est pas. */
export function asText(title: string, p: Plan, rows: IngredientRow[], by: 'family' | 'supplier', done: Set<string>): string {
  const out = [title];
  const preps = p.preps.filter((x) => x.make > 1e-9 && !done.has(prepKey(x.item.name)));
  const dishes = p.dishes.filter((d) => d.make > 1e-9 && !done.has(dishKey(d.item.kind, d.item.name)));
  if (preps.length) out.push('', 'Préparations maison à faire :', ...preps.map((x) => `- ${x.item.name} : ${fmtAmount(x.make, x.unit)}`));
  if (dishes.length) out.push('', 'Plats et boissons :', ...dishes.map((d) => `- ${d.item.name} : ${fr(d.make)} portion${d.make > 1 ? 's' : ''}`));
  const left = rows.filter((r) => !done.has(r.key));
  if (left.length) {
    out.push('', 'Ingrédients à sortir :');
    for (const [g, list] of groups(left, by)) out.push('', `${g} :`, ...list.map((r) => `- ${r.ingredient} : ${fmtAmount(r.gross, r.unit, r.prefer)}`));
  }
  if (p.issues.length) out.push('', 'À compléter dans la mercuriale :', ...p.issues.map((x) => `- ${x}`));
  return out.join('\n');
}
