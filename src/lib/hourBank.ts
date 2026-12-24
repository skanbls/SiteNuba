/**
 * Compteur d'heures (migration 0045) : heures à récupérer ou à rattraper par rapport au contrat.
 * La base calcule tout (hours_bank, hours_bank_team) ; ici, la mise en mots et la saisie des ajustements.
 */

/** Minutes. `planned` (0048) : comptées d'après le planning, les jours passés où personne de l'équipe n'a pointé. */
export interface HourWeek { week: string; worked: number; planned?: number; credit: number; expected: number; gap: number }
export interface HourCurrent { week: string; worked: number; planned?: number; credit: number; expected: number; left: number }
export type AdjustKind = 'depart' | 'paiement' | 'correction';
export interface HourAdjust { id: string; day: string; minutes: number; kind: AdjustKind; note: string; by_name: string | null }
export interface HourBank {
  profile_id: string; first_name: string; last_name: string;
  /** Pas de compteur pour le gérant, un extra ou un contrat à 0 h. */
  tracked: boolean;
  contract: string; weekly_hours: number; work_days: number;
  /** Départ du compteur pour cette personne : réglage général, ou son arrivée. */
  start_on: string | null; started: boolean;
  /** Minutes : positif = à récupérer, négatif = à rattraper. */
  balance: number; weeks_total: number; adjust_total: number;
  current: HourCurrent | null;
  /** Semaines finies, la plus récente d'abord (absent dans la liste de l'équipe). */
  weeks?: HourWeek[];
  adjustments?: HourAdjust[];
  can_edit?: boolean;
}
export interface TeamBank {
  start_on: string;
  closed_days: { day: string; note: string }[];
  people: HourBank[];
  /** Prénoms des extras et des contrats à 0 h. */
  untracked: string[];
}

export const ADJUST_KIND: Record<AdjustKind, string> = {
  depart: 'Solde de départ',
  paiement: 'Heures payées',
  correction: 'Correction',
};

/** 330 → « 5 h 30 », 60 → « 1 h », 15 → « 15 min », 0 → « 0 h ». Toujours sans signe. */
export function hm(min: number): string {
  const m = Math.round(Math.abs(min));
  const h = Math.floor(m / 60);
  const r = m % 60;
  if (h === 0 && r > 0) return `${r} min`;
  return r === 0 ? `${h} h` : `${h} h ${String(r).padStart(2, '0')}`;
}

/** Le solde en mots, et sa couleur : à jour (moins de 15 minutes d'écart), à récupérer, à rattraper. */
export function balanceText(min: number): { text: string; tone: 'ok' | 'warn' | 'bad'; short: string } {
  if (Math.abs(min) < 15) return { text: 'À jour', tone: 'ok', short: 'À jour' };
  if (min > 0) return { text: `${hm(min)} à récupérer`, tone: 'warn', short: `+${hm(min)}` };
  return { text: `${hm(min)} à rattraper`, tone: 'bad', short: `−${hm(min)}` };
}

/** Écart d'une semaine : « +2 h », « −1 h 30 », « juste ». */
export function gapText(min: number): string {
  if (Math.abs(min) < 1) return 'juste';
  return `${min > 0 ? '+' : '−'}${hm(min)}`;
}

/** Heures saisies : « 3 », « 3,5 », « 3h30 », « 3 h 30 », « 3:30 », « 45 min ». Minutes, ou null si illisible. */
export function parseHours(s: string): number | null {
  const t = s.trim().toLowerCase().replace(/\s+/g, '');
  if (!t) return null;
  let m: RegExpMatchArray | null;
  if ((m = t.match(/^(\d{1,4})(?:h|:)(\d{1,2})?(?:min)?$/))) {
    const min = Number(m[2] ?? 0);
    return min < 60 ? Number(m[1]) * 60 + min : null;
  }
  if ((m = t.match(/^(\d{1,3})min$/))) return Number(m[1]);
  if ((m = t.match(/^(\d{1,4})(?:[.,](\d{1,2}))?$/))) return Math.round(Number(`${m[1]}.${m[2] ?? 0}`) * 60);
  return null;
}

/** Ce qui est fait cette semaine : pointé (et compté d'après le planning) + absences, sur le contrat. */
export function weekProgress(c: HourCurrent): { done: number; pct: number } {
  const done = c.worked + (c.planned ?? 0) + c.credit;
  return { done, pct: c.expected > 0 ? Math.min(100, Math.round((done / c.expected) * 100)) : 0 };
}
