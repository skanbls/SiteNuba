/**
 * Fermeture de caisse (migration 0026) : les coupures, les écarts et les chiffres du tableau de bord.
 * La base refait les mêmes calculs à l'enregistrement : ici, c'est pour les montrer pendant la saisie.
 */

/** Billets et pièces, en centimes, du plus grand au plus petit. */
export const DENOMINATIONS = [50000, 20000, 10000, 5000, 2000, 1000, 500, 200, 100, 50, 20, 10, 5, 2, 1];
export const denomLabel = (c: number) => (c >= 100 ? `${c / 100} €` : `${c} c`);
export const isBill = (c: number) => c >= 500;

export interface CashClosing {
  id: string;
  day: string;
  status: 'draft' | 'closed';
  z_number: string;
  z_total: number | null;
  z_covers: number | null;
  z_tickets: number | null;
  z_cash: number | null;
  z_card: number | null;
  z_meal: number | null;
  z_cheque: number | null;
  z_other: number | null;
  float_start: number | null;
  cash_counts: Record<string, number>;
  cash_counted: number | null;
  /** Achats payés en espèces ; migration 0031 : chacun a son identifiant, et `receipt` dit si la photo de sa facture est jointe. */
  expenses: { id?: string; label: string; amount: number; receipt?: boolean }[];
  expenses_total: number;
  float_end: number | null;
  card_counted: number | null;
  meal_counted: number | null;
  cheque_counted: number | null;
  tips: number | null;
  cash_expected: number | null;
  cash_gap: number | null;
  card_gap: number | null;
  meal_gap: number | null;
  cheque_gap: number | null;
  bank_deposit: number | null;
  note: string;
  has_photo: boolean;
  /** Migration 0035 : titres-restaurant par carte (terminal), total du terminal Yavin, détail lu dans Zelty (null : Z recopié). */
  z_meal_card?: number | null;
  tpe_total?: number | null;
  tpe_detail?: { count?: number; refunds?: number; gifts?: number; by_scheme?: Record<string, number>; read_at?: string } | null;
  z_detail?: Record<string, unknown> | null;
  auto_at?: string | null;
  closed_by: string | null;
  closed_at: string | null;
  updated_at: string;
}

/** « 12,5 » ou « 12.50 » → 12.5 ; vide ou illisible → null. */
export function num(s: string | number | null | undefined): number | null {
  if (s === null || s === undefined) return null;
  const t = String(s).replace(/\s/g, '').replace(',', '.');
  if (t === '') return null;
  const n = Number(t);
  return Number.isFinite(n) ? n : null;
}
const round2 = (n: number) => Math.round(n * 100) / 100;

/** Total des espèces comptées, ou null si rien n'est compté. */
export function cashTotal(counts: Record<string, string | number>): number | null {
  let any = false, cents = 0;
  for (const c of DENOMINATIONS) {
    const n = num(counts[String(c)] ?? '');
    if (n === null) continue;
    any = true;
    cents += c * Math.max(0, Math.floor(n));
  }
  return any ? cents / 100 : null;
}

export interface CashCalc { counted: number | null; expenses: number; expected: number | null; cashGap: number | null; cardGap: number | null; mealGap: number | null; chequeGap: number | null; deposit: number | null }

/**
 * Les mêmes calculs que la base : espèces attendues, écarts, remise en banque.
 * Avec le terminal Yavin (0035), l'écart carte compare son total aux cartes et titres-restaurant par carte encaissés dans Zelty.
 */
export function calc(f: { counts: Record<string, string | number>; expenses: { amount: string | number }[]; float_start: string; float_end: string; z_cash: string; z_card: string; z_meal: string; z_cheque: string; card_counted: string; meal_counted: string; cheque_counted: string; tpe_total?: number | null; z_meal_card?: string | number | null }): CashCalc {
  const counted = cashTotal(f.counts);
  const expenses = round2(f.expenses.reduce((t, e) => t + Math.max(0, num(e.amount) ?? 0), 0));
  const fs = num(f.float_start), zc = num(f.z_cash);
  const expected = fs !== null && zc !== null ? round2(fs + zc - expenses) : null;
  const gap = (a: number | null, b: number | null) => (a !== null && b !== null ? round2(a - b) : null);
  const fe = num(f.float_end);
  return {
    counted, expenses, expected,
    cashGap: gap(counted, expected),
    cardGap: f.tpe_total !== null && f.tpe_total !== undefined && num(f.z_card) !== null
      ? round2(f.tpe_total - (num(f.z_card) ?? 0) - (num(f.z_meal_card ?? null) ?? 0))
      : gap(num(f.card_counted), num(f.z_card)),
    mealGap: gap(num(f.meal_counted), num(f.z_meal)),
    chequeGap: gap(num(f.cheque_counted), num(f.z_cheque)),
    deposit: counted !== null && fe !== null ? Math.max(0, round2(counted - fe)) : null,
  };
}

/** Le plus grand écart (en valeur absolue) : au-delà de 2 €, une explication est demandée. */
export const maxGap = (c: Pick<CashCalc, 'cashGap' | 'cardGap' | 'mealGap' | 'chequeGap'>) =>
  Math.max(...[c.cashGap, c.cardGap, c.mealGap, c.chequeGap].map((x) => Math.abs(x ?? 0)));
export const GAP_LIMIT = 2;

const addDays = (iso: string, n: number) => { const x = new Date(`${iso}T12:00:00Z`); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };

export interface CashStats {
  last: CashClosing | null;
  week: { ca: number; covers: number; days: number; previous: number };
  month: { ca: number; covers: number; days: number; previousSamePeriod: number; card: number; cash: number; meal: number; other: number; gaps: number };
  series: { labels: string[]; ca: (number | null)[] };
}

/** Les chiffres du tableau de bord à partir des fermetures clôturées. today : le jour de service (AAAA-MM-JJ). */
export function cashStats(closings: CashClosing[], today: string): CashStats {
  const closed = closings.filter((c) => c.status === 'closed' && c.z_total !== null).sort((a, b) => a.day.localeCompare(b.day));
  const sum = (xs: CashClosing[], f: (c: CashClosing) => number | null) => round2(xs.reduce((t, c) => t + (f(c) ?? 0), 0));
  const between = (from: string, to: string) => closed.filter((c) => c.day >= from && c.day <= to);
  // Les 7 derniers jours, aujourd'hui compris (la caisse se ferme le soir même), et les 7 d'avant.
  const w = between(addDays(today, -6), today);
  const wPrev = between(addDays(today, -13), addDays(today, -7));
  const monthStart = `${today.slice(0, 7)}-01`;
  const m = between(monthStart, today);
  const pm = new Date(`${monthStart}T12:00:00Z`);
  pm.setUTCMonth(pm.getUTCMonth() - 1);
  const pmStart = pm.toISOString().slice(0, 10);
  const pmSameDay = addDays(pmStart, Number(today.slice(8, 10)) - 1);
  const mPrev = between(pmStart, pmSameDay < monthStart ? pmSameDay : addDays(monthStart, -1));
  const labels: string[] = [], ca: (number | null)[] = [];
  for (let i = 29; i >= 0; i--) {
    const d = addDays(today, -i);
    const c = closed.find((x) => x.day === d);
    labels.push(`${d.slice(8, 10)}/${d.slice(5, 7)}`);
    ca.push(c ? c.z_total : null);
  }
  return {
    last: closed[closed.length - 1] ?? null,
    week: { ca: sum(w, (c) => c.z_total), covers: sum(w, (c) => c.z_covers), days: w.length, previous: sum(wPrev, (c) => c.z_total) },
    month: {
      ca: sum(m, (c) => c.z_total), covers: sum(m, (c) => c.z_covers), days: m.length, previousSamePeriod: sum(mPrev, (c) => c.z_total),
      card: sum(m, (c) => c.z_card), cash: sum(m, (c) => c.z_cash), meal: sum(m, (c) => c.z_meal), other: sum(m, (c) => (c.z_cheque ?? 0) + (c.z_other ?? 0)),
      gaps: sum(m, (c) => c.cash_gap),
    },
    series: { labels, ca },
  };
}

/** « 2/3 » : dépenses dont la facture est jointe, sur toutes ; vide sans dépense. */
export const receipts = (c: Pick<CashClosing, 'expenses'>) => {
  const ex = c.expenses ?? [];
  return ex.length ? `${ex.filter((e) => e.receipt).length}/${ex.length}` : '';
};

/** Le fichier CSV d'un mois de fermetures (point-virgule, virgule décimale : il s'ouvre tel quel dans Excel). */
export function closingsCsv(closings: CashClosing[], names: Map<string, string>): string {
  const f = (n: number | null) => (n === null || n === undefined ? '' : String(n).replace('.', ','));
  const head = ['Jour', 'N° de Z', 'CA TTC', 'Couverts', 'Tickets', 'Espèces (Z)', 'CB (Z)', 'Titres-restaurant (Z)', 'Chèques (Z)', 'Autres (Z)',
    'Fond de départ', 'Espèces comptées', 'Dépenses', 'Factures jointes', 'Fond laissé', 'Remise en banque', 'CB (terminal)', 'Terminal Yavin', 'Écart espèces', 'Écart CB', 'Écart titres', 'Écart chèques', 'Pourboires', 'Source', 'Fermée par', 'Note'];
  const rows = [...closings].sort((a, b) => a.day.localeCompare(b.day)).map((c) => [
    c.day, c.z_number, f(c.z_total), f(c.z_covers), f(c.z_tickets), f(c.z_cash), f(c.z_card), f(c.z_meal), f(c.z_cheque), f(c.z_other),
    f(c.float_start), f(c.cash_counted), f(c.expenses_total), receipts(c), f(c.float_end), f(c.bank_deposit), f(c.card_counted), f(c.tpe_total ?? null), f(c.cash_gap), f(c.card_gap),
    f(c.meal_gap), f(c.cheque_gap), f(c.tips), c.z_detail ? 'Zelty' : 'Z recopié', names.get(c.closed_by ?? '') ?? '', c.note.replace(/\s*[\r\n;]+\s*/g, ' '),
  ]);
  return [head, ...rows].map((r) => r.map((x) => (/[;"]/.test(String(x)) ? `"${String(x).replace(/"/g, '""')}"` : x)).join(';')).join('\r\n');
}

/* ---------- Caisse automatique (migration 0035) : ce que Zelty et Yavin ont donné ---------- */
export type PayKind = 'cash' | 'card' | 'meal_card' | 'meal_paper' | 'cheque' | 'other';
export const PAY_KINDS: [PayKind, string][] = [
  ['cash', 'Espèces'], ['card', 'Carte bancaire'], ['meal_card', 'Titres-restaurant par carte'], ['meal_paper', 'Titres-restaurant papier'],
  ['cheque', 'Chèques'], ['other', 'Autres paiements'],
];
export type Kinds = Record<PayKind, number>;
export interface AutoZelty {
  ok: true; ca_ttc: number; ca_ht?: number | null; tickets: number; covers: number | null; open_orders: number; cancelled?: number; paid?: number;
  z_number: string | null; z_ttc?: number | null; payments: { id: string; name: string; amount: number; guess: PayKind }[]; kinds?: Kinds;
}
export interface AutoYavin { ok: true; total: number; gifts: number; count: number; refunds: number; card: number; meal: number; other: number; by_scheme: Record<string, number> }
export interface CashAuto {
  configured: boolean;
  status: 'queued' | 'running' | 'done' | 'error' | null;
  requested_at: string | null;
  finished_at: string | null;
  /** Calculés par la base (0035) : lecture en cours, et secondes depuis la dernière lecture. */
  pending?: boolean;
  age?: number | null;
  error: string;
  zelty: AutoZelty | null;
  yavin: AutoYavin | null;
  tips_in_amount: boolean;
}

/** Une lecture demandée il y a moins de 2 minutes et pas encore finie : l'écran patiente. */
export const autoPending = (a: Pick<CashAuto, 'status' | 'requested_at' | 'pending'> | null | undefined, now = Date.now()) =>
  !!a && (a.pending ?? ((a.status === 'queued' || a.status === 'running') && !!a.requested_at && now - new Date(a.requested_at).getTime() < 120_000));

/** Total du terminal à comparer aux cartes encaissées : sans le pourboire s'il est compris dans le montant Yavin. */
export const tpeOf = (a: Pick<CashAuto, 'yavin' | 'tips_in_amount'> | null | undefined) =>
  a?.yavin ? round2(a.yavin.total - (a.tips_in_amount ? a.yavin.gifts : 0)) : null;

/** Une erreur de lecture, dite simplement. */
export function autoError(e: string): string {
  if (!e) return '';
  const who = /^Zelty/.test(e) && /Yavin/.test(e) ? 'Zelty et Yavin' : /^Yavin/.test(e) ? 'Yavin' : 'Zelty';
  if (/cl[ée] refus[ée]e|401|403/i.test(e)) return `${who} refuse la clé d'accès : préviens le gérant (Administration, Caisse automatique).`;
  return `${who} n'a pas répondu (${e.replace(/^(Zelty|Yavin) : /, '')}). Réessaie avec « Actualiser » dans un instant.`;
}

/** Marque du dernier code de la fonction « caisse » (supabase/functions/caisse/index.ts, VERSION). */
export const CAISSE_VERSION = 'caisse-2';
/** Le réglage de Supabase à couper, sous ses deux noms (il a changé de nom dans le tableau de bord). */
export const JWT_SETTING = '« Verify JWT with legacy secret » (ou « Enforce JWT verification »)';

/** Le dernier appel de la fonction « caisse » et la réponse de Supabase (cash_auto_check, 0037). */
export interface KickCheck {
  net: boolean;
  function_url: string;
  kicked_at: string | null;
  response: { status: number | null; timed_out: boolean | null; error: string | null; body: string | null } | null;
  sync: { status: string; tries: number; error: string } | null;
}

/** La fonction (dernier code) a répondu qu'elle lisait des jours : la file avance, il suffit d'attendre. */
export const kickBusy = (c: KickCheck | null) => {
  const r = c?.response;
  return !!r && (r.status ?? 0) >= 200 && (r.status ?? 0) < 300 && (r.body ?? '').includes(CAISSE_VERSION) && /"started":\s*true/.test(r.body ?? '');
};

/** Pourquoi « Lire ce jour » n'a rien donné, dit simplement, avec le détail technique pour une capture d'écran. */
export function kickDiagnosis(c: KickCheck | null): { text: string; detail: string } {
  const generic = 'La fonction « caisse » ne répond pas. Réessaie dans une minute ; si ça recommence, envoie une capture de cet écran.';
  if (!c) return { text: generic, detail: '' };
  const r = c.response;
  const detail = [
    r ? `Réponse de Supabase : ${r.status ?? '–'}${r.timed_out ? ' (délai dépassé)' : ''}` : c.kicked_at ? 'Pas encore de réponse de Supabase' : 'Fonction pas appelée',
    r?.body ? r.body.replace(/\s+/g, ' ').slice(0, 160) : '',
    r?.error ? r.error.slice(0, 120) : '',
    c.sync ? `jour : ${c.sync.status}, ${c.sync.tries} essai${c.sync.tries > 1 ? 's' : ''}` : '',
  ].filter(Boolean).join(' · ');
  const say = (text: string) => ({ text, detail });
  const repaste = 'Touche « Copier le code », remplace tout le code de la fonction « caisse » dans Supabase, touche « Deploy », puis réessaie.';
  if (!c.net) return say("L'extension pg_net n'est pas activée : dans Supabase, Database, Extensions, active « pg_net », puis réessaie.");
  if (!c.function_url) return say("L'adresse de la fonction n'est pas encore enregistrée : ferme cette fenêtre, recharge la page, puis réessaie.");
  if (!c.kicked_at) return say("La base n'a pas pu appeler la fonction : vérifie que l'extension « pg_net » est activée (Database, Extensions), puis réessaie.");
  if (!r) return say('Supabase n\'a pas encore rendu la réponse de la fonction. Réessaie dans une minute ; si ça recommence, envoie une capture de cet écran.');
  if (r.timed_out) return say(`La fonction n'a pas répondu à temps. ${repaste}`);
  const status = r.status ?? 0;
  const body = r.body ?? '';
  if (!status) return say(`L'appel n'est pas arrivé jusqu'à la fonction${r.error ? ` (${r.error.slice(0, 120)})` : ''}. Réessaie dans une minute.`);
  if (status === 404) {
    return say('Supabase ne trouve pas de fonction à l\'adresse …/functions/v1/caisse. Dans Edge Functions, ouvre ta fonction : l\'adresse sous son nom '
      + 'doit finir par /functions/v1/caisse. Changer le nom après coup ne change pas l\'adresse : supprime-la (Settings, Delete function) et '
      + 'crée-la de nouveau (Deploy a new function, Via Editor) en tapant caisse dans le champ du nom avant de déployer.');
  }
  if (status === 401 || status === 403) {
    return say(`Supabase bloque l'appel avant la fonction : le réglage ${JWT_SETTING} est encore actif. Ouvre la fonction « caisse », `
      + 'onglet Details, coupe ce réglage, enregistre (Save changes), puis réessaie. Après chaque « Deploy », vérifie qu\'il est resté coupé.');
  }
  const ours = body.includes(CAISSE_VERSION) || /cash_sync_(batch|done)/.test(body);
  if (status >= 500 && ours) {
    if (/cash_sync_\w+ : (401|403)|Invalid API key|legacy|aucune clé/i.test(body)) {
      return say('La fonction ne peut pas lire la base : Supabase refuse sa clé de service. Dans Project Settings, API Keys, '
        + 'vérifie qu\'une clé « secret » existe (sinon crée-la), puis réessaie.');
    }
    if (/PGRST202|Could not find the function|cash_sync_\w+ : 404/i.test(body)) {
      return say('La base n\'a pas la mise à jour de la caisse automatique : colle la 0035 puis la 0037 dans l\'éditeur SQL de Supabase, puis réessaie.');
    }
    return say('La fonction a rencontré une erreur. Réessaie dans une minute ; si ça recommence, envoie une capture de cet écran.');
  }
  if (status >= 500) return say(`La fonction ne démarre pas. ${repaste}`);
  if (status >= 200 && status < 300) {
    if (c.sync?.status === 'running') {
      return say('La lecture a commencé mais n\'est pas finie (Zelty répond lentement). Attends une minute, puis touche encore « Lire ce jour ».');
    }
    if (!body.includes(CAISSE_VERSION)) {
      return say(`La fonction répond, mais avec l'ancien code, qui ne sait pas utiliser la nouvelle clé « secret » de ton projet. ${repaste}`);
    }
    if (c.sync?.status === 'queued' && kickBusy(c)) {
      return say('La fonction marche, mais elle lit d\'abord d\'autres jours en attente. Attends une à deux minutes, puis touche encore « Lire ce jour ».');
    }
  }
  return say(generic);
}
