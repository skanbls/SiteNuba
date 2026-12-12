import { describe, expect, it } from 'vitest';
import { Carte, plan, type MenuItem, type MenuLine } from './carte';
import { asText, dishKey, groups, ingredients, prepKey, rawKey, tasks, wantsOf } from './prodNuba';

/* Une petite carte inventée. */
const item = (p: Partial<MenuItem> & Pick<MenuItem, 'kind' | 'name'>): MenuItem => ({
  position: 1, category: '', status: 'OK', portions: 1, sale_price: null, vat: null, allergens: '',
  yield_qty: null, yield_unit: '', recipe_unit: '', used_in: '', ...p,
});
const line = (p: Partial<MenuLine> & Pick<MenuLine, 'kind' | 'recipe' | 'ingredient' | 'position'>): MenuLine => ({
  quantity: null, unit: 'g', loss: 0, gross: null, supplier: '', allergens: '', to_check: '', ...p,
});
const carte = new Carte([
  item({ kind: 'plat', name: 'Houmous essai', position: 1, portions: 4 }),
  item({ kind: 'boisson', name: 'Citronnade essai', position: 2 }),
  item({ kind: 'preparation', name: 'Tahiné essai (maison)', position: 3, yield_qty: 1, yield_unit: 'kg', recipe_unit: 'g' }),
], [
  line({ kind: 'plat', recipe: 'Houmous essai', position: 1, ingredient: 'Pois chiches', quantity: 400, supplier: 'Grossiste' }),
  line({ kind: 'plat', recipe: 'Houmous essai', position: 2, ingredient: 'Tahiné essai (maison)', quantity: 100 }),
  line({ kind: 'plat', recipe: 'Houmous essai', position: 3, ingredient: 'Citron', quantity: 1, unit: 'pièce', supplier: 'Primeur' }),
  line({ kind: 'boisson', recipe: 'Citronnade essai', position: 4, ingredient: 'Citron', quantity: 1, unit: 'pièce', supplier: 'Primeur' }),
  line({ kind: 'preparation', recipe: 'Tahiné essai (maison)', position: 5, ingredient: 'Sésame', quantity: 1000, supplier: 'Grossiste' }),
]);
const PRODUCTS = [
  { key: 'pois chiches', name: 'Pois chiches', category: 'EPICERIE', supplier: 'Épicerie du coin', unit: 'kg', label: '' },
  { key: 'citron', name: 'Citron', category: 'FRUITS / LEGUMES', supplier: 'Primeur Martin', unit: 'pièce', label: 'Citron jaune' },
];

describe('production du jour Nuba', () => {
  const needs = [
    { kind: 'plat' as const, name: 'Houmous essai', qty: 40, ready: 8, note: '' },
    { kind: 'boisson' as const, name: 'Citronnade essai', qty: 10, ready: 0, note: '' },
    { kind: 'preparation' as const, name: 'Tahiné essai (maison)', qty: 0, ready: 0.5, note: 'reste d\'hier' },
  ];
  const p = plan(carte, wantsOf(needs));

  it('dit ce qu\'il reste à faire, déjà prêt retiré', () => {
    expect(p.dishes.map((d) => [d.item.name, d.make])).toEqual([['Houmous essai', 32], ['Citronnade essai', 10]]);
    // 32 portions : 800 g de tahiné, 500 g prêts → 300 g à faire.
    expect(p.preps.map((x) => [x.item.name, x.qty, x.ready, x.make])).toEqual([['Tahiné essai (maison)', 800, 500, 300]]);
    expect(tasks(p)).toEqual([prepKey('Tahiné essai (maison)'), dishKey('plat', 'Houmous essai'), dishKey('boisson', 'Citronnade essai')]);
    expect(tasks(plan(carte, [{ kind: 'plat', name: 'Houmous essai', qty: 4, ready: 4 }]))).toEqual([]);
  });

  it('range les ingrédients par famille ou par fournisseur de PRIX INGREDIENTS', () => {
    const rows = ingredients(p.raw, PRODUCTS);
    const by = Object.fromEntries(rows.map((r) => [r.ingredient, [r.gross, r.family, r.buyer]]));
    expect(by['Pois chiches']).toEqual([3200, 'Épicerie', 'Épicerie du coin']);
    expect(by.Citron).toEqual([18, 'Fruits et légumes', 'Primeur Martin']);     // 8 + 10 pièces
    expect(by['Sésame']).toEqual([300, 'Sans famille', 'Grossiste']);          // pas dans la mercuriale : fournisseur de la fiche
    expect(groups(rows, 'family').map(([g]) => g)).toEqual(['Fruits et légumes', 'Épicerie', 'Sans famille']);
    expect(groups(rows, 'supplier').map(([g]) => g)).toEqual(['Épicerie du coin', 'Grossiste', 'Primeur Martin']);
    expect(rawKey(rows[0])).toMatch(/^ingredient\|/);
  });

  it('écrit la journée en texte, sans ce qui est coché', () => {
    const rows = ingredients(p.raw, PRODUCTS);
    const t = asText('Production du mardi', p, rows, 'family', new Set([dishKey('boisson', 'Citronnade essai'), rawKey(rows.find((r) => r.ingredient === 'Sésame')!)]));
    expect(t.replace(/\s/g, ' ')).toContain('- Tahiné essai (maison) : 300 g');
    expect(t).toContain('- Houmous essai : 32 portions');
    expect(t).not.toContain('Citronnade');
    expect(t).not.toContain('Sésame');
    expect(t).toContain('Fruits et légumes :');
  });
});
