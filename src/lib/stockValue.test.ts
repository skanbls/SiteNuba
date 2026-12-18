import { describe, expect, it } from 'vitest';
import { countOptions, countWarning, isWeightOrVolume, priceFromText, sizeText, stockPrice, stockTotal, toStock } from './stockValue';

const prod = (o: Record<string, unknown>) => ({ unit: 'kg', quantity: 0, unit_price: 0, threshold: 0, target: null, ...o });

describe('valeur du stock et inventaire', () => {
  it('prend le dernier prix payé, sinon celui de la fiche', () => {
    expect(stockPrice(prod({ unit_price: 0.79, last_price: 1.25 }))).toBe(1.25);
    expect(stockPrice(prod({ unit_price: 0.79, last_price: null }))).toBe(0.79);
    expect(stockPrice(prod({ unit_price: 0.79, last_price: 0 }))).toBe(0.79);
    const list = [
      { ...prod({ quantity: 10, unit_price: 0.79, last_price: 1.25 }), active: true },
      { ...prod({ quantity: 4, unit_price: 2 }), active: true },
      { ...prod({ quantity: 100, unit_price: 2 }), active: false },
      { ...prod({ quantity: -1, unit_price: 2 }), active: true },
    ];
    expect(stockTotal(list)).toBe(20.5);
  });

  it('écrit la taille des contenants', () => {
    expect(sizeText(0.7, 'L')).toBe('70 cl');
    expect(sizeText(0.2, 'L')).toBe('20 cl');
    expect(sizeText(30, 'L')).toBe('30 L');
    expect(sizeText(1.5, 'litre')).toBe('1,5 L');
    expect(sizeText(0.5, 'kg')).toBe('500 g');
    expect(sizeText(2.5, 'kg')).toBe('2,5 kg');
    expect(sizeText(6, 'pièce')).toBe('6 pièce');
    expect(isWeightOrVolume('kg')).toBe(true);
    expect(isWeightOrVolume('L')).toBe(true);
    expect(isWeightOrVolume('g')).toBe(false);
    expect(isWeightOrVolume('pièce')).toBe(false);
  });

  it("propose de compter dans l'unité qu'on a sous les yeux", () => {
    // Du whisky en L : d'abord les bouteilles de 70 cl, puis les L et les cl.
    const whisky = countOptions(prod({ unit: 'L', unit_size: 0.7, unit_name: 'bouteille' }));
    expect(whisky.map((o) => o.label)).toEqual(['bouteilles de 70 cl', 'L', 'cl']);
    expect(toStock(3, whisky[0].factor)).toBe(2.1);
    expect(toStock(35, whisky[2].factor)).toBe(0.35);
    // Une bière en fût de 30 L.
    expect(countOptions(prod({ unit: 'L', unit_size: 30, unit_name: 'fût' }))[0]).toEqual({ key: 'size', label: 'fûts de 30 L', factor: 30 });
    // Des frites en kg : kg d'abord, puis les sacs de 2,5 kg et les grammes.
    const frites = countOptions(prod({ unit: 'kg', pack_size: 2.5, pack_name: 'sac' }));
    expect(frites.map((o) => o.label)).toEqual(['kg', 'sacs de 2,5 kg', 'g']);
    expect(toStock(500, frites[2].factor)).toBe(0.5);
    expect(toStock(4, frites[1].factor)).toBe(10);
    // Des steaks en pièces par paquet de 4.
    expect(countOptions(prod({ unit: 'pièce', pack_size: 4, pack_name: 'paquet' })).map((o) => [o.label, o.factor])).toEqual([['pièce', 1], ['paquets de 4 pièces', 4]]);
    // Un produit en g : les kg en plus.
    expect(countOptions(prod({ unit: 'g' })).map((o) => [o.label, o.factor])).toEqual([['g', 1], ['kg', 1000]]);
    // Sans unité.
    expect(countOptions(prod({ unit: '' })).map((o) => o.label)).toEqual(['unité']);
  });

  it('signale un compte qui paraît faux', () => {
    // Des grammes saisis comme des kg.
    expect(countWarning(prod({ unit: 'kg', unit_price: 0.79 }), 5000)).toMatch(/compté en grammes/);
    expect(countWarning(prod({ unit: 'L', unit_price: 86 }), 700)).toMatch(/compté en cl ou ml/);
    expect(countWarning(prod({ unit: 'L', unit_price: 86 }), 70)).toMatch(/de stock pour ce seul produit/);
    // Plus de 1 000 €.
    expect(countWarning(prod({ unit: 'pièce', unit_price: 12 }), 100)).toMatch(/1\s200\s€ de stock/);
    // Vingt fois d'habitude, avec ou sans prix.
    expect(countWarning(prod({ unit: 'pièce', unit_price: 2, threshold: 4 }), 100)).toMatch(/plus de vingt fois d'habitude \(4\)/);
    expect(countWarning(prod({ unit: 'pièce', unit_price: 0, threshold: 2 }), 120)).toMatch(/vingt fois/);
    // Des comptes ordinaires.
    expect(countWarning(prod({ unit: 'kg', unit_price: 0.79, quantity: 20 }), 25)).toBe('');
    expect(countWarning(prod({ unit: 'pièce', unit_price: 2, threshold: 4 }), 30)).toBe('');
    expect(countWarning(prod({ unit: 'kg', unit_price: 0.79 }), 0)).toBe('');
  });

  it("dit d'où vient le prix", () => {
    expect(priceFromText('bon', '2026-12-08')).toBe('dernier bon, le 08/12');
    expect(priceFromText('mercuriale')).toBe('mercuriale');
    expect(priceFromText('fiche')).toBe('prix de la fiche');
  });
});

describe('contenance et contrôle de la valeur', () => {
  it('lit la contenance tapée', async () => {
    const { parseSize, flagText } = await import('./stockValue');
    expect(parseSize('70 cl', 'L')).toBe(0.7);
    expect(parseSize('70cl', 'L')).toBe(0.7);
    expect(parseSize('30 L', 'L')).toBe(30);
    expect(parseSize('0,75', 'L')).toBe(0.75);
    expect(parseSize('500 g', 'kg')).toBe(0.5);
    expect(parseSize('2,5 kg', 'kg')).toBe(2.5);
    expect(parseSize('', 'L')).toBeNull();
    expect(parseSize('500 g', 'L')).toBeNaN();
    expect(parseSize('beaucoup', 'L')).toBeNaN();
    expect(parseSize('0', 'L')).toBeNaN();
    expect(flagText({ flag: 'grams', unit: 'kg', usual: null })).toBe('Ressemble à des grammes comptés en kg');
    expect(flagText({ flag: 'grams', unit: 'L', usual: null })).toBe('Ressemble à des cl ou des ml comptés en L');
    expect(flagText({ flag: 'usual', unit: 'kg', usual: 2 })).toBe("Plus de dix fois d'habitude (2 kg)");
    expect(flagText({ flag: null, unit: 'kg', usual: 2 })).toBe('');
  });
});
