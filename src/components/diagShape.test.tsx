import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it, vi } from 'vitest';

vi.mock('../lib/supabase', () => ({ supabase: {}, frError: String, url: '' }));
vi.mock('../../supabase/functions/caisse/index.ts?raw', () => ({ default: '' }));

describe('Forme des réponses de la caisse', () => {
  it('montre les champs d\'une addition Zelty et ceux de ses listes, Zelty avant Yavin', async () => {
    const { DiagShape } = await import('./CaisseAuto');
    const html = renderToStaticMarkup(<DiagShape diag={{ yavin: { pages: 1 }, zelty: { orders_read: 6, order: { id: 1, price: { amount: 1 }, items: [{ name: 'string', quantity: 2 }], tags: [] } } }} />);
    expect(html).toContain('Une addition Zelty contient :</b> id, price, items, tags.');
    expect(html).toContain('items : name, quantity.');
    expect(html).toContain('Copier la forme des réponses');
    expect(html.indexOf('&quot;zelty&quot;')).toBeLessThan(html.indexOf('&quot;yavin&quot;'));
  });
});
