import { describe, expect, it } from 'vitest';
import {
  VERSION, YAVIN, ZELTY, addDays, baseClient, guessKind, handler, keyHeaders, orderItems, parisLocal, run, serviceKeys, shape, summarizeYavin,
  summarizeZelty, type Job,
} from '../../supabase/functions/caisse/index';

/* La fonction Edge « caisse » : lecture de Zelty et de Yavin, sans réseau (faux services). Montants et clés inventés. */
const JOB: Job = { day: '2026-12-11', from_local: '2026-12-11 05:00:00', until_local: '2026-12-12 05:00:00' };
const BASE = 'https://projet-test.supabase.co';

describe('sorte des moyens de paiement', () => {
  it('devine d\'après le nom', () => {
    const cases: [string, string][] = [
      ['Espèces', 'cash'], ['CB', 'card'], ['Carte bancaire', 'card'], ['Visa / Mastercard', 'card'], ['Sans contact', 'card'],
      ['Swile', 'meal_card'], ['Carte Ticket Restaurant', 'meal_card'], ['Conecs', 'meal_card'],
      ['Ticket Restaurant', 'meal_paper'], ['Titre-restaurant', 'meal_paper'], ['Chèque déjeuner', 'meal_paper'],
      ['Chèque', 'cheque'], ['Chèques vacances', 'other'], ['ANCV', 'other'], ['Avoir', 'other'], ['', 'other'],
    ];
    for (const [name, kind] of cases) expect([name, guessKind(name)]).toEqual([name, kind]);
  });
});

describe('dates à l\'heure de Paris', () => {
  it('convertit une date avec fuseau, garde une date sans fuseau', () => {
    expect(parisLocal('2026-12-11T23:30:00Z')).toBe('2026-12-12 00:30:00');
    expect(parisLocal('2026-07-01T22:00:00+00:00')).toBe('2026-07-02 00:00:00');
    expect(parisLocal('2026-12-11 20:15:00')).toBe('2026-12-11 20:15:00');
    expect(parisLocal('2026-12-11T20:15')).toBe('2026-12-11 20:15:00');
    expect(parisLocal(Date.UTC(2026, 11, 11, 18, 0, 0) / 1000)).toBe('2026-12-11 19:00:00');
    expect(parisLocal(null)).toBeNull();
    expect(parisLocal('pas une date')).toBeNull();
    expect(addDays('2026-12-31', 1)).toBe('2027-01-01');
    expect(addDays('2026-03-29', -1)).toBe('2026-03-28');
  });
});

describe('ventes Zelty d\'un jour de service', () => {
  const tx = (method: number, cents: number) => ({ id: Math.random(), method_id: method, price: cents });
  const methods = [{ id: '1', name: 'Espèces', guess: 'cash' as const }, { id: '2', name: 'CB', guess: 'card' as const }];
  it('compte les commandes réglées entre 5 h et 5 h, par moyen de paiement', () => {
    const orders = [
      { id: 1, created_at: '2026-12-11T12:00:00+01:00', closed_at: '2026-12-11T13:10:00+01:00', seats: 2, price: { final_amount_inc_tax: 4250, final_amount_exc_tax: 3864 }, transactions: [tx(2, 4250)] },
      { id: 2, created_at: '2026-12-11T23:00:00+01:00', closed_at: '2026-12-12T02:30:00+01:00', seats: 3, price: { final_amount_inc_tax: 3000 }, transactions: [tx(1, 5000), tx(1, -2000)] },
      { id: 2, created_at: '2026-12-11T23:00:00+01:00', closed_at: '2026-12-12T02:30:00+01:00', price: { final_amount_inc_tax: 3000 }, transactions: [tx(1, 3000)] },  // en double
      { id: 3, created_at: '2026-12-11T04:00:00+01:00', closed_at: '2026-12-11T04:50:00+01:00', price: { final_amount_inc_tax: 999 }, transactions: [tx(1, 999)] },   // la veille
      { id: 4, created_at: '2026-12-12T05:10:00+01:00', closed_at: '2026-12-12T05:20:00+01:00', price: { final_amount_inc_tax: 888 }, transactions: [tx(1, 888)] },   // le lendemain
      { id: 5, created_at: '2026-12-11T22:00:00+01:00', closed_at: null, price: { final_amount_inc_tax: 1500 }, transactions: [] },                                    // encore ouverte
      { id: 6, created_at: '2026-12-11T20:00:00+01:00', closed_at: '2026-12-11T20:05:00+01:00', status: 'cancelled', price: { final_amount_inc_tax: 700 }, transactions: [tx(2, 700)] },
      { id: 7, created_at: '2026-12-11T21:00:00+01:00', closed_at: '2026-12-11T21:30:00+01:00', price: { final_amount_inc_tax: 1200 },
        transactions: [{ method: { id: 9, name: 'Swile' }, amount: 1200 }] },
    ];
    const z = summarizeZelty(orders, methods, JOB, [{ id: 41, date: '2026-12-10', turnover: 1 }, { id: 42, date: '2026-12-11', turnover: 8450 }]);
    expect(z).toMatchObject({ ok: true, ca_ttc: 84.5, ca_ht: 38.64, tickets: 3, covers: 5, open_orders: 1, cancelled: 1, paid: 84.5, z_number: '42', z_ttc: 84.5 });
    expect(z.payments).toEqual([
      { id: '2', name: 'CB', amount: 42.5, guess: 'card' },
      { id: '1', name: 'Espèces', amount: 30, guess: 'cash' },
      { id: '9', name: 'Swile', amount: 12, guess: 'meal_card' },
    ]);
  });
  it('sans heure de règlement, prend l\'heure de la commande ; sans couverts, n\'en invente pas', () => {
    const z = summarizeZelty([{ id: 1, created_at: '2026-12-11 19:00:00', price: 1000, transactions: [{ id_method: 'abc', price: '1000', name: 'Chèque' }] }], [], JOB);
    expect(z).toMatchObject({ ca_ttc: 10, tickets: 1, covers: null, open_orders: 0, z_number: null });
    expect(z.payments).toEqual([{ id: 'abc', name: 'Chèque', amount: 10, guess: 'cheque' }]);
  });
});

describe('articles vendus', () => {
  it('plats et boissons par identifiant Zelty, plats d\'un menu, suppléments payants seulement, lignes annulées laissées', () => {
    const o = {
      id: 1, items: [
        { id: 9001, type: 'dish', item_id: 12, name: 'Burger test', quantity: 2,
          options: [{ name: 'Cheddar', price: 150 }, { name: 'Saignant', price: 0 }, { name: 'Bacon', price: { amount: 200 } }] },
        { id: 9002, type: 'menu', item_id: 40, name: 'Formule test', contents: [{ type: 'dish', item_id: 13, name: 'Salade test' }, { type: 'dish', dish_id: 14, name: 'Tarte test' }] },
        { id: 9003, type: 'menu', item_id: 41, name: 'Menu sans détail' },
        { id: 9004, type: 'dish', name: 'Limonade test' },
        { id: 9005, type: 'dish', item_id: 15, name: 'Plat annulé', cancelled: true },
      ],
    };
    expect(orderItems(o, '2026-12-11 13:10')).toEqual([
      { key: 'z:d:12', name: 'Burger test', kind: 'dish', at: '2026-12-11 13:10', qty: 2 },
      { key: 'n:o:cheddar', name: 'Cheddar', kind: 'option', at: '2026-12-11 13:10', qty: 2 },
      { key: 'n:o:bacon', name: 'Bacon', kind: 'option', at: '2026-12-11 13:10', qty: 2 },
      { key: 'z:d:13', name: 'Salade test', kind: 'dish', at: '2026-12-11 13:10', qty: 1 },
      { key: 'z:d:14', name: 'Tarte test', kind: 'dish', at: '2026-12-11 13:10', qty: 1 },
      { key: 'z:m:41', name: 'Menu sans détail', kind: 'menu', at: '2026-12-11 13:10', qty: 1 },
      { key: 'n:d:limonade-test', name: 'Limonade test', kind: 'dish', at: '2026-12-11 13:10', qty: 1 },
    ]);
    expect(orderItems({ id: 2 }, '2026-12-11 13:10')).toEqual([]);
  });
  it('les commandes réglées du jour seulement, regroupées à la minute du règlement', () => {
    const it2 = (id: number, name: string, quantity = 1) => ({ type: 'dish', item_id: id, name, quantity });
    const z = summarizeZelty([
      { id: 1, closed_at: '2026-12-11T13:10:20+01:00', price: 1000, items: [it2(12, 'Burger test'), it2(20, 'Coca test', 2)] },
      { id: 2, closed_at: '2026-12-11T13:10:50+01:00', price: 500, items: [it2(20, 'Coca test')] },
      { id: 3, closed_at: '2026-12-11T20:05:00+01:00', status: 'cancelled', price: 500, items: [it2(20, 'Coca test')] },
      { id: 4, closed_at: '2026-12-12T05:20:00+01:00', price: 500, items: [it2(20, 'Coca test')] },
      { id: 5, closed_at: null, created_at: '2026-12-11T22:00:00+01:00', price: 500, items: [it2(20, 'Coca test')] },
    ], [], JOB);
    expect(z.items).toEqual([
      { key: 'z:d:12', name: 'Burger test', kind: 'dish', at: '2026-12-11 13:10', qty: 1 },
      { key: 'z:d:20', name: 'Coca test', kind: 'dish', at: '2026-12-11 13:10', qty: 3 },
    ]);
  });
});

describe('paiements Yavin', () => {
  it('ventes acceptées moins remboursements, par réseau, avec les pourboires', () => {
    const y = summarizeYavin([
      { transactionId: 'a', amount: 4250, giftAmount: 0, scheme: 'CB', status: 'ok', type: 'debit', serialNumber: 'SN-1' },
      { transactionId: 'a', amount: 4250, giftAmount: 0, scheme: 'CB', status: 'ok', type: 'debit', serialNumber: 'SN-1' },   // en double
      { transactionId: 'b', amount: 1200, giftAmount: 200, scheme: 'VISA', status: 'ok', type: 'debit', serialNumber: 'SN-2' },
      { transactionId: 'c', amount: 900, scheme: 'CONECS', status: 'ok', type: 'debit' },
      { transactionId: 'd', amount: 500, scheme: 'CB', status: 'ko', type: 'debit' },
      { transactionId: 'e', amount: 1000, scheme: 'CB', status: 'ok', type: 'refund' },
    ]);
    expect(y).toEqual({
      ok: true, total: 53.5, gifts: 2, count: 3, refunds: 10, card: 44.5, meal: 9, other: 0,
      by_scheme: { CB: 32.5, VISA: 12, CONECS: 9 }, terminals: ['SN-1', 'SN-2'],
    });
  });
});

describe('forme des réponses', () => {
  it('garde les noms des champs, jamais un client', () => {
    expect(shape({ id: 5, closed_at: '2026-12-11T13:10:00+01:00', status: 'closed', comment: 'Table de M. Dupont',
      customer: { name: 'Dupont', phone: '0600000000' }, price: { final_amount_inc_tax: 4250 }, transactions: [{ method_id: 1, price: 4250, name: 'CB' }, {}] }))
      .toEqual({ id: 5, closed_at: '2026-12-11T13:10:00+01:00', status: 'closed', comment: '…', customer: '…', price: { final_amount_inc_tax: 4250 },
        transactions: [{ method_id: 1, price: 4250, name: 'string' }, '2 élément(s)'] });
  });
});

/** Faux Supabase, faux Zelty, faux Yavin. */
function fakes(opts: { zelty401?: boolean; jobs?: Job[] } = {}) {
  const calls: { url: string; init?: RequestInit }[] = [];
  const done: unknown[] = [];
  const sleeps: number[] = [];
  let first = true;
  const order = (id: number, closed: string, cents: number, method: number) =>
    ({ id, created_at: closed, closed_at: closed, seats: 1, price: { final_amount_inc_tax: cents }, transactions: [{ method_id: method, price: cents }] });
  const fetchFn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    calls.push({ url, init });
    const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status });
    if (url === `${BASE}/rest/v1/rpc/cash_sync_batch`) {
      return json({ jobs: opts.jobs ?? [JOB], zelty_key: 'cle-zelty-test', yavin_key: 'cle-yavin-test', serials: ['SN-1'] });
    }
    if (url === `${BASE}/rest/v1/rpc/cash_sync_done`) { done.push(JSON.parse(String(init?.body))); return new Response(null, { status: 204 }); }
    if (url.startsWith(ZELTY)) {
      if (opts.zelty401) return json({ error: 'Unauthorized' }, 401);
      if (first) { first = false; return json({ error: 'Too many requests' }, 429); }
      const u = new URL(url);
      if (u.pathname.endsWith('/transaction-methods')) return json({ transaction_methods: [{ id: 1, name: 'Espèces' }, { id: 2, name: 'CB' }] });
      if (u.pathname.endsWith('/closures')) return json({ closures: [{ id: 77, date: '2026-12-11', turnover: 0 }] });
      if (u.pathname.endsWith('/orders')) {
        const off = Number(u.searchParams.get('offset'));
        if (off === 0) return json({ orders: Array.from({ length: 200 }, (_, i) => order(i + 1, '2026-12-11T19:00:00+01:00', 1000, 1)) });
        return json({ orders: [order(500, '2026-12-12T01:00:00+01:00', 2550, 2), order(501, '2026-12-12T06:00:00+01:00', 9999, 2)] });
      }
    }
    if (url === YAVIN) {
      const b = JSON.parse(String(init?.body));
      if (b.offset === 0) return json({ total: 2, limit: 200, offset: 0, count: 2, transactions: [
        { transactionId: 'y1', amount: 2550, giftAmount: 150, scheme: 'CB', status: 'ok', type: 'debit', serialNumber: 'SN-1' },
        { transactionId: 'y2', amount: 300, scheme: 'CB', status: 'ko', type: 'debit', serialNumber: 'SN-1' }] });
      return json({ total: 2, transactions: [] });
    }
    return json({ error: `inattendu ${url}` }, 404);
  }) as typeof fetch;
  const sleep = async (ms: number) => { sleeps.push(ms); };
  return { calls, done, sleeps, fetchFn, sleep };
}

describe('un appel de la fonction', () => {
  it('lit Zelty et Yavin pour le jour demandé et rend compte à la base, sans jamais renvoyer les clés', async () => {
    const f = fakes();
    const out = await run({ url: BASE, serviceKey: 'service' }, f.fetchFn, f.sleep);
    expect(out).toEqual({ jobs: 1, read: 1 });
    const zeltyCalls = f.calls.filter((c) => c.url.startsWith(ZELTY));
    expect(zeltyCalls.every((c) => (c.init?.headers as Record<string, string>).Authorization === 'Bearer cle-zelty-test')).toBe(true);
    const orders = zeltyCalls.filter((c) => c.url.includes('/orders?'));
    expect(orders).toHaveLength(2);
    const q = new URL(orders[0].url).searchParams;
    expect([q.get('from'), q.get('to'), q.getAll('expand[]'), q.get('limit')]).toEqual(['2026-12-11', '2026-12-13', ['transactions', 'transactions.method'], '200']);
    // Une demande par seconde au plus chez Zelty, et une reprise après « trop de demandes ».
    expect(f.sleeps.some((ms) => ms === 2000)).toBe(true);
    const y = f.calls.find((c) => c.url === YAVIN)!;
    expect((y.init?.headers as Record<string, string>)['Yavin-Secret']).toBe('cle-yavin-test');
    expect(JSON.parse(String(y.init?.body))).toEqual({ startDate: '2026-12-11', startTime: '05:00:00', endDate: '2026-12-12', endTime: '05:00:00',
      timezone: 'Europe/Paris', limit: 200, offset: 0, serialNumbers: ['SN-1'] });

    expect(f.done).toHaveLength(1);
    const p = (f.done[0] as { p: { results: { day: string; zelty: Record<string, unknown>; yavin: Record<string, unknown> }[]; methods: unknown[]; terminals: string[] } }).p;
    expect(JSON.stringify(p)).not.toMatch(/cle-zelty-test|cle-yavin-test/);
    expect(p.methods).toEqual([{ id: '1', name: 'Espèces', guess: 'cash' }, { id: '2', name: 'CB', guess: 'card' }]);
    expect(p.terminals).toEqual(['SN-1']);
    const r = p.results[0];
    expect(r.day).toBe('2026-12-11');
    expect(r.zelty).toMatchObject({ ok: true, ca_ttc: 2025.5, tickets: 201, covers: 201, z_number: '77',
      payments: [{ id: '1', name: 'Espèces', amount: 2000, guess: 'cash' }, { id: '2', name: 'CB', amount: 25.5, guess: 'card' }] });
    expect(r.zelty.diag).toMatchObject({ orders_read: 202, pages: 2 });
    expect(r.yavin).toMatchObject({ ok: true, total: 25.5, gifts: 1.5, count: 1, by_scheme: { CB: 25.5 } });
  });

  it('une clé Zelty refusée n\'empêche pas Yavin', async () => {
    const f = fakes({ zelty401: true });
    await run({ url: BASE, serviceKey: 'service' }, f.fetchFn, f.sleep);
    const r = (f.done[0] as { p: { results: { zelty: unknown; yavin: { ok: boolean } }[] } }).p.results[0];
    expect(r.zelty).toEqual({ ok: false, error: 'clé refusée (401)' });
    expect(r.yavin.ok).toBe(true);
  });

  it('rien à lire : ni Zelty ni Yavin ne sont appelés', async () => {
    const f = fakes({ jobs: [] });
    expect(await run({ url: BASE, serviceKey: 'service' }, f.fetchFn, f.sleep)).toEqual({ jobs: 0, read: 0 });
    expect(f.calls.map((c) => c.url)).toEqual([`${BASE}/rest/v1/rpc/cash_sync_batch`]);
  });

  it('sur Supabase, répond tout de suite et lit en arrière-plan', async () => {
    const f = fakes();
    const pending: Promise<unknown>[] = [];
    const res = await handler(new Request('https://x/functions/v1/caisse', { method: 'POST', body: '{}' }), { url: BASE, serviceKey: 'service' },
      f.fetchFn, (p) => pending.push(p), f.sleep);
    expect(res.status).toBe(202);
    await Promise.all(pending);
    expect(f.done).toHaveLength(1);
    const plain = await handler(new Request('https://x/functions/v1/caisse', { method: 'POST', body: '{}' }), { url: BASE, serviceKey: 'service' },
      fakes({ jobs: [] }).fetchFn, undefined, f.sleep);
    expect(await plain.json()).toEqual({ v: VERSION, ok: true, jobs: 0, read: 0 });
  });
});

describe('la clé de service', () => {
  it('prend la nouvelle clé « secret » d\'abord, l\'ancienne ensuite, sans doublon', () => {
    const env: Record<string, string> = {
      SUPABASE_SECRET_KEYS: JSON.stringify({ autre: 'sb_secret_autre', default: 'sb_secret_defaut' }),
      SUPABASE_SERVICE_ROLE_KEY: 'eyJ.ancienne.cle',
    };
    expect(serviceKeys((k) => env[k])).toEqual(['sb_secret_defaut', 'sb_secret_autre', 'eyJ.ancienne.cle']);
    expect(serviceKeys((k) => ({ SUPABASE_SECRET_KEYS: 'pas du json', SUPABASE_SERVICE_ROLE_KEY: 'eyJ.x' } as Record<string, string>)[k])).toEqual(['eyJ.x']);
    expect(serviceKeys(() => undefined)).toEqual([]);
  });

  it('une clé « sb_ » va seulement dans « apikey », l\'ancienne aussi dans « Authorization »', () => {
    expect(keyHeaders('sb_secret_x')).toEqual({ apikey: 'sb_secret_x' });
    expect(keyHeaders('eyJ.x')).toEqual({ apikey: 'eyJ.x', Authorization: 'Bearer eyJ.x' });
  });

  /** Une base qui n'accepte que la clé donnée. */
  const base = (good: string) => {
    const seen: string[] = [];
    const fetchFn = (async (_u: RequestInfo | URL, init?: RequestInit) => {
      const h = init?.headers as Record<string, string>;
      seen.push(h.apikey);
      if (h.apikey !== good) return new Response(JSON.stringify({ message: 'Invalid API key' }), { status: 401 });
      return new Response(JSON.stringify({ jobs: [] }), { status: 200 });
    }) as typeof fetch;
    return { seen, fetchFn };
  };

  it('une clé refusée laisse essayer la suivante, puis garde celle qui marche', async () => {
    const b = base('eyJ.ancienne.cle');
    const rpc = baseClient({ url: BASE, serviceKey: ['sb_secret_desactivee', 'eyJ.ancienne.cle'] }, b.fetchFn);
    expect(await rpc('cash_sync_batch')).toEqual({ jobs: [] });
    expect(await rpc('cash_sync_batch')).toEqual({ jobs: [] });
    expect(b.seen).toEqual(['sb_secret_desactivee', 'eyJ.ancienne.cle', 'eyJ.ancienne.cle']);
  });

  it('sur Supabase, une clé refusée se voit dans la réponse (que la base garde), sans jamais la montrer', async () => {
    const b = base('la-bonne');
    let started = false;
    const res = await handler(new Request('https://x/functions/v1/caisse', { method: 'POST', body: '{}' }),
      { url: BASE, serviceKey: ['sb_secret_refusee'] }, b.fetchFn, () => { started = true; });
    expect(res.status).toBe(500);
    const body = await res.json() as { v: string; ok: boolean; error: string };
    expect(body).toMatchObject({ v: VERSION, ok: false });
    expect(body.error).toMatch(/^cash_sync_batch : 401 .*Invalid API key/);
    expect(JSON.stringify(body)).not.toMatch(/sb_secret_refusee/);
    expect(started).toBe(false);
    const none = await handler(new Request('https://x/functions/v1/caisse', { method: 'POST', body: '{}' }),
      { url: BASE, serviceKey: [] }, b.fetchFn, () => { started = true; });
    expect(((await none.json()) as { error: string }).error).toMatch(/aucune clé de service/);
  });
});
