// Fonction Edge « caisse » de Nuba Gestion : lit les ventes dans Zelty (la caisse) et les paiements dans Yavin
// (le terminal CB), pour la fermeture de caisse et l'onglet « Ventes du jour » du tableau de bord.
// Depuis « caisse-3 », elle rend aussi les articles vendus (plats, boissons, suppléments payants) : la base
// les sort du stock d'après les fiches techniques.
//
// À installer une seule fois dans Supabase : Edge Functions, « Deploy a new function », « Via Editor »,
// nom « caisse », coller ce fichier en entier, Deploy ; puis, dans ses réglages (Details), couper
// « Verify JWT with legacy secret » (ancien nom : « Enforce JWT verification ») : la base l'appelle sans jeton.
// Ce réglage peut se remettre seul après un Deploy : le vérifier à chaque fois.
// Les clés de Zelty et de Yavin sont dans le coffre de la base (Vault) sous « zelty_api_key » et « yavin_api_key » :
// la fonction les reçoit de la base avec le travail à faire. L'adresse du projet et sa clé de service sont
// fournies par Supabase (la nouvelle clé « secret » d'abord, l'ancienne « service_role » sinon). Rien d'autre à recopier.
//
// Chaque appel lit les jours en attente dans `cash_sync` (3 au plus), puis rend compte à la base.
// L'appeler sans raison ne fait rien d'autre : il n'y a rien à protéger.

declare const Deno: { serve: (h: (r: Request) => Promise<Response>) => void; env: { get: (k: string) => string | undefined } } | undefined;
declare const EdgeRuntime: { waitUntil: (p: Promise<unknown>) => void } | undefined;

export const ZELTY = 'https://api.zelty.fr/2.11';
export const YAVIN = 'https://api.yavin.com/api/v5/pos/transactions/';

export type Kind = 'cash' | 'card' | 'meal_card' | 'meal_paper' | 'cheque' | 'other';
export interface Job { day: string; from_local: string; until_local: string }
export interface Method { id: string; name: string; guess: Kind }
type Obj = Record<string, unknown>;
type Sleep = (ms: number) => Promise<unknown>;

const isObj = (v: unknown): v is Obj => !!v && typeof v === 'object' && !Array.isArray(v);
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const norm = (s: string) => s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();

export function num(v: unknown): number | null {
  const n = typeof v === 'number' ? v : typeof v === 'string' && v.trim() !== '' ? Number(v.replace(',', '.')) : NaN;
  return Number.isFinite(n) ? n : null;
}

/** La sorte d'un moyen de paiement d'après son nom : le gérant corrige dans Administration si besoin. */
export function guessKind(name: unknown, type?: unknown): Kind {
  const n = ` ${norm(`${typeof name === 'string' ? name : ''} ${typeof type === 'string' ? type : ''}`)} `;
  if (/espece|\bcash\b|liquide|numeraire/.test(n)) return 'cash';
  if (/conecs|swile|bimpli|pluxee|apetiz|carte.*(titre|ticket|resto|dej|\btr\b)|(titre|ticket|resto|\btr\b).*carte|\bctr\b/.test(n)) return 'meal_card';
  if (/titre|ticket.*rest|\btr\b|restaurant|cheque.?dej|dejeuner|\bup\b|sodexo|edenred/.test(n)) return 'meal_paper';
  if (/ancv|vacances/.test(n)) return 'other';
  if (/cheque|\bchq\b/.test(n)) return 'cheque';
  if (/\bcb\b|carte|visa|master|amex|american|\btpe\b|card|yavin|contact|bancaire|maestro|apple|google/.test(n)) return 'card';
  return 'other';
}

const parisFmt = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
});

/** Une date lue chez Zelty, en heure de Paris « AAAA-MM-JJ HH:MM:SS ». Sans fuseau, elle est déjà à l'heure de Paris. */
export function parisLocal(v: unknown): string | null {
  if (v == null || v === '') return null;
  if (typeof v === 'string') {
    const m = /^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2})(:\d{2})?(\.\d+)?$/.exec(v.trim());
    if (m) return `${m[1]} ${m[2]}${m[3] ?? ':00'}`;
  }
  const d = typeof v === 'number' ? new Date(v < 1e12 ? v * 1000 : v) : new Date(String(v));
  if (Number.isNaN(d.getTime())) return null;
  const p = Object.fromEntries(parisFmt.formatToParts(d).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}:${p.second}`;
}

export function addDays(day: string, n: number): string {
  const d = new Date(`${day}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

/** La forme d'une réponse, pour le réglage : noms des champs, nombres et dates ; jamais de nom ni de coordonnées de client. */
export function shape(v: unknown, key = '', depth = 0): unknown {
  if (/custom|client|mail|phone|tel|address|adress|first.?name|last.?name|comment|note|card.?num|\bpan\b|holder|loyalty/i.test(key)) return '…';
  if (Array.isArray(v)) return v.length ? [shape(v[0], key, depth + 1), `${v.length} élément(s)`] : [];
  if (isObj(v)) {
    if (depth > 4) return '{…}';
    return Object.fromEntries(Object.entries(v).slice(0, 40).map(([k, x]) => [k, shape(x, k, depth + 1)]));
  }
  if (typeof v === 'number' || typeof v === 'boolean' || v == null) return v;
  if (typeof v === 'string' && /(_at|date|status|type|mode|scheme|currency|time)$/i.test(key)) return v.slice(0, 40);
  return typeof v;
}

const errText = (e: unknown) => String((e as Error)?.message ?? e).slice(0, 200);

// ---------- Zelty -------------------------------------------------------------------------------
function orderCents(o: Obj, field: 'inc' | 'exc'): number | null {
  const p = o.price;
  if (isObj(p)) return num(field === 'inc' ? (p.final_amount_inc_tax ?? p.amount_inc_tax ?? p.total_inc_tax ?? p.amount) : (p.final_amount_exc_tax ?? p.amount_exc_tax));
  return field === 'inc' ? num(o.final_amount_inc_tax ?? p ?? o.total ?? o.amount) : num(o.final_amount_exc_tax);
}

function txCents(t: Obj): number | null {
  const p = t.price ?? t.amount ?? t.value ?? t.total;
  if (isObj(p)) return num(p.amount ?? p.final_amount_inc_tax ?? p.value);
  return num(p);
}

function slug(s: string) {
  return norm(s).replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 30) || 'inconnu';
}

function txMethod(t: Obj): { id: string; name: string } {
  const m = isObj(t.method) ? t.method : isObj(t.transaction_method) ? t.transaction_method : null;
  const raw = t.method_id ?? t.id_method ?? t.transaction_method_id ?? t.id_transaction_method ?? m?.id
    ?? (typeof t.method === 'number' || typeof t.method === 'string' ? t.method : null);
  const name = String(m?.name ?? t.method_name ?? t.name ?? '');
  const id = raw == null || raw === '' ? `nom-${slug(name)}` : String(raw).replace(/[^A-Za-z0-9_-]/g, '').slice(0, 40) || `nom-${slug(name)}`;
  return { id, name };
}

/** Le premier tableau d'objets trouvé sous l'un de ces noms. */
function firstList(o: Obj, names: string[]): Obj[] {
  for (const n of names) {
    const v = o[n];
    if (Array.isArray(v) && v.some(isObj)) return v.filter(isObj);
  }
  return [];
}

const ITEM_LISTS = ['items', 'contents', 'order_items', 'order_contents', 'lines', 'order_lines', 'dishes', 'products', 'articles'];
const MENU_LISTS = ['contents', 'items', 'parts', 'dishes', 'menu_contents', 'menu_items', 'products', 'elements', 'choices'];
const OPTION_LISTS = ['options', 'modifiers', 'supplements', 'extras', 'option_values', 'additions'];

function itemName(it: Obj): string {
  const sub = [it.dish, it.item, it.product, it.menu, it.option, it.value].find(isObj);
  const v = it.name ?? it.label ?? it.title ?? it.dish_name ?? it.item_name ?? it.product_name ?? it.option_name ?? it.value_name ?? sub?.name;
  return typeof v === 'string' ? v.trim().slice(0, 120) : '';
}

/** L'identifiant du plat dans le catalogue Zelty (jamais celui de la ligne de commande). */
function itemId(it: Obj): string {
  const sub = [it.dish, it.item, it.product, it.menu, it.option, it.value].find(isObj);
  const v = it.item_id ?? it.id_item ?? it.dish_id ?? it.id_dish ?? it.menu_id ?? it.id_menu ?? it.product_id ?? it.id_product
    ?? it.option_value_id ?? it.id_option_value ?? it.option_id ?? it.id_option ?? sub?.id;
  return v == null ? '' : String(v).replace(/[^A-Za-z0-9_-]/g, '').slice(0, 40);
}

function itemCancelled(it: Obj) {
  return it.cancelled === true || it.canceled === true || it.deleted === true || !!it.cancelled_at || !!it.deleted_at
    || /cancel|annul|delet|supprim/i.test(String(it.status ?? it.state ?? ''));
}

/** Prix d'une option, si on le trouve : une option gratuite (cuisson, « sans oignon ») ne consomme rien de suivi. */
function optionCents(o: Obj): number | null {
  const p = o.price ?? o.amount ?? o.price_inc_tax ?? o.final_amount_inc_tax;
  if (isObj(p)) return num(p.final_amount_inc_tax ?? p.amount_inc_tax ?? p.amount ?? p.value);
  return num(p);
}

export interface SoldItem { key: string; name: string; kind: 'dish' | 'menu' | 'option'; at: string; qty: number }

/**
 * Les articles d'une commande : plats et boissons ; d'un menu (formule), ses plats s'ils sont donnés, sinon le menu ;
 * les suppléments payants. Clé : identifiant Zelty du plat (z:…), sinon le nom (n:…).
 */
export function orderItems(o: Obj, at: string): SoldItem[] {
  const out: SoldItem[] = [];
  const push = (it: Obj, kind: SoldItem['kind'], qty: number) => {
    const name = itemName(it), id = itemId(it);
    if (!name && !id) return;
    const key = id ? `z:${kind[0]}:${id}` : `n:${kind[0]}:${slug(name)}`;
    out.push({ key, name: name || `Article Zelty n° ${id}`, kind, at, qty });
  };
  const walk = (it: Obj, mult: number, depth: number) => {
    if (itemCancelled(it)) return;
    const q = num(it.quantity ?? it.qty ?? it.count ?? it.amount_quantity);
    const qty = (q != null && q > 0 && q < 1000 ? q : 1) * mult;
    const type = norm(String(it.type ?? it.item_type ?? it.kind ?? ''));
    const subs = depth < 3 ? firstList(it, MENU_LISTS) : [];
    if (subs.length && (/menu|formule|combo|bundle/.test(type) || type === '')) {
      subs.forEach((s) => walk(s, qty, depth + 1));
    } else {
      push(it, /menu|formule/.test(type) ? 'menu' : 'dish', qty);
    }
    for (const op of firstList(it, OPTION_LISTS)) {
      if (itemCancelled(op)) continue;
      const c = optionCents(op);
      if (c === 0) continue;
      const oq = num(op.quantity ?? op.qty ?? op.count);
      push(op, 'option', (oq != null && oq > 0 && oq < 1000 ? oq : 1) * qty);
    }
  };
  for (const it of firstList(o, ITEM_LISTS)) walk(it, 1, 0);
  return out;
}

function isCancelled(o: Obj) {
  return o.cancelled === true || o.canceled === true || !!o.cancelled_at || !!o.canceled_at
    || /cancel|annul/i.test(String(o.status ?? '')) || /cancel|annul/i.test(String(o.state ?? ''));
}

/** Les ventes d'un jour de service : commandes réglées entre `from` et `until` (heure de Paris), par moyen de paiement. Montants Zelty en centimes. */
export function summarizeZelty(orders: unknown[], methods: Method[], job: Job, closures: unknown[] = []) {
  const byId = new Map(methods.map((m) => [m.id, m]));
  const list = orders.filter(isObj);
  const hasClosed = list.some((o) => 'closed_at' in o);
  const inside = (t: string | null) => !!t && t >= job.from_local && t < job.until_local;
  let ca = 0, ht = 0, tickets = 0, covers = 0, seats = false, open = 0, cancelled = 0;
  const pay = new Map<string, { id: string; name: string; cents: number }>();
  const seen = new Set<string>();
  const sold = new Map<string, SoldItem>();
  for (const o of list) {
    const key = o.id == null ? '' : String(o.id);
    if (key && seen.has(key)) continue;
    if (key) seen.add(key);
    if (hasClosed && !o.closed_at) {
      if (!isCancelled(o) && inside(parisLocal(o.created_at))) open++;
      continue;
    }
    const paidAt = parisLocal(hasClosed ? o.closed_at : (o.created_at ?? o.date));
    if (!inside(paidAt)) continue;
    if (isCancelled(o)) { cancelled++; continue; }
    // Les articles, à la minute du règlement (heure de Paris).
    for (const it of orderItems(o, paidAt!.slice(0, 16))) {
      const k = `${it.key}|${it.at}`;
      const e = sold.get(k);
      if (e) e.qty += it.qty;
      else if (sold.size < 5000) sold.set(k, { ...it });
    }
    ca += orderCents(o, 'inc') ?? 0;
    ht += orderCents(o, 'exc') ?? 0;
    tickets++;
    const s = num(o.seats ?? o.covers ?? o.nb_covers ?? o.guests);
    if (s != null && s > 0) { covers += s; seats = true; }
    for (const t of arr(o.transactions)) {
      if (!isObj(t)) continue;
      const c = txCents(t);
      if (c == null) continue;
      const m = txMethod(t);
      const e = pay.get(m.id) ?? { id: m.id, name: m.name || byId.get(m.id)?.name || '', cents: 0 };
      e.cents += c;
      pay.set(m.id, e);
    }
  }
  const payments = [...pay.values()].map((p) => ({ id: p.id, name: p.name, amount: Math.round(p.cents) / 100, guess: byId.get(p.id)?.guess ?? guessKind(p.name) }));
  const paid = payments.reduce((n, p) => n + Math.round(p.amount * 100), 0);
  // Le ticket Z : la clôture Zelty du jour, s'il y en a une.
  const z = closures.filter(isObj).find((c) => String(c.date ?? '').slice(0, 10) === job.day);
  return {
    ok: true as const,
    ca_ttc: Math.round(ca) / 100,
    ca_ht: ht ? Math.round(ht) / 100 : null,
    tickets,
    covers: seats ? covers : null,
    open_orders: open,
    cancelled,
    paid: paid / 100,
    z_number: z?.id != null ? String(z.id) : null,
    z_ttc: z ? (num(z.turnover) ?? 0) / 100 : null,
    payments,
    items: [...sold.values()].map((s) => ({ ...s, qty: Math.round(s.qty * 1000) / 1000 })),
  };
}

/** Un client Zelty : une demande par seconde au plus, reprise sur « trop de demandes » ou panne passagère. */
export function zeltyClient(key: string, fetchFn: typeof fetch, sleep: Sleep) {
  let last = 0;
  return async function get(path: string): Promise<unknown> {
    for (let i = 0; ; i++) {
      const wait = last + 1100 - Date.now();
      if (wait > 0) await sleep(wait);
      last = Date.now();
      const r = await fetchFn(`${ZELTY}${path}`, { headers: { Authorization: `Bearer ${key}`, Accept: 'application/json' } });
      if ([423, 425, 429, 502, 503, 504].includes(r.status) && i < 3) { await sleep(2000 * (i + 1)); continue; }
      const text = await r.text();
      let j: unknown = null;
      try { j = JSON.parse(text); } catch { /* réponse illisible */ }
      const msg = isObj(j) ? String(j.error ?? j.message ?? j.ret ?? '') : '';
      if (r.status === 401 || r.status === 403) throw new Error(`clé refusée (${r.status})`);
      if (!r.ok) throw new Error(`${r.status} ${msg || text.slice(0, 120)}`.trim());
      if (j == null) throw new Error('réponse illisible');
      if (isObj(j) && typeof j.errno === 'number' && j.errno !== 0) throw new Error(`erreur ${j.errno} ${msg}`.trim());
      return j;
    }
  };
}

export async function zeltyMethods(get: (p: string) => Promise<unknown>): Promise<Method[]> {
  const j = await get('/transaction-methods');
  const list = arr(isObj(j) ? (j.transaction_methods ?? j.methods ?? j.data) : j).filter(isObj);
  return list.slice(0, 60).map((m) => {
    const name = String(m.name ?? '');
    const id = m.id == null ? `nom-${slug(name)}` : String(m.id).replace(/[^A-Za-z0-9_-]/g, '').slice(0, 40);
    return { id, name, guess: guessKind(name, m.type) };
  });
}

export async function readZelty(job: Job, get: (p: string) => Promise<unknown>, methods: Method[]) {
  const orders: unknown[] = [];
  let pages = 0;
  for (let off = 0; pages < 40; off += 200) {
    const q = new URLSearchParams({ from: job.day, to: addDays(job.day, 2) });
    q.append('expand[]', 'transactions');
    q.append('expand[]', 'transactions.method');
    q.set('limit', '200');
    q.set('offset', String(off));
    const j = await get(`/orders?${q}`);
    const list = arr(isObj(j) ? (j.orders ?? j.data) : j);
    orders.push(...list);
    pages++;
    if (list.length < 200) break;
  }
  let closures: unknown[] = [];
  try {
    const j = await get(`/closures?${new URLSearchParams({ after: addDays(job.day, -1), before: addDays(job.day, 2), limit: '50' })}`);
    closures = arr(isObj(j) ? (j.closures ?? j.data) : j);
  } catch { /* le numéro du Z est facultatif */ }
  const sample = orders.filter(isObj).find((o) => arr(o.transactions).length > 0) ?? orders[0];
  const z = summarizeZelty(orders, methods, job, closures);
  return {
    ...z,
    diag: {
      orders_read: orders.length, pages, items_read: z.items.length,
      order: shape(sample), closure: shape(closures[0]),
      method_names: methods.map((m) => `${m.id} ${m.name}`).slice(0, 30),
    },
  };
}

// ---------- Yavin -------------------------------------------------------------------------------
/** Les paiements acceptés du terminal : ventes moins remboursements, en euros (Yavin compte en centimes). */
export function summarizeYavin(txs: unknown[]) {
  let total = 0, gifts = 0, count = 0, refunds = 0, card = 0, meal = 0, other = 0;
  const byScheme: Record<string, number> = {};
  const terminals = new Set<string>();
  const seen = new Set<string>();
  for (const t of txs) {
    if (!isObj(t)) continue;
    const id = String(t.transactionId ?? t.transaction_id ?? '');
    if (id && seen.has(id)) continue;
    if (id) seen.add(id);
    if (String(t.status ?? '').toLowerCase() !== 'ok') continue;
    const a = num(t.amount) ?? 0;
    const g = num(t.giftAmount ?? t.gift_amount) ?? 0;
    const sign = /credit|refund|reversal|cancel|rembours|annul/i.test(String(t.type ?? 'debit')) ? -1 : 1;
    if (sign < 0) refunds += a; else count++;
    total += sign * a;
    gifts += sign * g;
    const scheme = String(t.scheme ?? '').toUpperCase() || 'AUTRE';
    byScheme[scheme] = (byScheme[scheme] ?? 0) + sign * a;
    if (scheme === 'CONECS') meal += sign * a;
    else if (scheme === 'ANCV') other += sign * a;
    else card += sign * a;
    if (typeof t.serialNumber === 'string' && t.serialNumber) terminals.add(t.serialNumber.slice(0, 40));
  }
  const eur = (c: number) => Math.round(c) / 100;
  return {
    ok: true as const,
    total: eur(total), gifts: eur(gifts), count, refunds: eur(refunds), card: eur(card), meal: eur(meal), other: eur(other),
    by_scheme: Object.fromEntries(Object.entries(byScheme).map(([k, v]) => [k, eur(v)])),
    terminals: [...terminals],
  };
}

export async function readYavin(job: Job, key: string, serials: string[], fetchFn: typeof fetch, sleep: Sleep) {
  const [startDate, startTime] = job.from_local.split(' ');
  const [endDate, endTime] = job.until_local.split(' ');
  const txs: unknown[] = [];
  let pages = 0;
  for (let offset = 0; pages < 50; offset += 200) {
    const body: Obj = { startDate, startTime, endDate, endTime, timezone: 'Europe/Paris', limit: 200, offset };
    if (serials.length) body.serialNumbers = serials;
    let j: unknown = null;
    for (let i = 0; ; i++) {
      const r = await fetchFn(YAVIN, { method: 'POST', headers: { 'Yavin-Secret': key, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
      if ([429, 502, 503, 504].includes(r.status) && i < 3) { await sleep(2000 * (i + 1)); continue; }
      const text = await r.text();
      try { j = JSON.parse(text); } catch { j = null; }
      if (r.status === 401 || r.status === 403) throw new Error(`clé refusée (${r.status})`);
      if (!r.ok) throw new Error(`${r.status} ${isObj(j) ? String(j.message ?? j.error ?? '') : text.slice(0, 120)}`.trim());
      if (!isObj(j)) throw new Error('réponse illisible');
      break;
    }
    const o = j as Obj;
    const list = arr(o.transactions);
    txs.push(...list);
    pages++;
    const total = num(o.total);
    if (list.length < 200 || (total != null && offset + list.length >= total)) break;
    await sleep(300);
  }
  return { ...summarizeYavin(txs), diag: { transactions_read: txs.length, pages, transaction: shape(txs[0]) } };
}

// ---------- La clé de service --------------------------------------------------------------------
/** Marque du code : la base la lit dans la réponse pour savoir si le dernier code est collé. */
export const VERSION = 'caisse-3';

/**
 * Les clés de service que Supabase donne à la fonction : la nouvelle clé « secret » d'abord (SUPABASE_SECRET_KEYS,
 * un dictionnaire JSON), l'ancienne « service_role » ensuite (désactivée dans certains projets).
 */
export function serviceKeys(get: (k: string) => string | undefined): string[] {
  const out: string[] = [];
  const add = (v: unknown) => { if (typeof v === 'string' && v.trim() && !out.includes(v.trim())) out.push(v.trim()); };
  try {
    const j = JSON.parse(get('SUPABASE_SECRET_KEYS') ?? '');
    if (isObj(j)) { add(j.default); Object.values(j).forEach(add); }
  } catch { /* pas de nouvelles clés */ }
  add(get('SUPABASE_SECRET_KEY'));
  add(get('SUPABASE_SERVICE_ROLE_KEY'));
  return out;
}

/** Une clé « sb_… » se met seulement dans « apikey » ; l'ancienne clé (un jeton) aussi dans « Authorization ». */
export const keyHeaders = (key: string): Record<string, string> =>
  key.startsWith('sb_') ? { apikey: key } : { apikey: key, Authorization: `Bearer ${key}` };

type Env = { url: string; serviceKey: string | string[] };
type Rpc = (name: string, args?: Record<string, unknown>) => Promise<unknown>;

/** Appelle une fonction de la base ; une clé refusée (401, 403) laisse essayer la suivante. */
export function baseClient(env: Env, fetchFn: typeof fetch): Rpc {
  const keys = (Array.isArray(env.serviceKey) ? env.serviceKey : [env.serviceKey]).filter(Boolean);
  let k = 0;
  return async (name, args = {}) => {
    if (!keys.length) throw new Error(`${name} : aucune clé de service fournie par Supabase`);
    for (;;) {
      const r = await fetchFn(`${env.url.replace(/\/$/, '')}/rest/v1/rpc/${name}`, {
        method: 'POST',
        headers: { ...keyHeaders(keys[k]), 'Content-Type': 'application/json' },
        body: JSON.stringify(args),
      });
      if ((r.status === 401 || r.status === 403) && k < keys.length - 1) { k++; continue; }
      if (!r.ok) throw new Error(`${name} : ${r.status} ${(await r.text()).slice(0, 200)}`);
      const t = await r.text();
      return t ? JSON.parse(t) : null;
    }
  };
}

// ---------- Un appel ----------------------------------------------------------------------------
interface Batch { jobs?: Job[]; zelty_key?: string | null; yavin_key?: string | null; serials?: string[] | null }
interface Started { rpc: Rpc; batch: Batch; jobs: Job[] }

/** Prend les jours à lire (rapide : la base répond tout de suite). Une erreur ici remonte dans la réponse. */
export async function start(env: Env, fetchFn: typeof fetch = fetch): Promise<Started> {
  const rpc = baseClient(env, fetchFn);
  const batch = (await rpc('cash_sync_batch', { p_limit: 3 }) ?? {}) as Batch;
  return { rpc, batch, jobs: arr(batch.jobs) as Job[] };
}

/** Lit Zelty et Yavin pour les jours pris, puis rend compte à la base. Une source en panne n'empêche pas l'autre. */
export async function finish({ rpc, batch, jobs }: Started, fetchFn: typeof fetch = fetch,
  sleep: Sleep = (ms) => new Promise((r) => setTimeout(r, ms))) {
  if (!jobs.length) return { jobs: 0, read: 0 };
  const get = batch.zelty_key ? zeltyClient(batch.zelty_key, fetchFn, sleep) : null;
  let methods: Method[] = [];
  if (get) {
    try { methods = await zeltyMethods(get); } catch { /* la lecture des commandes dira pourquoi */ }
  }
  const terminals = new Set<string>();
  const results = [];
  for (const job of jobs) {
    const zelty = get ? await readZelty(job, get, methods).catch((e) => ({ ok: false, error: errText(e) })) : { ok: false, skipped: true };
    const yavin = batch.yavin_key
      ? await readYavin(job, batch.yavin_key, arr(batch.serials).map(String), fetchFn, sleep).catch((e) => ({ ok: false, error: errText(e) }))
      : { ok: false, skipped: true };
    if ('terminals' in yavin) yavin.terminals.forEach((t) => terminals.add(t));
    results.push({ day: job.day, zelty, yavin });
  }
  await rpc('cash_sync_done', { p: { results, methods, terminals: [...terminals] } });
  return { jobs: jobs.length, read: results.filter((r) => r.zelty.ok || r.yavin.ok).length };
}

/** Un appel complet : prend les jours à lire, lit Zelty et Yavin, rend compte à la base. */
export async function run(env: Env, fetchFn: typeof fetch = fetch, sleep?: Sleep) {
  return finish(await start(env, fetchFn), fetchFn, sleep);
}

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

/**
 * Avec `background` (Supabase), les jours à lire sont pris avant de répondre (une clé refusée se voit donc dans la
 * réponse, que la base garde), puis la réponse part et la lecture continue : la base n'attend pas.
 */
export async function handler(req: Request, env: Env, fetchFn: typeof fetch = fetch,
  background?: (p: Promise<unknown>) => void, sleep?: Sleep): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const json = (body: Record<string, unknown>, status = 200) =>
    new Response(JSON.stringify({ v: VERSION, ...body }), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
  try {
    if (background) {
      const s = await start(env, fetchFn);
      if (!s.jobs.length) return json({ ok: true, jobs: 0, read: 0 });
      background(finish(s, fetchFn, sleep).catch(() => null));
      return json({ ok: true, started: true, jobs: s.jobs.length }, 202);
    }
    return json({ ok: true, ...(await run(env, fetchFn, sleep)) });
  } catch (e) {
    return json({ ok: false, error: errText(e) }, 500);
  }
}

if (typeof Deno !== 'undefined') {
  const D = Deno;
  const env = { url: D.env.get('SUPABASE_URL') ?? '', serviceKey: serviceKeys((k) => D.env.get(k)) };
  const bg = typeof EdgeRuntime !== 'undefined' && typeof EdgeRuntime?.waitUntil === 'function' ? (p: Promise<unknown>) => EdgeRuntime!.waitUntil(p) : undefined;
  D.serve((req) => handler(req, env, fetch, bg));
}
