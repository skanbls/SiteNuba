import { describe, expect, it } from 'vitest';
import { additionState, autoState, invoiceState, linkHowText, stockedText, fmtLeft, isFee, isNewLine, isPackUnit, lineFlags, lineName, linesTotal, packText, plural, prodKey, resolveUnit, scanErrorText, searchProducts, shownUnit, unitAsk, unitPending, type DeliveryLine } from './deliveries';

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
  it('nouveau produit : sera ajouté à la mercuriale, puis y est', () => {
    const neuf = line({ product_id: null, label: 'BURRATA 125G X6', new_product: true, new_name: 'Burrata test', new_category: 'CREMERIE' });
    expect(isNewLine(neuf)).toBe(true);
    expect(lineName(neuf)).toBe('Burrata test');
    // Ni « produit à choisir » à la main, ni « pas trouvé » en automatique.
    expect(lineFlags(neuf, '2026-11-25', null, false).map((f) => f.text)).toEqual(['Nouveau : sera ajouté à la mercuriale']);
    expect(lineFlags(neuf, '2026-11-25').map((f) => f.text)).toEqual(['Nouveau : sera ajouté à la mercuriale', 'Pas dans la commande']);
    expect(lineFlags(neuf, '2026-11-25', null, false, true).map((f) => f.text)).toEqual(['Nouveau : sera ajouté à la mercuriale']);
    expect(isNewLine({ ...neuf, new_name: '  ' })).toBe(false);
    expect(isNewLine({ ...neuf, skip: true })).toBe(false);
    expect(lineName({ ...neuf, new_product: false })).toBe('');
    // Après la validation : relié au produit créé.
    const fait = { ...neuf, product_id: 'p9', merc_key: 'burrata test', product_name: 'Burrata test' };
    expect(isNewLine(fait)).toBe(false);
    expect(lineFlags(fait, '2026-11-25', null, false).map((f) => f.text)).toEqual(['Nouveau dans la mercuriale']);
    expect(lineFlags({ ...fait, new_product: false }, '2026-11-25', null, false)).toEqual([]);
  });
  it("dit où en est l'ajout dans Saveurs Nomades", () => {
    const a = { status: 'pending' as const, sheet_row: null, seen_at: null, message: '' };
    expect(additionState(a)).toEqual({ tone: 'warn', text: 'En attente du script Google (10 minutes au plus)' });
    expect(additionState({ ...a, status: 'written', sheet_row: 417 }).text).toBe('Écrit dans Saveurs Nomades, ligne 417 · bientôt dans la mercuriale Nuba');
    expect(additionState({ ...a, status: 'written', sheet_row: 417, seen_at: '2026-12-15T10:00:00Z' })).toEqual({ tone: 'ok', text: 'Écrit dans Saveurs Nomades, ligne 417' });
    expect(additionState({ ...a, status: 'exists', sheet_row: 12, seen_at: 'x' }).text).toBe('Déjà dans Saveurs Nomades (ligne 12)');
    expect(additionState({ ...a, status: 'error', message: 'PRIX INGREDIENTS est plein' })).toEqual({ tone: 'bad', text: 'Pas encore écrit : PRIX INGREDIENTS est plein' });
    expect(additionState({ ...a, status: 'cancelled' }).tone).toBe('info');
  });
  it('colis et unités : la ligne à vérifier, puis la quantité dans l\'unité du stock (0043)', () => {
    expect(isPackUnit('Paquet')).toBe(true);
    expect(isPackUnit('CRT')).toBe(true);
    expect(isPackUnit('caisses')).toBe(true);
    expect(isPackUnit('pièce')).toBe(false);
    expect(isPackUnit('kg')).toBe(false);
    expect(plural('paquet', 2)).toBe('paquets');
    expect(plural('colis', 3)).toBe('colis');
    expect(plural('plateau', 2)).toBe('plateaux');
    expect(plural('pièce', 4)).toBe('pièces');
    expect(plural('kg', 4)).toBe('kg');
    expect(plural('L', 4)).toBe('L');
    expect(plural('paquet', 1)).toBe('paquet');
    expect(packText(4, 'paquet', 'pièce')).toBe('paquet de 4 pièces');
    expect(packText(6, '', 'L')).toBe('colis de 6 L');
    // La burrata arrive en 3 colis, sans leur contenu : à vérifier, rien d'autre ne compte.
    const colis = line({ product_id: 'b1', product_unit: 'pièce', quantity: 3, unit: 'colis', unit_price: 9, packs: 3, pack_name: 'colis',
      unit_issue: 'Le bon compte 3 colis. Combien de pièces par colis ?', ordered: 12 });
    expect(unitPending(colis)).toBe(true);
    expect(shownUnit(colis)).toBe('colis');
    expect(lineFlags(colis, '2026-11-25').map((f) => f.text)).toEqual(['Unité à vérifier']);
    expect(unitAsk(colis)).toEqual({ mode: 'pack', word: 'colis', count: 3, size: null });
    // 6 pièces par colis : 18 pièces, 1,50 € la pièce (le total de la ligne ne change pas).
    const fait = { ...colis, ...resolveUnit(colis, 18, 'pièce', { count: 3, size: 6, name: 'colis' }) };
    expect(fait).toMatchObject({ quantity: 18, unit: 'pièce', unit_price: 1.5, packs: 3, pack_size: 6, unit_ok: true });
    expect(unitPending(fait)).toBe(false);
    expect(shownUnit(fait)).toBe('pièce');
    expect(lineFlags(fait, '2026-11-25').map((f) => f.text)).toEqual(['Commandé 12']);
    // Le contenu déjà retenu pour le produit est proposé ; des paquets lus comme des pièces demandent aussi un contenu.
    expect(unitAsk(line({ quantity: 2, unit: 'pièce', packs: 2, pack_name: 'paquet', product_pack: 4 }))).toEqual({ mode: 'pack', word: 'paquet', count: 2, size: 4 });
    // De la farine comptée en pièces : la quantité en kg, le prix suit.
    const farine = line({ product_unit: 'kg', quantity: 2, unit: 'pièce', unit_price: 3, unit_issue: 'Le bon compte en pièces…' });
    expect(unitAsk(farine).mode).toBe('qty');
    expect(resolveUnit(farine, 2.5, 'kg')).toMatchObject({ quantity: 2.5, unit: 'kg', unit_price: 2.4, unit_ok: true });   // 2 × 3 € = 6 € pour 2,5 kg
    expect(resolveUnit({ ...farine, unit_price: null }, 2.5, 'kg').unit_price).toBeNull();
    // 0044 : le total écrit sur le bon fait foi pour le prix (500 g lus « 500 » à 0,79 € : 0,40 € la ligne).
    const frites = line({ product_unit: 'kg', quantity: 500, unit: 'g', unit_price: 0.79, line_total: 0.4, unit_issue: 'Quantité × prix…' });
    expect(resolveUnit(frites, 0.5, 'kg')).toMatchObject({ quantity: 0.5, unit: 'kg', unit_price: 0.8 });
    // Le prix de référence ne se compare qu'à une ligne dans l'unité du stock.
    expect(lineFlags(line({ product_unit: 'kg', unit: 'kg', unit_price: 1.25 }), '2026-11-25', 0.79, false).map((f) => f.text)).toEqual(['Prix +58 %']);
    expect(lineFlags(line({ product_unit: 'kg', unit: 'carton', unit_price: 12.5, unit_ok: true }), '2026-11-25', 0.79, false)).toEqual([]);
    expect(unitPending({ ...colis, skip: true })).toBe(false);
    expect(unitPending({ ...colis, unit_issue: '' })).toBe(false);
  });
});

describe('factures d\'achat (0046)', () => {
  const base: DeliveryLine = { label: 'FARINE', product_id: 'p1', merc_key: null, quantity: 10, unit: 'kg', unit_price: 1, lot: '', use_by: null, ordered: null, skip: false, source: 'scan', product_unit: 'kg' };
  it('dit ce que la ligne d\'une facture a fait entrer', () => {
    expect(stockedText({ ...base, stocked: 0 })).toEqual({ tone: 'info', text: 'Déjà reçu avec le bon' });
    expect(stockedText({ ...base, stocked: 2.5 })).toEqual({ tone: 'info', text: '2,5 kg en plus du bon' });
    expect(stockedText({ ...base, stocked: 10 })).toBeNull();
    expect(stockedText({ ...base, stocked: null })).toBeNull();
    expect(stockedText({ ...base, stocked: 0, skip: true })).toBeNull();
    // Un bon validé après l'inventaire (0050).
    expect(stockedText({ ...base, stocked: 0 }, false)).toEqual({ tone: 'info', text: 'Déjà compté à l\'inventaire' });
    expect(stockedText({ ...base, stocked: null }, false)).toBeNull();
  });
  it('explique le lien entre une facture et un bon', () => {
    expect(linkHowText('reference')).toBe('cité sur la facture');
    expect(linkHowText('main')).toBe('relié à la main');
    expect(linkHowText('aucune')).toBe('');
    expect(linkHowText(undefined)).toBe('');
  });
  it('dit où en est une facture reçue', () => {
    const f = { error: '', note: '', delivery_id: null };
    expect(invoiceState({ ...f, status: 'new' }).text).toBe('En attente de lecture');
    expect(invoiceState({ ...f, status: 'new', error: 'Plafond atteint' }).text).toBe('En attente : Plafond atteint');
    expect(invoiceState({ ...f, status: 'goods', delivery_id: 'd1' })).toEqual({ tone: 'ok', text: 'Dans Livraisons' });
    expect(invoiceState({ ...f, status: 'other', note: 'Pas des marchandises suivies en stock.' }).text).toBe('Pas des marchandises suivies en stock.');
    expect(invoiceState({ ...f, status: 'error', error: 'Clé refusée' })).toEqual({ tone: 'bad', text: 'Clé refusée' });
  });
});
