/**
 * Planning comparé aux pointages, compteur d'heures au bout de chaque ligne (migration 0047), comme sur Skello.
 * La base rend la semaine de chacun (planning_hours) ; ici, la mise en face des services et des pointages, et les mots.
 * Depuis la 0049 : la semaine se lit en heures à faire (contrat moins absences), le cumul part du début du contrat.
 */
import { hm } from './hourBank';

export interface WeekEntry {
  id: string; clock_in: string; clock_out: string | null; source: string; needs_review: boolean;
  /** Minutes de pause. */
  pause: number; on_break: boolean;
}
/** Un jour : minutes prévues (pause du planning déduite), pointées, part d'absence. */
export interface WeekDay { day: string; planned: number; worked: number; credit: number }
export interface PersonWeek {
  profile_id: string;
  /** Pas de compteur pour le gérant, un extra ou un contrat à 0 h. */
  tracked: boolean;
  /** Le compteur a commencé avant la fin de cette semaine (et le contrat n'était pas fini avant elle). */
  started: boolean;
  /** Départ du cumul : le début du contrat, jamais avant le départ réglé dans Pointeuse. */
  start_on: string | null; contract: string; weekly_hours: number;
  /** Fin du contrat (CDD) ; `ended` : fini avant cette semaine (0049). */
  contract_end?: string | null; ended?: boolean;
  /** Minutes : contrat, prévu au planning, pointé (pauses déduites). */
  expected: number; planned: number; worked: number;
  /** Absences comptées, écart de la semaine, cumul avant la semaine et en fin de semaine si le planning est suivi. */
  credit?: number; gap?: number; balance_start?: number; adjust_in?: number; balance_end?: number;
  /** Heures à faire cette semaine : contrat moins absences comptées (0049). */
  todo?: number;
  days: WeekDay[];
  entries: WeekEntry[];
}
export interface PlanningHours {
  week: string; today: string; all: boolean;
  /** Départ du compteur d'heures (réglage de Pointeuse) : aucun cumul ne part avant (0048). */
  start_on?: string | null;
  people: PersonWeek[];
}

type ShiftLike = { id: string; profile_id: string; starts_at: string; ends_at: string };
export type RealTone = 'ok' | 'warn' | 'bad' | 'info';
export interface Real {
  status: 'ok' | 'late' | 'early' | 'over' | 'mixed' | 'missing' | 'waiting' | 'open';
  tone: RealTone;
  /** Ce qu'affiche la case : « 11:02 – 18:01 », « Pas pointé », « En service depuis 11:03 ». */
  text: string;
  /** Le détail : « retard 12 min », « parti 20 min plus tôt », « +30 min ». */
  note: string;
  entries: WeekEntry[];
}

/** Tolérances : 5 minutes de retard ou d'avance au départ ; 15 minutes de plus avant de le signaler. */
export const LATE_MIN = 5;
export const OVER_MIN = 15;

const ms = (iso: string) => new Date(iso).getTime();
const time = (iso: string) => new Date(iso).toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' });
const mins = (a: number, b: number) => Math.round((a - b) / 60000);
const overlap = (a0: number, a1: number, b0: number, b1: number) => Math.max(0, Math.min(a1, b1) - Math.max(a0, b0));

/** Pause écrite dans la note d'un service (« pause 30 min », comme dans le fichier du planning), en minutes. */
export function notedPause(note: string | null | undefined): number {
  const m = /pause\s*(\d{1,3})\s*min/i.exec(note ?? '');
  return m ? Number(m[1]) : 0;
}

/** Durée de travail d'un service : de l'arrivée au départ, moins la pause notée. Millisecondes. */
export function shiftWorkMs(s: { starts_at: string; ends_at: string; note?: string | null }): number {
  return Math.max(0, ms(s.ends_at) - ms(s.starts_at) - notedPause(s.note) * 60000);
}

/**
 * Met chaque pointage en face du service de la même personne qu'il recouvre le plus (ou du plus proche, à deux heures
 * près) ; les autres sont « hors planning ». Un service passé sans pointage : « Pas pointé » (il manque au compteur).
 */
export function matchShifts(shifts: ShiftLike[], entries: WeekEntry[], now: number): { byShift: Map<string, Real>; extra: WeekEntry[] } {
  const mine = [...shifts].sort((a, b) => a.starts_at.localeCompare(b.starts_at));
  const given = new Map<string, WeekEntry[]>();
  const extra: WeekEntry[] = [];
  for (const e of entries) {
    const e0 = ms(e.clock_in);
    const e1 = e.clock_out ? ms(e.clock_out) : Math.max(now, e0);
    let best: ShiftLike | null = null;
    let score = 0;
    for (const s of mine) {
      const o = overlap(e0, e1, ms(s.starts_at), ms(s.ends_at));
      if (o > score) { best = s; score = o; }
    }
    if (!best) {
      // Arrivé et reparti avant le service, ou juste après : le plus proche, à deux heures près.
      let gap = 2 * 3_600_000;
      for (const s of mine) {
        const d = Math.min(Math.abs(e1 - ms(s.starts_at)), Math.abs(e0 - ms(s.ends_at)));
        if (d <= gap) { best = s; gap = d; }
      }
    }
    if (best) given.set(best.id, [...(given.get(best.id) ?? []), e]);
    else extra.push(e);
  }
  const byShift = new Map<string, Real>();
  for (const s of mine) {
    const list = (given.get(s.id) ?? []).sort((a, b) => a.clock_in.localeCompare(b.clock_in));
    const s0 = ms(s.starts_at);
    const s1 = ms(s.ends_at);
    if (list.length === 0) {
      if (now >= s1) byShift.set(s.id, { status: 'missing', tone: 'bad', text: 'Pas pointé', note: '', entries: [] });
      else if (now >= s0 + LATE_MIN * 60000) byShift.set(s.id, { status: 'waiting', tone: 'warn', text: 'Pas encore pointé', note: `retard ${hm(mins(now, s0))}`, entries: [] });
      continue;
    }
    const first = list[0];
    const last = list[list.length - 1];
    const late = mins(ms(first.clock_in), s0);
    const lateNote = late > LATE_MIN ? `retard ${hm(late)}` : '';
    if (!last.clock_out) {
      byShift.set(s.id, { status: 'open', tone: late > LATE_MIN ? 'warn' : 'info', text: `En service depuis ${time(first.clock_in)}`, note: lateNote, entries: list });
      continue;
    }
    const early = mins(s1, ms(last.clock_out));
    const notes = [lateNote, early > LATE_MIN ? `parti ${hm(early)} plus tôt` : '', -early > OVER_MIN ? `+${hm(-early)}` : ''].filter(Boolean);
    const status: Real['status'] = notes.length === 0 ? 'ok' : notes.length > 1 ? 'mixed' : late > LATE_MIN ? 'late' : early > LATE_MIN ? 'early' : 'over';
    byShift.set(s.id, {
      status,
      tone: status === 'ok' ? 'ok' : status === 'over' ? 'info' : 'warn',
      text: list.length > 1 ? list.map((e) => `${time(e.clock_in)}–${e.clock_out ? time(e.clock_out) : '…'}`).join(', ') : `${time(first.clock_in)}–${time(last.clock_out)}`,
      note: notes.join(' · '),
      entries: list,
    });
  }
  return { byShift, extra };
}

/** Le jour de service (5 h – 5 h, heure de Paris) d'un instant. */
export function serviceDay(iso: string): string {
  const d = new Date(new Date(iso).getTime() - 5 * 3_600_000);
  const p = new Intl.DateTimeFormat('fr-CA', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(d);
  const v = (t: string) => p.find((x) => x.type === t)?.value ?? '';
  return `${v('year')}-${v('month')}-${v('day')}`;
}

/** Minutes signées : « +1 h 30 », « −2 h », « 0 h ». */
export function signed(min: number): string {
  if (Math.abs(min) < 1) return '0 h';
  return `${min > 0 ? '+' : '−'}${hm(min)}`;
}

export type Tone = 'ok' | 'warn' | 'info';

/** Heures à faire dans la semaine : le contrat moins les absences comptées (formation, congés, fermeture). Minutes. */
export function todoOf(p: PersonWeek): number {
  return p.todo ?? Math.max(0, p.expected - (p.credit ?? 0));
}

/**
 * La semaine, en heures à faire : ce que le planning (et les pointages des jours passés) donne par rapport au contrat
 * moins les absences. Semaine en cours ou à venir : « ajoute 2 h », « retire 1 h 30 » ; passée : « 2 h de moins ».
 */
export function weekHint(p: PersonWeek, week: string, today: string): { text: string; tone: Tone } | null {
  if (!p.tracked || !p.started || p.gap === undefined) return null;
  const past = addDays(week, 7) <= today;
  if (todoOf(p) === 0 && (p.credit ?? 0) > 0 && p.planned === 0 && p.worked === 0) return { text: 'absence comptée', tone: 'ok' };
  if (Math.abs(p.gap) < 15) return { text: 'semaine juste', tone: 'ok' };
  if (p.gap < 0) return { text: past ? `${hm(p.gap)} de moins` : `ajoute ${hm(p.gap)}`, tone: 'warn' };
  return { text: past ? `${hm(p.gap)} de plus` : `retire ${hm(p.gap)}`, tone: 'info' };
}

/**
 * Le cumul depuis le début du contrat, en fin de semaine (si le planning est suivi) : « 15 h à récupérer »,
 * « 3 h à rattraper », « à jour ».
 */
export function counterEnd(p: PersonWeek): { value: string; hint: string; tone: Tone } | null {
  if (!p.tracked) return null;
  if (p.ended) return { value: '', hint: 'contrat terminé', tone: 'info' };
  if (!p.started || p.balance_end === undefined) {
    return p.start_on ? { value: '', hint: `cumul à partir du ${frDay(p.start_on)}`, tone: 'info' } : null;
  }
  const end = p.balance_end;
  if (Math.abs(end) < 15) return { value: signed(0), hint: 'à jour', tone: 'ok' };
  if (end < 0) return { value: signed(end), hint: `${hm(end)} à rattraper`, tone: 'warn' };
  return { value: signed(end), hint: `${hm(end)} à récupérer`, tone: 'info' };
}

/**
 * Une phrase pour les détails : « Cumul depuis le début du contrat (1er déc.) : +1 h avant la semaine, −2 h à la fin si
 * le planning est suivi. »
 */
export function counterLine(p: PersonWeek, week: string, today: string): string {
  if (!p.tracked || !p.started || p.balance_start === undefined || p.balance_end === undefined) return '';
  const past = addDays(week, 7) <= today;
  const adj = p.adjust_in ? ` (dont ${signed(p.adjust_in)} d'ajustement)` : '';
  const since = p.start_on ? ` (${frDay(p.start_on)})` : '';
  return `Cumul depuis le début du contrat${since} : ${signed(p.balance_start)} avant la semaine, ${signed(p.balance_end)} ${past ? 'à la fin' : 'à la fin si le planning est suivi'}${adj}.`;
}

/** « 30 h à faire, 5 h d'absence comptées ». */
export function todoLine(p: PersonWeek): string {
  if (!p.tracked || !p.started) return '';
  const c = p.credit ?? 0;
  return `${hm(todoOf(p))} à faire${c > 0 ? `, ${hm(c)} d'absence comptées` : ''}`;
}

function addDays(day: string, n: number): string {
  const d = new Date(`${day}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
/** « 1er déc. », « 15 déc. ». */
export const frDay = (day: string) =>
  new Date(`${day}T12:00:00Z`).toLocaleDateString('fr-FR', { day: 'numeric', month: 'short', timeZone: 'UTC' }).replace(/^1 /, '1er ');
