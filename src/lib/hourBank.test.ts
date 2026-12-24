import { describe, expect, it } from 'vitest';
import { balanceText, gapText, hm, parseHours, weekProgress } from './hourBank';

describe('compteur d\'heures', () => {
  it('écrit les durées simplement', () => {
    expect(hm(330)).toBe('5 h 30');
    expect(hm(60)).toBe('1 h');
    expect(hm(-125)).toBe('2 h 05');
    expect(hm(15)).toBe('15 min');
    expect(hm(0)).toBe('0 h');
  });

  it('dit le solde en mots', () => {
    expect(balanceText(240)).toEqual({ text: '4 h à récupérer', tone: 'warn', short: '+4 h' });
    expect(balanceText(-90)).toEqual({ text: '1 h 30 à rattraper', tone: 'bad', short: '−1 h 30' });
    expect(balanceText(10).text).toBe('À jour');
    expect(gapText(0)).toBe('juste');
    expect(gapText(-420)).toBe('−7 h');
  });

  it('lit les heures saisies', () => {
    expect(parseHours('3')).toBe(180);
    expect(parseHours('3,5')).toBe(210);
    expect(parseHours('3h30')).toBe(210);
    expect(parseHours('3 h 30')).toBe(210);
    expect(parseHours('3:05')).toBe(185);
    expect(parseHours('45 min')).toBe(45);
    expect(parseHours('10h')).toBe(600);
    expect(parseHours('3h75')).toBeNull();
    expect(parseHours('beaucoup')).toBeNull();
    expect(parseHours('')).toBeNull();
  });

  it('compte la semaine en cours', () => {
    expect(weekProgress({ week: '2026-12-21', worked: 1200, credit: 420, expected: 2100, left: 480 })).toEqual({ done: 1620, pct: 77 });
    expect(weekProgress({ week: '2026-12-21', worked: 2400, credit: 0, expected: 2100, left: 0 }).pct).toBe(100);
    expect(weekProgress({ week: '2026-12-21', worked: 600, planned: 840, credit: 420, expected: 2100, left: 240 })).toEqual({ done: 1860, pct: 89 });
  });
});
