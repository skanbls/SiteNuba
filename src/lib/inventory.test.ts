import { describe, expect, it } from 'vitest';
import { countedToday, DRAFT_KEY, DRAFT_MAX_MS, draftSize, readDraft, savedText, writeDraft } from './inventory';

function memory() {
  const m = new Map<string, string>();
  return {
    m,
    getItem: (k: string) => m.get(k) ?? null,
    setItem: (k: string, v: string) => void m.set(k, v),
    removeItem: (k: string) => void m.delete(k),
  };
}

describe("l'inventaire gardé sur l'appareil", () => {
  const now = Date.parse('2026-12-31T14:00:00Z');
  const draft = { counts: { a: '12', b: '' }, units: { a: 'size' }, times: { a: '2026-12-31T13:50:00.000Z' } };

  it('se garde et se reprend', () => {
    const s = memory();
    writeDraft(draft, now, s);
    expect(readDraft(now + 3_600_000, s)).toEqual({ ...draft, saved: now });
    expect(draftSize(readDraft(now, s))).toBe(1);
  });

  it("s'efface quand rien n'est saisi, et n'est plus repris au bout de 36 heures", () => {
    const s = memory();
    writeDraft(draft, now, s);
    expect(readDraft(now + DRAFT_MAX_MS + 1, s)).toBeNull();
    writeDraft({ counts: { a: ' ' }, units: {}, times: {} }, now, s);
    expect(s.m.has(DRAFT_KEY)).toBe(false);
    writeDraft(draft, now, s);
    writeDraft(null, now, s);
    expect(readDraft(now, s)).toBeNull();
  });

  it('ignore un contenu abîmé et une mémoire indisponible', () => {
    const s = memory();
    s.setItem(DRAFT_KEY, '{pas du json');
    expect(readDraft(now, s)).toBeNull();
    s.setItem(DRAFT_KEY, JSON.stringify({ saved: now, counts: { a: 3 } }));
    expect(readDraft(now, s)).toBeNull();
    s.setItem(DRAFT_KEY, JSON.stringify({ saved: now + 3_600_000, counts: { a: '3' } }));
    expect(readDraft(now, s)).toBeNull();
    s.setItem(DRAFT_KEY, JSON.stringify({ saved: now, counts: { a: '3' } }));
    expect(readDraft(now, s)).toEqual({ saved: now, counts: { a: '3' }, units: {}, times: {} });
    expect(readDraft(now, null)).toBeNull();
    const full = { ...memory(), setItem: () => { throw new Error('plein'); } };
    expect(() => writeDraft(draft, now, full)).not.toThrow();
  });

  it('dit si un produit a été compté aujourd’hui (jour de service 5 h – 5 h)', () => {
    const at = new Date('2026-12-31T22:00:00Z');
    expect(countedToday('2026-12-31T09:00:00Z', at)).toBe(true);
    expect(countedToday('2026-12-31T03:30:00Z', at)).toBe(false); // 4 h 30 à Paris : jour de service d'avant
    expect(countedToday('2027-01-01T02:00:00Z', at)).toBe(true); // 3 h du matin : encore le 31
    expect(countedToday(null, at)).toBe(false);
  });

  it("résume l'enregistrement", () => {
    expect(savedText(1, 1)).toBe('Inventaire enregistré : 1 quantité mise à jour');
    expect(savedText(2, 5)).toBe('Inventaire enregistré : 2 quantités mises à jour, 3 produits comptés sans changement');
    expect(savedText(0, 1)).toBe('Aucune quantité à changer : 1 produit compté sans changement');
    expect(savedText(0, 0)).toBe('Aucune quantité à changer');
  });
});
