import { describe, expect, it } from 'vitest';
import { daysText, linkText, soldText, splitArticles, unreadText, type SaleArticle } from './sales';

const a = (over: Partial<SaleArticle>): SaleArticle => ({
  key: 'z:d:1', name: 'Burger test', kind: 'dish', qty: 3, last_day: '2026-12-30', menu_kind: null, menu_name: null,
  product_id: null, per_sale: null, ignored: false, auto: false, state: 'a_relier', problems: [], ...over,
});

describe('ventes Zelty', () => {
  it('dit à quoi chaque article est relié', () => {
    expect(linkText(a({ state: 'fiche', menu_kind: 'plat', menu_name: 'Burger test' }))).toBe('Fiche plat « Burger test » : une portion par vente');
    expect(linkText(a({ state: 'produit', product_id: 'p', per_sale: 0.5 }), { name: 'Soda test', unit: 'bouteille' })).toBe('Soda test : 0,5 bouteille par vente');
    expect(linkText(a({ state: 'produit', product_id: 'p' }))).toBe('Produit retiré du stock');
    expect(linkText(a({ state: 'ignore', ignored: true }))).toBe('Pas suivi en stock');
    expect(linkText(a({}))).toBe('Pas encore relié : ne sort pas du stock');
    expect(linkText(a({ kind: 'menu' }))).toMatch(/^Formule sans le détail/);
  });
  it('compte par jour et trie', () => {
    expect(daysText([{ day: '2026-12-31', qty: 80 }, { day: '2026-12-30', qty: 245.5 }, { day: '2026-12-29', qty: 230 }, { day: '2026-12-28', qty: 1 }], '2026-12-31'))
      .toBe('Aujourd\'hui 80 · hier 245,5 · 29/12 230');
    expect(daysText([{ day: '2026-12-30', qty: 2 }], '2026-12-31')).toBe('Hier 2');
    expect(soldText(1)).toBe('1 vendu');
    expect(soldText(12)).toBe('12 vendus');
    const s = splitArticles([a({ key: '1' }), a({ key: '2', state: 'fiche' })]);
    expect(s.todo.map((x) => x.key)).toEqual(['1']);
    expect(s.done.map((x) => x.key)).toEqual(['2']);
  });
});

describe('jours à relire', () => {
  it('nomme les jours lus sans les articles', () => {
    expect(unreadText(['2026-12-31', '2027-01-01'])).toBe("Ventes du 31/12 et 01/01 pas encore sorties du stock : l'appli relit ces jours avec le détail des articles, tout seule, dans l'heure.");
    expect(unreadText(['2027-01-01'])).toBe("Ventes du 01/01 pas encore sorties du stock : l'appli relit ce jour avec le détail des articles, tout seule, dans l'heure.");
  });
});
