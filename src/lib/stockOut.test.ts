import { describe, expect, it } from 'vitest';
import { baseOf, fmtBase, fmtStock, forecast, needsEquivalence } from './stockOut';

describe('sorties de stock', () => {
  it('écrit les quantités des fiches', () => {
    expect(fmtBase(2180, 'g')).toBe('2,18 kg');
    expect(fmtBase(750, 'g')).toBe('750 g');
    expect(fmtBase(25000, 'ml')).toBe('25 L');
    expect(fmtBase(300, 'ml')).toBe('300 ml');
    expect(fmtBase(1, 'piece')).toBe('1 pièce');
    expect(fmtBase(16, 'piece')).toBe('16 pièces');
    expect(fmtStock(0.8333, 'fût')).toBe('0,83 fût');
    expect(fmtStock(2, '')).toBe('2');
  });
  it('reconnaît les unités comme la base', () => {
    expect(baseOf('kg')).toBe('g');
    expect(baseOf(' Litres ')).toBe('ml');
    expect(baseOf('pièce')).toBe('piece');
    expect(baseOf('fût')).toBe('');
    expect(baseOf('bidon 5 L')).toBe('');
  });
  it("demande l'équivalence seulement quand il le faut", () => {
    expect(needsEquivalence('g', 'kg')).toBe(false);
    expect(needsEquivalence('ml', 'L')).toBe(false);
    expect(needsEquivalence('piece', 'bouteille 33 cl')).toBe(false);
    expect(needsEquivalence('piece', '')).toBe(false);
    expect(needsEquivalence('ml', 'fût')).toBe(true);
    expect(needsEquivalence('piece', 'carton de 24')).toBe(true);
    expect(needsEquivalence('g', 'pièce')).toBe(true);
  });
  it('prévoit le stock et la commande', () => {
    // 20 kg, seuil 5, à retrouver 25 ; 3,36 kg vont sortir : pas encore bas.
    expect(forecast({ quantity: 20, threshold: 5, target: 25 }, 3.36)).toEqual({ after: 16.64, low: false, toOrder: 9 });
    // 6 kg, 3,36 vont sortir : sous le seuil ; on commande 25 + 3,36 − 6 = 22,36 → 23.
    const f = forecast({ quantity: 6, threshold: 5, target: 25 }, 3.36);
    expect(f.low).toBe(true);
    expect(f.toOrder).toBe(23);
    // Sans seuil : bas seulement si le stock ne suffit pas.
    expect(forecast({ quantity: 2, threshold: 0, target: null }, 3).low).toBe(true);
    expect(forecast({ quantity: 2, threshold: 0, target: null }, 3).toOrder).toBe(1);
    expect(forecast({ quantity: 2, threshold: 0, target: null }, 1).low).toBe(false);
    // Rien ne sort : comme avant (deux fois le seuil).
    expect(forecast({ quantity: 1, threshold: 4, target: null }, 0)).toEqual({ after: 1, low: true, toOrder: 7 });
  });
});
