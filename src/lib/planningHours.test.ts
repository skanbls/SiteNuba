import { describe, expect, it } from 'vitest';
import { counterEnd, counterLine, matchShifts, serviceDay, signed, type PersonWeek, type WeekEntry } from './planningHours';

// Heures locales de l'appareil, pour que les textes (« 11:02 ») ne dépendent pas du fuseau de la machine de test.
const at = (day: number, h: number, m = 0) => new Date(2026, 10, day, h, m).toISOString();
const shift = (id: string, day: number, h0: number, h1: number) => ({ id, profile_id: 'lina', starts_at: at(day, h0), ends_at: h1 > 24 ? at(day + 1, h1 - 24) : at(day, h1) });
const entry = (id: string, a: string, b: string | null, pause = 0): WeekEntry => ({ id, clock_in: a, clock_out: b, source: 'qr', needs_review: false, pause, on_break: false });

describe('planning comparé aux pointages (0047)', () => {
  const now = new Date(2026, 10, 20, 12, 0).getTime();   // vendredi 20, midi

  it('met chaque pointage en face de son service', () => {
    const shifts = [shift('mar', 17, 11, 18), shift('mer', 18, 11, 18), shift('jeu', 19, 19, 26), shift('ven', 20, 11, 18), shift('sam', 21, 11, 18)];
    const entries = [
      entry('a', at(17, 11, 2), at(17, 18, 1)),          // à l'heure
      entry('b', at(18, 11, 12), at(18, 17, 30)),        // en retard et parti plus tôt
      entry('c', at(19, 18, 58), at(20, 2, 40)),         // la nuit : 40 minutes de plus
      entry('d', at(20, 11, 3), null),                    // en service
      entry('e', at(16, 9, 0), at(16, 10, 0)),            // lundi, aucun service
    ];
    const { byShift, extra } = matchShifts(shifts, entries, now);
    expect(byShift.get('mar')).toMatchObject({ status: 'ok', tone: 'ok', text: '11:02–18:01', note: '' });
    expect(byShift.get('mer')).toMatchObject({ status: 'mixed', tone: 'warn', note: 'retard 12 min · parti 30 min plus tôt' });
    expect(byShift.get('jeu')).toMatchObject({ status: 'over', tone: 'info', text: '18:58–02:40', note: '+40 min' });
    expect(byShift.get('ven')).toMatchObject({ status: 'open', tone: 'info', text: 'En service depuis 11:03' });
    expect(byShift.has('sam')).toBe(false);   // à venir : rien à dire
    expect(extra.map((e) => e.id)).toEqual(['e']);
  });

  it('un service sans pointage, une coupure, un pointage juste à côté', () => {
    const shifts = [shift('midi', 18, 11, 15), shift('soir', 18, 19, 23), shift('jeu', 19, 11, 18), shift('ven', 20, 11, 13)];
    const entries = [entry('m', at(18, 10, 58), at(18, 15, 0)), entry('s1', at(18, 19, 0), at(18, 21, 0)), entry('s2', at(18, 21, 10), at(18, 23, 0)),
      entry('t', at(18, 15, 5), at(18, 15, 20))];
    const { byShift, extra } = matchShifts(shifts, entries, now);
    expect(byShift.get('midi')).toMatchObject({ status: 'over', note: '+20 min' });
    expect(byShift.get('midi')?.entries.map((e) => e.id)).toEqual(['m', 't']);   // revenu 5 minutes après : le service le plus proche
    expect(byShift.get('soir')).toMatchObject({ status: 'ok', text: '19:00–21:00, 21:10–23:00' });
    expect(byShift.get('jeu')).toMatchObject({ status: 'missing', tone: 'bad', text: 'Pas pointé' });
    expect(byShift.get('ven')).toMatchObject({ status: 'waiting', tone: 'warn', text: 'Pas encore pointé', note: 'retard 1 h' });
    expect(extra).toEqual([]);
  });

  it('range un pointage au jour de service (5 h – 5 h)', () => {
    expect(serviceDay('2026-11-20T23:30:00Z')).toBe('2026-11-20');   // 0 h 30 à Paris : encore le vendredi
    expect(serviceDay('2026-11-21T04:30:00Z')).toBe('2026-11-21');   // 5 h 30 à Paris
  });
});

describe('compteur au bout de la ligne (0047)', () => {
  const base: PersonWeek = { profile_id: 'lina', tracked: true, started: true, start_on: '2026-11-02', contract: 'cdi', weekly_hours: 35,
    expected: 2100, planned: 1980, worked: 600, credit: 0, gap: -120, balance_start: 30, adjust_in: 0, balance_end: -90, days: [], entries: [] };

  it('dit quoi faire en préparant le planning', () => {
    expect(counterEnd(base, '2026-11-16', '2026-11-18')).toEqual({ value: '−1 h 30', hint: 'ajoute 1 h 30', tone: 'warn' });
    expect(counterEnd({ ...base, balance_end: 150 }, '2026-11-23', '2026-11-18')).toEqual({ value: '+2 h 30', hint: 'retire 2 h 30', tone: 'info' });
    expect(counterEnd({ ...base, balance_end: 10 }, '2026-11-23', '2026-11-18')).toEqual({ value: '0 h', hint: 'à jour', tone: 'ok' });
  });

  it('une semaine passée : ce qui reste à rattraper ou à récupérer', () => {
    expect(counterEnd(base, '2026-11-09', '2026-11-18')).toMatchObject({ hint: '1 h 30 à rattraper' });
    expect(counterEnd({ ...base, balance_end: 45 }, '2026-11-09', '2026-11-18')).toMatchObject({ value: '+45 min', hint: '45 min à récupérer' });
  });

  it('pas de compteur, ou pas encore', () => {
    expect(counterEnd({ ...base, tracked: false }, '2026-11-16', '2026-11-18')).toBeNull();
    expect(counterEnd({ ...base, started: false, start_on: '2026-11-30', balance_end: undefined }, '2026-11-16', '2026-11-18'))
      .toEqual({ value: '', hint: 'compteur à partir du 30 nov.', tone: 'info' });
  });

  it('les mots du détail', () => {
    expect(signed(0)).toBe('0 h');
    expect(signed(-75)).toBe('−1 h 15');
    expect(counterLine({ ...base, adjust_in: 60 }, '2026-11-16', '2026-11-18'))
      .toBe("Compteur : +30 min avant la semaine, −1 h 30 à la fin si le planning est suivi (dont +1 h d'ajustement).");
    expect(counterLine(base, '2026-11-09', '2026-11-18')).toBe('Compteur : +30 min avant la semaine, −1 h 30 à la fin.');
  });
});
