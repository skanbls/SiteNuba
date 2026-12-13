import { describe, expect, it } from 'vitest';
import { VERSION } from '../../supabase/functions/caisse/index';
import { CAISSE_VERSION, calc, cashStats, cashTotal, closingsCsv, kickBusy, kickDiagnosis, maxGap, num, type CashClosing, type KickCheck } from './cash';

const blank = { counts: {}, expenses: [], float_start: '', float_end: '', z_cash: '', z_card: '', z_meal: '', z_cheque: '', card_counted: '', meal_counted: '', cheque_counted: '' };

describe('fermeture de caisse', () => {
  it('compte les espèces et calcule les écarts comme la base', () => {
    expect(num('12,50')).toBe(12.5);
    expect(num('')).toBeNull();
    expect(cashTotal({ 5000: '4', 2000: 5, 1000: '3', 500: 1, 200: 1, 50: '1' })).toBe(337.5);
    expect(cashTotal({})).toBeNull();
    const c = calc({ ...blank, counts: { 5000: 4, 2000: 5, 1000: 3, 500: 1, 200: 1, 50: 1 }, expenses: [{ amount: '12,5' }],
      float_start: '150', z_cash: '200', float_end: '150', z_card: '700', card_counted: '699', z_meal: '100', meal_counted: '' });
    expect(c).toMatchObject({ counted: 337.5, expenses: 12.5, expected: 337.5, cashGap: 0, cardGap: -1, mealGap: null, deposit: 187.5 });
    expect(maxGap(c)).toBe(1);
  });

  it('avec Zelty et Yavin, compare le terminal aux cartes et titres par carte encaissés', () => {
    const c = calc({ ...blank, counts: { 5000: 7 }, float_start: '150', z_cash: '200', float_end: '150', z_card: '650', z_meal: '150', z_meal_card: '50', tpe_total: 705 });
    expect(c).toMatchObject({ counted: 350, expected: 350, cashGap: 0, cardGap: 5, deposit: 200 });
    expect(calc({ ...blank, z_card: '650', card_counted: '640', tpe_total: null }).cardGap).toBe(-10);
  });

  it('fait les chiffres du tableau de bord', () => {
    const mk = (day: string, z: number, covers = 10, status: 'closed' | 'draft' = 'closed') => ({ day, status, z_total: z, z_covers: covers, z_card: z / 2, z_cash: z / 4, z_meal: 0, z_cheque: 0, z_other: 0, cash_gap: -1 } as unknown as CashClosing);
    const s = cashStats([mk('2026-11-24', 1000), mk('2026-11-20', 500), mk('2026-11-12', 300), mk('2026-10-20', 800), mk('2026-11-25', 9999, 1, 'draft')], '2026-11-25');
    expect(s.last?.day).toBe('2026-11-24');
    expect(s.week).toEqual({ ca: 1500, covers: 20, days: 2, previous: 300 });
    expect(s.month).toMatchObject({ ca: 1800, days: 3, previousSamePeriod: 800, card: 900, gaps: -3 });
    expect(s.series.labels).toHaveLength(30);
    expect(s.series.ca[28]).toBe(1000);   // le 24
    expect(s.series.ca[29]).toBeNull();   // brouillon du 25
  });

  it('exporte un mois en CSV pour la comptable', () => {
    const csv = closingsCsv([{ day: '2026-11-24', z_number: 'Z-1', z_total: 1234.5, note: 'Rendu ; erreur\nde monnaie', closed_by: 'p1', expenses_total: 12,
      expenses: [{ id: 'a', label: 'Glaçons', amount: 8, receipt: true }, { id: 'b', label: 'Pain', amount: 4, receipt: false }] } as unknown as CashClosing], new Map([['p1', 'Théo']]));
    const [head, row] = csv.split('\r\n');
    expect(head.startsWith('Jour;N° de Z;CA TTC')).toBe(true);
    expect(row).toContain('2026-11-24;Z-1;1234,5;');
    expect(row).toContain(';Théo;Rendu erreur de monnaie');
    expect(head).toContain(';Dépenses;Factures jointes;');
    expect(row).toContain(';12;1/2;');   // dépenses, puis factures jointes
    expect(head).toContain(';CB (terminal);Terminal Yavin;Écart espèces;');
    expect(row).toContain(';Z recopié;Théo;');
  });
});

describe('pourquoi la fonction « caisse » ne répond pas', () => {
  const base: KickCheck = { net: true, function_url: 'https://p.supabase.co/functions/v1/caisse', kicked_at: '2026-12-12T10:00:00Z', response: null,
    sync: { status: 'queued', tries: 0, error: '' } };
  const said = (status: number | null, body = '', more: Partial<KickCheck> = {}) =>
    kickDiagnosis({ ...base, response: { status, timed_out: false, error: null, body }, ...more });

  it('la marque du code suit celle de la fonction', () => expect(CAISSE_VERSION).toBe(VERSION));

  it('dit la cause selon la réponse de Supabase', () => {
    expect(said(404, '{"code":"NOT_FOUND","message":"Requested function was not found"}').text).toMatch(/ne trouve pas de fonction à l'adresse …\/functions\/v1\/caisse.*Delete function/);
    const jwt = said(401, '{"code":401,"message":"Missing authorization header"}');
    expect(jwt.text).toMatch(/Verify JWT with legacy secret/);
    expect(jwt.text).toMatch(/Enforce JWT verification/);
    expect(jwt.detail).toBe('Réponse de Supabase : 401 · {"code":401,"message":"Missing authorization header"} · jour : queued, 0 essai');
    expect(said(503, '{"code":"BOOT_ERROR","message":"Function failed to start"}').text).toMatch(/ne démarre pas.*Copier le code/);
    expect(said(500, `{"v":"${VERSION}","ok":false,"error":"cash_sync_batch : 401 {\\"message\\":\\"Invalid API key\\"}"}`).text).toMatch(/refuse sa clé de service/);
    expect(said(500, `{"v":"${VERSION}","ok":false,"error":"cash_sync_batch : 404 {\\"code\\":\\"PGRST202\\"}"}`).text).toMatch(/0035 puis la 0037/);
    expect(said(202, '{"ok":true,"started":true}').text).toMatch(/ancien code/);
    expect(said(202, `{"v":"${VERSION}","ok":true,"started":true,"jobs":1}`, { sync: { status: 'running', tries: 1, error: '' } }).text).toMatch(/pas finie/);
    expect(said(202, '{"ok":true,"started":true}', { sync: { status: 'running', tries: 1, error: '' } }).text).toMatch(/pas finie/);
    const busy = said(202, `{"v":"${VERSION}","ok":true,"started":true,"jobs":3}`);
    expect(busy.text).toMatch(/d'abord d'autres jours en attente/);
    expect(busy.detail).toBe(`Réponse de Supabase : 202 · {"v":"${VERSION}","ok":true,"started":true,"jobs":3} · jour : queued, 0 essai`);
    expect(kickBusy({ ...base, response: { status: 202, timed_out: false, error: null, body: `{"v":"${VERSION}","ok":true,"started":true}` } })).toBe(true);
    expect(kickBusy({ ...base, response: { status: 200, timed_out: false, error: null, body: `{"v":"${VERSION}","ok":true,"jobs":0,"read":0}` } })).toBe(false);
    expect(kickBusy({ ...base, response: { status: 401, timed_out: false, error: null, body: '{}' } })).toBe(false);
  });

  it('avant la réponse : pg_net, adresse, appel', () => {
    expect(kickDiagnosis({ ...base, net: false }).text).toMatch(/pg_net/);
    expect(kickDiagnosis({ ...base, function_url: '' }).text).toMatch(/adresse de la fonction/);
    expect(kickDiagnosis({ ...base, kicked_at: null }).detail).toMatch(/^Fonction pas appelée/);
    expect(kickDiagnosis(base).text).toMatch(/pas encore rendu/);
    expect(kickDiagnosis({ ...base, response: { status: null, timed_out: true, error: 'Timeout', body: null } }).text).toMatch(/pas répondu à temps/);
    expect(kickDiagnosis({ ...base, response: { status: null, timed_out: false, error: 'Couldn\'t resolve host', body: null } }).text).toMatch(/pas arrivé.*resolve host/);
    expect(kickDiagnosis(null).text).toMatch(/ne répond pas/);
  });
});
