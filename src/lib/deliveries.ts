/**
 * Réception des livraisons (migrations 0029, 0041 et 0042) : la photo du bon, sa lecture, les lignes reliées aux produits
 * de la mercuriale Nuba, et les écarts montrés pendant la vérification. La base refait les contrôles à la
 * validation ; ici, c'est pour les voir tout de suite. Depuis la 0041, la réception se valide toute seule deux
 * minutes après la lecture, sauf si quelqu'un choisit de vérifier d'abord. Depuis la 0042, une marchandise absente
 * de la mercuriale devient un nouveau produit, ajouté à la mercuriale Saveurs Nomades par le script Google. Depuis la
 * 0043, la base convertit chaque ligne lue dans l'unité du stock (colis, g, kg et pièces) ; une ligne dont l'unité ne
 * colle pas (`unit_issue`) attend qu'une personne indique la quantité, et le contenu des colis est retenu par produit.
 * Depuis la 0044, la base compare aussi quantité × prix au total de la ligne, le prix au dernier prix payé et la
 * quantité à ce qui a déjà été reçu ; le prix de référence (`ref_price`) est le dernier payé, sinon la mercuriale.
 * Depuis la 0046, une facture d'achat est une réception comme un bon (`doc_kind = 'facture'`) : reliée à ses bons, elle
 * ne fait entrer que ce qu'ils n'ont pas apporté (`stocked` sur chaque ligne).
 */

export interface MercProduct { key: string; name: string; category: string; supplier: string; unit: string; label: string }

export interface DeliveryLine {
  id?: string;
  label: string;
  product_id: string | null;
  merc_key: string | null;
  quantity: number | null;
  unit: string;
  unit_price: number | null;
  lot: string;
  use_by: string | null;
  ordered: number | null;
  skip: boolean;
  /** Laissée de côté à la réception automatique : pas trouvée dans la mercuriale (0041). */
  unmatched?: boolean;
  /** 0042 : nouveau produit, ajouté à la mercuriale à la validation (nom, catégorie, poids d'une pièce). */
  new_product?: boolean;
  new_name?: string;
  new_category?: string;
  new_piece_g?: number | null;
  /** 0043 : nombre de colis écrit sur le bon, leur nom, leur contenu (bon, ou donné par la personne). */
  packs?: number | null;
  pack_name?: string;
  pack_size?: number | null;
  /** 0043 : la personne a indiqué la quantité dans l'unité du stock. */
  unit_ok?: boolean;
  /** 0043 : ce qui reste à vérifier sur la ligne (vide : rien), calculé par la base. */
  unit_issue?: string;
  /** 0043 : le contenu d'un colis retenu pour ce produit. */
  product_pack?: number | null;
  product_pack_name?: string | null;
  /** 0044 : le total HT de la ligne écrit sur le bon (sert à vérifier quantité × prix). */
  line_total?: number | null;
  /** 0044 : le prix de référence du produit (dernier bon, sinon mercuriale ou fiche), dans l'unité du stock. */
  ref_price?: number | null;
  ref_from?: 'bon' | 'mercuriale' | 'fiche' | null;
  /** 0044 : le contenant du produit (« bouteille » de 0,7 L). */
  product_unit_size?: number | null;
  product_unit_name?: string | null;
  source: 'scan' | 'order' | 'manual';
  product_name?: string | null;
  product_unit?: string | null;
  merc_name?: string | null;
  merc_unit?: string | null;
  /** 0046 : ce que la ligne d'une facture a fait entrer en stock (le reste était arrivé avec un bon). */
  stocked?: number | null;
}

export interface DeliveryIssue { kind: 'missing' | 'quantity' | 'extra' | 'price' | 'use_by' | 'total' | 'unmatched' | 'reading' | 'new' | 'counted'; product: string; text: string }

/** Un produit ajouté à la mercuriale d'après un bon (0042), tel que l'Administration le montre. */
export interface MercAddition {
  id: string; name: string; category: string; unit: string; piece_g: number | null; price_ht: number | null; supplier: string;
  invoice_date: string | null; bl_number: string; bl_label: string; delivery_id: string | null;
  status: 'pending' | 'written' | 'exists' | 'error' | 'cancelled'; sheet_row: number | null; message: string;
  created_at: string; written_at: string | null; seen_at: string | null; by: string | null;
}

/** Les unités de la mercuriale (colonne « Unité d'achat ») : un nouveau produit en prend une. */
export const MERC_UNITS = ['kg', 'L', 'pièce'] as const;

/** Où en est l'ajout dans la mercuriale Saveurs Nomades, en mots simples. */
export function additionState(a: Pick<MercAddition, 'status' | 'sheet_row' | 'seen_at' | 'message'>): { tone: 'ok' | 'warn' | 'bad' | 'info'; text: string } {
  if (a.status === 'cancelled') return { tone: 'info', text: 'Annulé (ligne corrigée)' };
  if (a.status === 'error') return { tone: 'bad', text: `Pas encore écrit : ${a.message || 'erreur du script'}` };
  if (a.status === 'pending') return { tone: 'warn', text: 'En attente du script Google (10 minutes au plus)' };
  const where = a.sheet_row ? `ligne ${a.sheet_row}` : 'dans la feuille';
  const text = a.status === 'exists' ? `Déjà dans Saveurs Nomades (${where})` : `Écrit dans Saveurs Nomades, ${where}`;
  return { tone: 'ok', text: a.seen_at ? text : `${text} · bientôt dans la mercuriale Nuba` };
}

export interface Delivery {
  id: string;
  supplier_id: string | null;
  supplier_name: string;
  order_id: string | null;
  status: 'draft' | 'done';
  bl_number: string;
  bl_date: string | null;
  bl_total_ht: number | null;
  scan_status: 'none' | 'pending' | 'done' | 'error';
  scan_at: string | null;
  scan_error: string;
  scan_note: string;
  ok: boolean | null;
  temp: number | null;
  note: string;
  issues: DeliveryIssue[];
  created_at: string;
  received_at: string | null;
  received_by_name?: string | null;
  pages: number;
  lines: DeliveryLine[];
  /** 0041 : validée toute seule, d'après la photo. */
  auto?: boolean;
  /** 0041 : quelqu'un vérifie à la main (plus de validation automatique). */
  auto_off?: boolean;
  /** 0041 : pourquoi la réception ne s'est pas faite toute seule. */
  auto_error?: string;
  /** 0041 : secondes avant la validation automatique (null : pas prévue). */
  auto_in?: number | null;
  /** 0046 : un bon de livraison, ou une facture d'achat. */
  doc_kind?: 'bon' | 'facture';
  /** 0046 : les bons cités sur une facture. */
  refs?: { number: string; date: string | null }[];
  /** 0046 : la facture d'un bon (comment elle a été reliée : `link_how`). */
  invoice_id?: string | null;
  link_how?: LinkHow;
  invoice?: { id: string; bl_number: string; bl_date: string | null; supplier_name: string } | null;
  /** 0046 : les bons d'une facture. */
  bons?: { id: string; bl_number: string; bl_date: string | null; received_at: string | null; link_how: LinkHow }[] | null;
  /** 0046 : ce qu'on peut relier à la main (bons pour une facture, factures pour un bon). */
  link_options?: { id: string; bl_number: string; bl_date: string | null; supplier_name: string }[];
}

/** Comment une facture et un bon ont été reliés (0046) ; « aucune » : détaché à la main. */
export type LinkHow = '' | 'numero' | 'reference' | 'montant' | 'date' | 'main' | 'aucune';
export function linkHowText(h: LinkHow | undefined): string {
  switch (h) {
    case 'numero': return 'même numéro';
    case 'reference': return 'cité sur la facture';
    case 'montant': return 'même montant';
    case 'date': return 'même jour, mêmes produits';
    case 'main': return 'relié à la main';
    default: return '';
  }
}

/**
 * Une facture : ce que sa ligne a fait entrer, quand un bon en avait déjà apporté une partie (0046). Un bon validé après
 * l'inventaire : la ligne d'un produit déjà compté n'est pas entrée une deuxième fois (0050).
 */
export function stockedText(l: DeliveryLine, bill = true): { tone: 'info'; text: string } | null {
  if (l.skip || !l.product_id || l.stocked === null || l.stocked === undefined || !l.quantity) return null;
  if (!bill) return l.stocked <= 0 ? { tone: 'info', text: 'Déjà compté à l\'inventaire' } : null;
  if (l.stocked <= 0) return { tone: 'info', text: 'Déjà reçu avec le bon' };
  if (l.stocked < l.quantity) return { tone: 'info', text: `${fmtQty(l.stocked)} ${lineUnit(l)} en plus du bon`.replace('  ', ' ') };
  return null;
}

/** Un fichier du dossier des factures d'achat (0046), tel que l'Administration le montre. */
export interface InvoiceFile {
  id: string; drive_id: string | null; name: string; mime: string; size: number | null; source: 'drive' | 'app';
  status: 'new' | 'reading' | 'goods' | 'other' | 'old' | 'duplicate' | 'error';
  error: string; note: string; doc_type: string; supplier: string; number: string; doc_date: string | null; total_ht: number | null;
  delivery_id: string | null; created_at: string; done_at: string | null; tries: number; by: string | null; kept: boolean;
}
export interface InvoiceList {
  settings: { folder_url: string; start_on: string; synced_at: string | null } | null;
  read_today: number;
  files: InvoiceFile[];
}

/** Où en est une facture reçue, en mots simples. */
export function invoiceState(f: Pick<InvoiceFile, 'status' | 'error' | 'note' | 'delivery_id'>): { tone: 'ok' | 'warn' | 'bad' | 'info'; text: string } {
  switch (f.status) {
    case 'new': return { tone: 'warn', text: f.error ? `En attente : ${f.error}` : 'En attente de lecture' };
    case 'reading': return { tone: 'warn', text: 'Lecture en cours' };
    case 'goods': return f.delivery_id ? { tone: 'ok', text: 'Dans Livraisons' } : { tone: 'info', text: 'Retirée de Livraisons' };
    case 'duplicate': return { tone: 'info', text: f.note || 'Doublon' };
    case 'old': return { tone: 'info', text: f.note || 'Trop ancienne' };
    case 'other': return { tone: 'info', text: f.note || 'Laissée de côté' };
    default: return { tone: 'bad', text: f.error || 'Pas lue' };
  }
}

/** Où en est la réception automatique : lecture en cours, validation prévue, ou rien (à la main, ou finie). */
export function autoState(d: Pick<Delivery, 'status' | 'scan_status' | 'auto_off' | 'auto_in'>): 'reading' | 'armed' | null {
  if (d.status !== 'draft' || d.auto_off || d.auto_off === undefined) return null;
  if (d.scan_status === 'pending') return 'reading';
  if (d.scan_status === 'done' && d.auto_in !== null && d.auto_in !== undefined) return 'armed';
  return null;
}

/** « 1 min 05 s », « 45 s » : le temps avant la validation automatique. */
export function fmtLeft(sec: number): string {
  const s = Math.max(0, Math.round(sec));
  return s >= 60 ? `${Math.floor(s / 60)} min ${String(s % 60).padStart(2, '0')} s` : `${s} s`;
}

/** Une ligne qui n'est pas de la marchandise (transport, frais de port, consigne, remise, taxe), comme _delivery_fee() dans la base. */
export function isFee(label: string | null | undefined): boolean {
  return / (transport|transports|livraison|port|franco|consigne|consignes|deconsigne|remise|remises|ristourne|emballage|emballages|taxe|taxes|participation|frais de gestion|frais de dossier) /
    .test(` ${prodKey(label ?? '')} `);
}

/** Clé d'un nom de produit, comme _prod_key() dans la base : minuscules, sans accents, lettres et chiffres. */
export function prodKey(t: string): string {
  return t.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/œ/g, 'oe').replace(/æ/g, 'ae')
    .replace(/[^a-z0-9]+/g, ' ').trim();
}

/** Le nom à afficher pour le produit d'une ligne (un nouveau produit : le nom proposé), et son unité. */
export const lineName = (l: DeliveryLine) => l.product_name ?? l.merc_name ?? (l.new_product ? l.new_name ?? '' : '');
/** Une ligne qui sera ajoutée à la mercuriale à la validation (nouveau produit, pas encore relié). */
export const isNewLine = (l: DeliveryLine) => !!l.new_product && !l.skip && !l.product_id && !l.merc_key && !!(l.new_name ?? '').trim();
export const lineUnit = (l: DeliveryLine) => l.product_unit || l.merc_unit || l.unit || '';

/** Une ligne dont l'unité ne colle pas avec celle du stock, pas encore vérifiée (0043). */
export const unitPending = (l: DeliveryLine) => !!l.unit_issue && !l.unit_ok && !l.skip;
/** L'unité à afficher à côté de la quantité : celle du bon tant que la ligne est à vérifier. */
export const shownUnit = (l: DeliveryLine) => (unitPending(l) ? l.unit || lineUnit(l) : lineUnit(l));

/** Un colis (paquet, carton, sac, caisse…), comme la famille « colis » de _unit_class() dans la base. */
export function isPackUnit(unit: string | null | undefined): boolean {
  return /^(paquet|paquets|pqt|paq|carton|cartons|crt|ctn|colis|caisse|caisses|cs|sac|sacs|boite|boites|bte|btes|barquette|barquettes|pack|packs|lot|lots|fardeau|fardeaux|filet|filets|plateau|plateaux|sachet|sachets|seau|seaux|bidon|bidons|bac|bacs|poche|poches|bocal|bocaux|pot|pots|botte|bottes|cagette|cagettes|palette|palettes)$/
    .test(prodKey(unit ?? ''));
}

/** Un mot au pluriel s'il y en a plusieurs (paquets, colis, plateaux) ; kg, g, L, cl et ml ne changent pas. Comme _plural(). */
export function plural(word: string, n: number): string {
  if (n <= 1 || /^(kg|g|l|cl|ml)$/i.test(word) || /[sxz]$/.test(word)) return word;
  return /eau$/.test(word) ? `${word}x` : `${word}s`;
}

/** « paquet de 4 pièces » : le contenu d'un colis retenu pour un produit. */
export const packText = (size: number, name: string | null | undefined, unit: string) => `${name || 'colis'} de ${fmtQty(size)} ${plural(unit || 'unité', size)}`;

/** Ce que la vérification d'une ligne demande : le contenu d'un colis, ou la quantité dans l'unité du stock. */
export function unitAsk(l: DeliveryLine): { mode: 'pack' | 'qty'; word: string; count: number; size: number | null } {
  const word = (l.pack_name || (isPackUnit(l.unit) ? l.unit.toLowerCase() : '') || 'colis').trim();
  return { mode: l.packs || isPackUnit(l.unit) ? 'pack' : 'qty', word, count: l.packs ?? l.quantity ?? 0, size: l.pack_size ?? l.product_pack ?? null };
}

/**
 * La ligne vérifiée : la quantité dans l'unité du stock (`unit`), avec les colis s'il y en a. Le total de la ligne ne
 * change pas : le prix unitaire suit la nouvelle quantité (9 € le colis de 6 → 1,50 € la pièce).
 */
export function resolveUnit(l: DeliveryLine, quantity: number, unit: string, pack?: { count: number; size: number; name: string }, lineTotal?: number | null): Partial<DeliveryLine> {
  const q = Math.round(quantity * 1000) / 1000;
  // Le total donné par la personne, sinon celui écrit sur le bon (0044) : il ne dépend pas de l'unité lue.
  const total = lineTotal != null ? lineTotal : l.line_total != null && l.line_total > 0 ? l.line_total : l.unit_price !== null && l.quantity ? l.unit_price * l.quantity : null;
  const patch: Partial<DeliveryLine> = { quantity: q, unit, unit_ok: true, unit_issue: '', unit_price: total !== null && q > 0 ? Math.round((total / q) * 10000) / 10000 : l.unit_price };
  if (lineTotal != null) patch.line_total = Math.round(lineTotal * 100) / 100;
  if (pack) Object.assign(patch, { packs: pack.count, pack_size: pack.size, pack_name: pack.name });
  return patch;
}

/**
 * Ce qu'il faut regarder sur une ligne, avant de valider. `refPrice` : le prix connu du produit (s'il est lisible) ;
 * `withOrder` : la livraison répond à une commande de l'appli (sinon, « pas dans la commande » ne veut rien dire) ;
 * `auto` : la réception va se valider toute seule (une ligne sans produit sera laissée de côté).
 */
export function lineFlags(l: DeliveryLine, today: string, refPrice?: number | null, withOrder = true, auto = false): { tone: 'bad' | 'warn' | 'info'; text: string }[] {
  const out: { tone: 'bad' | 'warn' | 'info'; text: string }[] = [];
  const q = l.quantity ?? 0;
  if (l.skip) return [l.unmatched ? { tone: 'bad', text: 'Pas trouvé : pas entré en stock' } : { tone: 'info', text: 'Pas suivi en stock' }];
  // La quantité n'est pas encore dans l'unité du stock : les autres contrôles n'auraient pas de sens.
  if (unitPending(l)) return [{ tone: 'bad', text: 'Unité à vérifier' }];
  if (isNewLine(l)) {
    if (q > 0) out.push({ tone: 'info', text: 'Nouveau : sera ajouté à la mercuriale' });
  } else if (l.new_product && (l.product_id || l.merc_key)) {
    out.push({ tone: 'info', text: 'Nouveau dans la mercuriale' });
  } else if (!l.product_id && !l.merc_key && q > 0) {
    if (!auto) out.push({ tone: 'bad', text: 'Produit à choisir' });
    else return [isFee(l.label) ? { tone: 'info', text: 'Pas suivi en stock' } : { tone: 'bad', text: 'Pas trouvé : ne sera pas entré en stock' }];
  }
  if (l.ordered !== null && q === 0) out.push({ tone: 'bad', text: `Commandé ${fmtQty(l.ordered)}, pas livré` });
  else if (l.ordered !== null && Math.abs(q - l.ordered) > Math.max(0.01, l.ordered * 0.02)) out.push({ tone: 'warn', text: `Commandé ${fmtQty(l.ordered)}` });
  else if (withOrder && l.ordered === null && l.source !== 'order' && q > 0) out.push({ tone: 'info', text: 'Pas dans la commande' });
  // Le prix de référence est dans l'unité du stock : une ligne dans une autre unité ne se compare pas (0044).
  const sameUnit = !l.unit || !lineUnit(l) || prodKey(l.unit) === prodKey(lineUnit(l));
  if (refPrice && sameUnit && l.unit_price !== null && q > 0 && Math.abs(l.unit_price - refPrice) / refPrice > 0.05) {
    const pct = Math.round((Math.abs(l.unit_price - refPrice) / refPrice) * 100);
    out.push({ tone: 'warn', text: l.unit_price > refPrice ? `Prix +${pct} %` : `Prix −${pct} %` });
  }
  if (l.use_by && q > 0 && l.use_by < addDays(today, 2)) out.push({ tone: 'warn', text: `DLC ${l.use_by.split('-').reverse().join('/')}` });
  return out;
}

/** Total HT des lignes, pour le comparer au total du bon. */
export const linesTotal = (lines: DeliveryLine[]) => Math.round(lines.reduce((t, l) => t + (l.quantity ?? 0) * (l.unit_price ?? 0), 0) * 100) / 100;

export const fmtQty = (n: number) => n.toLocaleString('fr-FR', { maximumFractionDigits: 3 });
const addDays = (iso: string, n: number) => { const x = new Date(`${iso}T12:00:00Z`); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };

/** Recherche dans une liste de produits : chaque mot doit se retrouver (sans accents ni majuscules). */
export function searchProducts<T extends { name: string; label?: string; category?: string }>(list: T[], q: string, max = 40): T[] {
  const words = prodKey(q).split(' ').filter(Boolean);
  if (!words.length) return list.slice(0, max);
  return list.filter((p) => { const k = prodKey(`${p.name} ${p.label ?? ''} ${p.category ?? ''}`); return words.every((w) => k.includes(w)); }).slice(0, max);
}

/** Message de lecture du bon : les refus d'Anthropic arrivent en anglais ; ceux qu'on reconnaît sont expliqués en français. */
export function scanErrorText(err: string | null | undefined): string {
  const e = err ?? '';
  if (/not scoped to a workspace|anthropic-workspace-id/i.test(e)) {
    return "Anthropic refuse la clé : elle n'est rattachée à aucun espace de travail. Le gérant doit créer sur console.anthropic.com une clé dans un espace de travail (« Default » convient), puis la mettre à la place de anthropic_api_key dans le coffre de Supabase. Ensuite, touche « Relire le bon ».";
  }
  if (/credit balance is too low/i.test(e)) {
    return "Plus de crédit chez Anthropic : le gérant doit en ajouter sur console.anthropic.com (Billing). Ensuite, touche « Relire le bon ».";
  }
  return e;
}
