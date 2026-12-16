import { describe, expect, it } from 'vitest';
import { autoState, fmtLeft, isFee, lineFlags, linesTotal, prodKey, scanErrorText, searchProducts, type DeliveryLine } from './deliveries';

const line = (o: Partial<DeliveryLine>): DeliveryLine => ({ label: '', product_id: 'p1', merc_key: null, quantity: 1, unit: '', unit_price: null, lot: '', use_by: null, ordered: null, skip: false, source: 'scan', ...o });

describe('réception des livraisons', () => {
  it('écrit la clé des produits comme la base', () => {
    expect(prodKey('Coca 33cl')).toBe('coca 33cl');
    expect(prodKey('Bière pression (Meteor)')).toBe('biere pression meteor');
    expect(prodKey('Crème  liquide ')).toBe('creme liquide');
    expect(prodKey("Fleur d'oranger")).toBe('fleur d oranger');
  });
  it('signale ce qui est à regarder', () => {
    const t = (o: Partial<DeliveryLine>, ref?: number) => lineFlags(line(o), '2026-11-25', ref).map((f) => f.text);
    expect(t({ product_id: null })).toEqual(['Produit à choisir', 'Pas dans la commande']);
    expect(t({ ordered: 6, quantity: 0, source: 'order' })).toEqual(['Commandé 6, pas livré']);
    expect(t({ ordered: 6, quantity: 5, source: 'order' })).toEqual(['Commandé 6']);
    expect(t({ ordered: 6, quantity: 6, source: 'order' })).toEqual([]);
    expect(t({ unit_price: 0.55 }, 0.5)).toEqual(['Pas dans la commande', 'Prix +10 %']);
    expect(t({ use_by: '2026-11-26' })).toEqual(['Pas dans la commande', 'DLC 26/11/2026']);
    expect(t({ product_id: null, skip: true })).toEqual(['Pas suivi en stock']);
    expect(lineFlags(line({ unit_price: 0.55 }), '2026-11-25', 0.5, false).map((f) => f.text)).toEqual(['Prix +10 %']);   // sans commande
  });
  it('compte le total et cherche sans accents', () => {
    expect(linesTotal([line({ quantity: 24, unit_price: 0.55 }), line({ quantity: 6, unit_price: 3.6 }), line({ quantity: null })])).toBe(34.8);
    const list = [{ name: 'Crème liquide', category: 'CREMERIE' }, { name: 'Courge butternut', label: 'Butternut' }, { name: 'Coca 33cl' }];
    expect(searchProducts(list, 'creme').map((p) => p.name)).toEqual(['Crème liquide']);
    expect(searchProducts(list, 'butter').map((p) => p.name)).toEqual(['Courge butternut']);
    expect(searchProducts(list, '')).toHaveLength(3);
  });
  it('explique en français les refus connus de la lecture', () => {
    const ws = "Lecture refusée (400) : This API key is not scoped to a workspace, so this request must include the anthropic-workspace-id header with the ID of the workspace to use. Add the header, or use an API key that is scoped to a wor";
    expect(scanErrorText(ws)).toMatch(/aucun espace de travail/);
    expect(scanErrorText(ws)).toMatch(/anthropic_api_key/);
    expect(scanErrorText('Lecture refusée (400) : Your credit balance is too low to access the Anthropic API.')).toMatch(/Plus de crédit/);
    expect(scanErrorText('Le service de lecture est occupé : réessaie dans une minute.')).toBe('Le service de lecture est occupé : réessaie dans une minute.');
    expect(scanErrorText(null)).toBe('');
  });
  it('réception automatique : où elle en est, et ce qui sera laissé de côté', () => {
    const d = { status: 'draft' as const, scan_status: 'done' as const, auto_off: false, auto_in: 95 };
    expect(autoState(d)).toBe('armed');
    expect(autoState({ ...d, scan_status: 'pending', auto_in: null })).toBe('reading');
    expect(autoState({ ...d, auto_off: true })).toBeNull();
    expect(autoState({ ...d, auto_in: null })).toBeNull();
    expect(autoState({ ...d, status: 'done' })).toBeNull();
    expect(autoState({ ...d, auto_off: undefined })).toBeNull();   // base pas encore passée à la 0041
    expect(fmtLeft(125)).toBe('2 min 05 s');
    expect(fmtLeft(45)).toBe('45 s');
    expect(fmtLeft(-3)).toBe('0 s');
    // Comme _delivery_fee() dans la base.
    for (const f of ['Frais de port', 'TRANSPORT', 'Éco-participation', 'Consigne fût 30 L', 'Remise 5 %', 'Frais de livraison']) expect(isFee(f)).toBe(true);
    for (const f of ['Bière consignée 33cl', 'Porto rouge', 'Crème fraîche', 'Palette de porc', null]) expect(isFee(f)).toBe(false);
    const t = (o: Partial<DeliveryLine>) => lineFlags(line(o), '2026-11-25', null, false, true).map((f) => f.text);
    expect(t({ product_id: null, label: 'FROMAGE MYSTERE' })).toEqual(['Pas trouvé : ne sera pas entré en stock']);
    expect(t({ product_id: null, label: 'Frais de port' })).toEqual(['Pas suivi en stock']);
    expect(lineFlags(line({ product_id: null, skip: true, unmatched: true }), '2026-11-25').map((f) => f.text)).toEqual(['Pas trouvé : pas entré en stock']);
  });
});
