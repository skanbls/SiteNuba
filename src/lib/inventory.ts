/**
 * L'inventaire en cours, gardé sur l'appareil (0050) : un comptage complet prend des heures, et l'appli peut se recharger
 * entre-temps (mise à jour, écran verrouillé longtemps). Chaque compte garde l'heure où il a été tapé : la base rajoute ce
 * qui a bougé depuis (livraison validée, « − » au service) et ne remplace pas un compte plus récent.
 */
import { serviceDay } from './planningHours';
import { prodKey } from './deliveries';

export const DRAFT_KEY = 'nuba-inventaire';
/** Un comptage oublié sur l'appareil n'est plus repris au bout de 36 heures. */
export const DRAFT_MAX_MS = 36 * 3_600_000;

export interface Draft {
  saved: number;
  counts: Record<string, string>;
  units: Record<string, string>;
  times: Record<string, string>;
}

type Store = Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>;
const store = (): Store | null => {
  try {
    return typeof localStorage === 'undefined' ? null : localStorage;
  } catch {
    return null;
  }
};

const isMap = (v: unknown): v is Record<string, string> =>
  !!v && typeof v === 'object' && !Array.isArray(v) && Object.values(v as object).every((x) => typeof x === 'string');

/** Les quantités saisies (une case vide ne compte pas). */
export const draftSize = (d: Pick<Draft, 'counts'> | null) => (d ? Object.values(d.counts).filter((v) => v.trim() !== '').length : 0);

/** Le comptage gardé sur l'appareil, s'il a moins de 36 heures et au moins une quantité saisie. */
export function readDraft(now = Date.now(), s: Store | null = store()): Draft | null {
  if (!s) return null;
  try {
    const d = JSON.parse(s.getItem(DRAFT_KEY) ?? 'null') as Partial<Draft> | null;
    if (!d || typeof d.saved !== 'number' || now - d.saved > DRAFT_MAX_MS || d.saved > now + 60_000) return null;
    if (!isMap(d.counts) || !isMap(d.units ?? {}) || !isMap(d.times ?? {})) return null;
    const draft: Draft = { saved: d.saved, counts: d.counts, units: d.units ?? {}, times: d.times ?? {} };
    return draftSize(draft) > 0 ? draft : null;
  } catch {
    return null;
  }
}

/** Garde le comptage (ou l'efface s'il n'y a plus rien de saisi). Sans mémoire disponible : rien, sans erreur. */
export function writeDraft(d: Omit<Draft, 'saved'> | null, now = Date.now(), s: Store | null = store()) {
  if (!s) return;
  try {
    if (!d || draftSize(d) === 0) s.removeItem(DRAFT_KEY);
    else s.setItem(DRAFT_KEY, JSON.stringify({ ...d, saved: now }));
  } catch {
    // Mémoire pleine ou refusée (navigation privée) : l'inventaire marche quand même, sans reprise.
  }
}

/** Compté aujourd'hui (jour de service, 5 h – 5 h) ? */
export const countedToday = (countedAt: string | null | undefined, now = new Date()) =>
  !!countedAt && serviceDay(countedAt) === serviceDay(now.toISOString());

/** Le message après l'enregistrement : quantités changées, et comptes sans changement. */
export function savedText(changed: number, sent: number): string {
  const same = Math.max(0, sent - changed);
  const head = changed === 0 ? 'Aucune quantité à changer' : `Inventaire enregistré : ${changed} quantité${changed > 1 ? 's' : ''} mise${changed > 1 ? 's' : ''} à jour`;
  if (same === 0) return head;
  return `${head}${changed === 0 ? ' : ' : ', '}${same} produit${same > 1 ? 's' : ''} compté${same > 1 ? 's' : ''} sans changement`;
}

/**
 * La liste de l'inventaire, c'est toute la mercuriale Nuba (demande du gérant, 31/12) : les produits de la mercuriale
 * qui ne sont pas encore suivis en stock, à ajouter (stock_add_from_merc) avant de compter. Un produit retiré du suivi
 * (relié à la mercuriale, ou du même nom) n'est pas repris : quelqu'un l'a retiré exprès.
 */
export function untrackedMerc(
  merc: { key: string; name: string }[],
  products: { name: string; merc_key?: string | null; active: boolean }[],
): string[] {
  const linked = new Set(products.flatMap((p) => (p.merc_key ? [p.merc_key] : [])));
  const free = products.filter((p) => !p.merc_key);
  const activeNames = new Set(free.filter((p) => p.active).map((p) => prodKey(p.name)));
  const retired = new Set(free.filter((p) => !p.active).map((p) => prodKey(p.name)).filter((k) => !activeNames.has(k)));
  const seen = new Set<string>();
  return merc.filter((m) => {
    if (!m.key || linked.has(m.key) || retired.has(m.key) || seen.has(m.key)) return false;
    seen.add(m.key);
    return true;
  }).map((m) => m.key);
}
