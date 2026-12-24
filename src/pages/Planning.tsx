import { useCallback, useMemo, useState, type FormEvent } from 'react';
import { DocumentSheet } from '../components/Documents';
import { Icon } from '../components/Icon';
import { Avatar, Field, Layout, Loading, Section, Sheet, Spinner, useToast } from '../components/ui';
import { useLeaves, usePlanningHours, useRefresh, useShifts, useSites, useSwaps, useTeam } from '../lib/data';
import { hm } from '../lib/hourBank';
import { counterEnd, counterLine, matchShifts, serviceDay, shiftWorkMs, todoLine, todoOf, weekHint, type PersonWeek, type Real, type WeekEntry } from '../lib/planningHours';
import { useMe, useSession } from '../lib/session';
import { frError, supabase } from '../lib/supabase';
import { addDays, dayKey, fmtDateShort, fmtDur, fmtTime, shiftRange, timeInput, weekStart } from '../lib/time';
import { ABSENCE_REASONS, LEAVE_LABEL, PART_LABEL, REASON_LABEL, REASON_SHORT, STATUS_LABEL, STATUS_PILL, fullName, type LeavePart, type LeaveReason, type LeaveRequest, type Profile, type Shift, type ShiftSwap, type Site } from '../lib/types';
import { useCan } from '../lib/rights';

const AREAS = ['Salle', 'Bar', 'Cuisine'];
const DAYS = ['Lun', 'Mar', 'Mer', 'Jeu', 'Ven', 'Sam', 'Dim'];
const areaClass = (a: string) => ({ salle: 'a-salle', bar: 'a-bar', cuisine: 'a-cuisine' } as Record<string, string>)[a.trim().toLowerCase()] ?? 'a-autre';
/** Durée de travail d'un service : la pause notée (« pause 30 min ») est déduite, comme dans le fichier du planning. */
const shiftMs = (s: Pick<Shift, 'starts_at' | 'ends_at' | 'note'>) => shiftWorkMs(s);
const hours = (h: number) => String(h).replace('.', ',');
/** Service décrit en une ligne : ven. 20 nov., 18:00 – 01:00, Salle. */
const shiftLine = (s: Pick<Shift, 'starts_at' | 'ends_at' | 'area'>) =>
  `${new Date(s.starts_at).toLocaleDateString('fr-FR', { weekday: 'short', day: 'numeric', month: 'short' })}, ${fmtTime(s.starts_at)} – ${fmtTime(s.ends_at)}${s.area ? `, ${s.area}` : ''}`;
const leaveOn = (leaves: LeaveRequest[], profileId: string, day: string) =>
  leaves.find((l) => l.status === 'approved' && l.profile_id === profileId && l.start_date <= day && day <= l.end_date);
const onLeave = (leaves: LeaveRequest[], profileId: string, day: string) => !!leaveOn(leaves, profileId, day);
/** Nom d'une absence : son motif quand on a le droit de le voir, sinon simplement « Absence ». */
const leaveName = (l: LeaveRequest) => (l.kind === 'indisponibilite' ? LEAVE_LABEL.indisponibilite : l.reason ? REASON_LABEL[l.reason] : 'Absence');
/** Ce qu'affiche la case du planning : « CP », « Maladie », « Absent (matin) »… */
const leaveTag = (l: LeaveRequest) =>
  `${l.kind === 'indisponibilite' ? 'Indispo' : l.reason ? REASON_SHORT[l.reason] : 'Absent'}${l.part === 'am' ? ' (matin)' : l.part === 'pm' ? ' (ap.-midi)' : ''}`;

type Editing = { shift: Shift } | { profileId: string; day: string } | null;

/** Ce qui a été pointé, en face d'un service (0047) : « Pointé 11:02–18:01 », « Pas pointé »… */
const realLabel = (r: Real) => (['ok', 'late', 'early', 'over', 'mixed'].includes(r.status) ? `Pointé ${r.text}` : r.text);

export default function Planning() {
  const me = useMe();
  const can = useCan();
  const editor = can('planning');
  const manager = me.role !== 'equipier';
  const toast = useToast();
  const refresh = useRefresh();
  const todayKey = dayKey(new Date());
  const thisWeek = useMemo(() => weekStart(new Date()), []);
  const [week, setWeek] = useState(thisWeek);
  const [day, setDay] = useState(todayKey);
  const days = useMemo(() => Array.from({ length: 7 }, (_, i) => addDays(week, i)), [week]);
  const weekEnd = useMemo(() => addDays(week, 7), [week]);

  const shifts = useShifts(week, weekEnd);
  const team = useTeam();
  const sites = useSites();
  const leaves = useLeaves(dayKey(addDays(thisWeek, -7)));
  const swaps = useSwaps();
  const people = useMemo(() => new Map((team.data ?? []).map((p) => [p.id, p])), [team.data]);
  const active = (team.data ?? []).filter((p) => p.active);
  // Le gérant (ou un responsable du planning) choisit qui apparaît sur le planning (migration 0032).
  const shown = active.filter((p) => p.on_planning !== false);
  const hiddenCount = active.length - shown.length;
  const list = (shifts.data ?? []).filter((s) => people.get(s.profile_id)?.on_planning !== false);
  const allLeaves = leaves.data ?? [];

  // 0047 : les pointages en face des services, et le compteur d'heures au bout de chaque ligne (comme sur Skello).
  const weekKey = dayKey(week);
  const hoursQ = usePlanningHours(weekKey);
  const hd = hoursQ.data ?? null;
  const hoursOf = useMemo(() => new Map<string, PersonWeek>((hd?.people ?? []).map((h) => [h.profile_id, h])), [hd]);
  const reals = useMemo(() => {
    const byShift = new Map<string, Real>();
    const extra = new Map<string, WeekEntry[]>();
    const now = Date.now();
    for (const h of hd?.people ?? []) {
      const r = matchShifts(list.filter((s) => s.profile_id === h.profile_id), h.entries, now);
      r.byShift.forEach((v, k) => byShift.set(k, v));
      for (const e of r.extra) {
        const k = `${h.profile_id}|${serviceDay(e.clock_in)}`;
        extra.set(k, [...(extra.get(k) ?? []), e]);
      }
    }
    return { byShift, extra };
  }, [hd, list]);
  const showTotals = !!hd && hd.people.some((h) => people.get(h.profile_id)?.on_planning !== false);
  const today = hd?.today ?? todayKey;

  const [editing, setEditing] = useState<Editing>(null);
  const [leaveSheet, setLeaveSheet] = useState(false);
  const [swapSheet, setSwapSheet] = useState(false);
  const [busy, setBusy] = useState(false);
  const [whoSheet, setWhoSheet] = useState(false);
  const closeWho = useCallback(() => setWhoSheet(false), []);
  const closeEdit = useCallback(() => setEditing(null), []);
  const closeLeave = useCallback(() => setLeaveSheet(false), []);
  const { pin } = useSession();
  const [arret, setArret] = useState(false);
  const closeArret = useCallback(() => setArret(false), []);
  const closeSwap = useCallback(() => setSwapSheet(false), []);

  const go = (w: Date) => {
    setWeek(w);
    const k = dayKey(new Date());
    setDay(w.getTime() === thisWeek.getTime() ? k : dayKey(w));
  };

  const ofDay = list.filter((s) => dayKey(s.starts_at) === day).sort((a, b) => {
    const ia = AREAS.indexOf(a.area), ib = AREAS.indexOf(b.area);
    return (ia < 0 ? 9 : ia) - (ib < 0 ? 9 : ib) || a.starts_at.localeCompare(b.starts_at);
  });

  const dayExtras = shown.flatMap((p) => (reals.extra.get(`${p.id}|${day}`) ?? []).map((e) => ({ p, e })));

  const totals = shown.map((p) => ({ p, ms: list.filter((s) => s.profile_id === p.id).reduce((t, s) => t + shiftMs(s), 0) }));
  const weekLeaves = allLeaves.filter((l) => l.status === 'approved' && l.start_date < dayKey(weekEnd) && l.end_date >= dayKey(week) && people.get(l.profile_id)?.on_planning !== false);
  const pendingLeaves = allLeaves.filter((l) => l.status === 'pending');
  const pendingSwaps = (swaps.data ?? []).filter((w) => w.status === 'pending');
  const myLeaves = allLeaves.filter((l) => l.profile_id === me.id);
  const mySwaps = (swaps.data ?? []).filter((w) => w.from_profile === me.id || w.to_profile === me.id);

  async function act(run: () => PromiseLike<{ error: { message: string } | null }>, done: string, ...keys: string[]) {
    setBusy(true);
    const { error } = await run();
    setBusy(false);
    if (error) return toast(frError(error), 'bad');
    await refresh(...keys);
    toast(done);
  }

  async function copyPrevious() {
    setBusy(true);
    const prev = await supabase.from('shifts').select('*').gte('starts_at', addDays(week, -7).toISOString()).lt('starts_at', week.toISOString());
    if (prev.error) {
      setBusy(false);
      return toast(frError(prev.error), 'bad');
    }
    const rows = (prev.data as Shift[])
      .filter((s) => people.get(s.profile_id)?.active)
      .map((s) => ({ profile_id: s.profile_id, site_id: s.site_id, area: s.area, note: s.note, starts_at: addDays(new Date(s.starts_at), 7).toISOString(), ends_at: addDays(new Date(s.ends_at), 7).toISOString() }));
    if (!rows.length) {
      setBusy(false);
      return toast("La semaine précédente n'a aucun service à recopier.", 'bad');
    }
    await act(() => supabase.from('shifts').insert(rows), `${rows.length} service${rows.length > 1 ? 's' : ''} recopié${rows.length > 1 ? 's' : ''}`, 'shifts');
  }

  const leaveRow = (l: LeaveRequest, decide: boolean) => {
    const p = people.get(l.profile_id);
    return (
      <div className="row wrap" key={l.id}>
        <Avatar p={p} />
        <div className="grow">
          <span className="t">{fullName(p)} · {leaveName(l)}</span>
          <span className="sub">{l.start_date === l.end_date ? `le ${fmtDateShort(l.start_date)}${l.part && l.part !== 'full' ? `, ${PART_LABEL[l.part].toLowerCase()}` : ''}` : `du ${fmtDateShort(l.start_date)} au ${fmtDateShort(l.end_date)}`}{l.note ? ` · ${l.note}` : ''}{l.document_id ? ' · justificatif reçu' : ''}</span>
        </div>
        <div className="end">
          {decide && l.status === 'pending' ? (
            <>
              <button type="button" className="btn sm no" disabled={busy} onClick={() => void act(() => supabase.rpc('decide_leave', { p_id: l.id, p_approve: false }), 'Demande refusée', 'leaves')}>Refuser</button>
              <button type="button" className="btn sm pri" disabled={busy} onClick={() => void act(() => supabase.rpc('decide_leave', { p_id: l.id, p_approve: true }), 'Demande acceptée', 'leaves')}>Accepter</button>
            </>
          ) : (
            <>
              <span className={`pill ${STATUS_PILL[l.status]}`}>{STATUS_LABEL[l.status]}</span>
              {(editor || (l.profile_id === me.id && l.status === 'pending')) && (
                <button type="button" className="btn sm" disabled={busy} onClick={() => void act(() => supabase.from('leave_requests').delete().eq('id', l.id), editor ? 'Absence supprimée' : 'Demande annulée', 'leaves')}>{editor ? 'Supprimer' : 'Annuler'}</button>
              )}
            </>
          )}
        </div>
      </div>
    );
  };

  const swapRow = (w: ShiftSwap, decide: boolean) => (
    <div className="row wrap" key={w.id}>
      <Avatar p={people.get(w.from_profile)} />
      <div className="grow">
        <span className="t">{fullName(people.get(w.from_profile))} cède à {fullName(people.get(w.to_profile))}</span>
        <span className="sub">{w.shifts ? shiftLine(w.shifts) : 'Service supprimé'}{w.note ? ` · ${w.note}` : ''}</span>
      </div>
      <div className="end">
        {decide && w.status === 'pending' ? (
          <>
            <button type="button" className="btn sm no" disabled={busy} onClick={() => void act(() => supabase.rpc('decide_swap', { p_id: w.id, p_approve: false }), 'Échange refusé', 'swaps')}>Refuser</button>
            <button type="button" className="btn sm pri" disabled={busy} onClick={() => void act(() => supabase.rpc('decide_swap', { p_id: w.id, p_approve: true }), 'Échange accepté, le planning est à jour', 'swaps', 'shifts')}>Accepter</button>
          </>
        ) : (
          <>
            <span className={`pill ${STATUS_PILL[w.status]}`}>{STATUS_LABEL[w.status]}</span>
            {w.status === 'pending' && w.from_profile === me.id && (
              <button type="button" className="btn sm" disabled={busy} onClick={() => void act(() => supabase.from('shift_swaps').delete().eq('id', w.id), 'Demande annulée', 'swaps')}>Annuler</button>
            )}
          </>
        )}
      </div>
    </div>
  );

  return (
    <Layout title="Planning" right={editor && <button type="button" className="btn sm pri" onClick={() => setEditing({ profileId: '', day })}><Icon name="plus" size={16} />Service</button>}>
      <div className="weeknav">
        <button type="button" className="btn sm" aria-label="Semaine précédente" onClick={() => go(addDays(week, -7))}><Icon name="back" size={16} /></button>
        <p className="lead">Semaine du {week.getDate()} au {fmtDateShort(addDays(week, 6))}</p>
        <button type="button" className="btn sm" aria-label="Semaine suivante" onClick={() => go(addDays(week, 7))}><Icon name="chev" size={16} /></button>
      </div>
      {week.getTime() !== thisWeek.getTime() && <button type="button" className="link center" onClick={() => go(thisWeek)}>Revenir à cette semaine</button>}

      <Section>
        <div className="chips" role="group" aria-label="Jour">
          {days.map((d, i) => {
            const k = dayKey(d);
            const n = list.filter((s) => dayKey(s.starts_at) === k).length;
            return (
              <button key={k} type="button" className="chip" aria-pressed={k === day} onClick={() => setDay(k)} aria-label={`${DAYS[i]} ${d.getDate()}${n > 0 ? `, ${n} service${n > 1 ? 's' : ''}` : ''}`}>
                {DAYS[i]} {d.getDate()}{n > 0 && <small className="num" style={{ opacity: 0.7 }}>{n}</small>}
              </button>
            );
          })}
        </div>
        {shifts.isLoading ? <Loading /> : shifts.error ? <div className="list"><p className="empty err">{frError(shifts.error)}</p></div> : (
          <div className="list">
            {ofDay.length === 0 && dayExtras.length === 0 && <p className="empty">Aucun service prévu ce jour-là.</p>}
            {ofDay.map((s) => {
              const p = people.get(s.profile_id);
              const r = reals.byShift.get(s.id);
              const body = (
                <>
                  <Avatar p={p} />
                  <div className="grow">
                    <span className="t">{fullName(p)}{s.profile_id === me.id ? ' (toi)' : ''}</span>
                    <span className={`tag ${areaClass(s.area)}`}>{s.area || 'Poste non précisé'}</span>
                    {s.note && <span className="sub">{s.note}</span>}
                  </div>
                  <div className="end">
                    {onLeave(allLeaves, s.profile_id, dayKey(s.starts_at)) && <span className="pill bad">Absent ce jour-là</span>}
                    <div style={{ textAlign: 'right' }}>
                      <span className="t num" style={{ display: 'block' }}>{fmtTime(s.starts_at)} – {fmtTime(s.ends_at)}</span>
                      <span className="sub num">{fmtDur(shiftMs(s))}</span>
                      {r && <span className={`sub num real ${r.tone}`} data-real={r.status} style={{ display: 'block' }}>{realLabel(r)}{r.note ? ` · ${r.note}` : ''}</span>}
                    </div>
                  </div>
                </>
              );
              return editor
                ? <button type="button" className="row wrap" key={s.id} onClick={() => setEditing({ shift: s })}>{body}</button>
                : <div className="row wrap" key={s.id}>{body}</div>;
            })}
            {dayExtras.map(({ p, e }) => (
              <div className="row wrap" key={e.id} data-extra-row={p?.first_name}>
                <Avatar p={p} />
                <div className="grow">
                  <span className="t">{fullName(p)}{p?.id === me.id ? ' (toi)' : ''}</span>
                  <span className="tag a-autre">Hors planning</span>
                </div>
                <div className="end" style={{ textAlign: 'right', display: 'block' }}>
                  <span className="t num" style={{ display: 'block' }}>{fmtTime(e.clock_in)} – {e.clock_out ? fmtTime(e.clock_out) : '…'}</span>
                  <span className="sub">Pointé sans service prévu</span>
                </div>
              </div>
            ))}
          </div>
        )}
        {editor && !shifts.isLoading && list.length === 0 && (
          <button type="button" className="btn" disabled={busy} onClick={() => void copyPrevious()}><Icon name="copy" />Recopier la semaine précédente</button>
        )}
      </Section>

      <Section title="Vue de la semaine" right={editor && !pin && <button type="button" className="link" onClick={() => setWhoSheet(true)} data-testid="planning-who">Qui afficher</button>}>
        <div className="scroll-x">
          <table className="week">
            <thead>
              <tr>
                <th></th>
                {days.map((d, i) => (<th key={i} className={dayKey(d) === todayKey ? 'today' : undefined}>{DAYS[i]} {d.getDate()}</th>))}
                {showTotals && <th className="tot" data-testid="planning-totals-head">Semaine<small>à faire, puis cumul depuis le contrat</small></th>}
              </tr>
            </thead>
            <tbody>
              {shown.map((p) => (
                <tr key={p.id}>
                  <th>{p.first_name}</th>
                  {days.map((d) => {
                    const k = dayKey(d);
                    const mine = list.filter((s) => s.profile_id === p.id && dayKey(s.starts_at) === k);
                    const away = leaveOn(allLeaves, p.id, k);
                    return (
                      <td key={k}>
                        {mine.map((s) => {
                          const r = reals.byShift.get(s.id);
                          const real = r && (
                            <>
                              <small className={`real ${r.tone}`} data-real={r.status}>{r.status === 'open' ? `Depuis ${fmtTime(r.entries[0].clock_in)}` : r.text}</small>
                              {r.note && <small className={`real ${r.tone}`}>{r.note}</small>}
                            </>
                          );
                          return editor ? (
                            <button type="button" key={s.id} className={`shift ${areaClass(s.area)}${s.source === 'sheet' ? ' from-sheet' : ''}`} onClick={() => setEditing({ shift: s })}
                              aria-label={`${p.first_name}, ${shiftLine(s)}${s.source === 'sheet' ? ', venu du fichier' : ''}${r ? `, ${realLabel(r)}${r.note ? `, ${r.note}` : ''}` : ''}`} data-source={s.source}>
                              {fmtTime(s.starts_at)}–{fmtTime(s.ends_at)}<small>{s.area || 'Poste non précisé'}</small>{real}
                            </button>
                          ) : (
                            <span key={s.id} className={`shift ${areaClass(s.area)}${s.source === 'sheet' ? ' from-sheet' : ''}`} data-source={s.source}>{fmtTime(s.starts_at)}–{fmtTime(s.ends_at)}<small>{s.area || 'Poste non précisé'}</small>{real}</span>
                          );
                        })}
                        {(reals.extra.get(`${p.id}|${k}`) ?? []).map((e) => (
                          <span key={e.id} className="shift real-only" data-extra={`${p.first_name} ${k}`}>
                            {fmtTime(e.clock_in)}–{e.clock_out ? fmtTime(e.clock_out) : '…'}<small>Pointé hors planning</small>
                          </span>
                        ))}
                        {away && <span className="off away" data-away={`${p.first_name} ${k}`}>{leaveTag(away)}</span>}
                        {mine.length === 0 && !reals.extra.has(`${p.id}|${k}`) && (away ? null : editor ? (
                          <button type="button" className="add" onClick={() => setEditing({ profileId: p.id, day: k })} aria-label={`Ajouter un service pour ${p.first_name} le ${fmtDateShort(d)}`}>+</button>
                        ) : <span className="off">Repos</span>)}
                        {mine.length > 0 && editor && !away && (
                          <button type="button" className="add more" onClick={() => setEditing({ profileId: p.id, day: k })} aria-label={`Ajouter un autre service pour ${p.first_name} le ${fmtDateShort(d)}`}>+</button>
                        )}
                      </td>
                    );
                  })}
                  {showTotals && <WeekTotal h={hoursOf.get(p.id)} name={p.first_name} week={weekKey} today={today} />}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {editor && hiddenCount > 0 && (
          <p className="note" data-testid="planning-hidden-note">{hiddenCount === 1 ? '1 personne est masquée' : `${hiddenCount} personnes sont masquées`} du planning. Touche « Qui afficher » pour changer.</p>
        )}
        {showTotals && (
          <p className="note" data-testid="planning-totals-note">Au bout de chaque ligne, d'abord la semaine : les heures prévues (pauses déduites) sur les heures à faire, c'est-à-dire le contrat moins les absences (formation, congés, fermeture). « Ajoute 2 h » : il manque des heures cette semaine ; « retire 1 h » : il y en a trop. Ensuite le cumul depuis le début du contrat, en fin de semaine si le planning est suivi : heures à récupérer ou à rattraper. Les jours passés comptent les heures pointées : un service pas pointé manque. Sous chaque service passé, les heures pointées : en vert à l'heure, en orange un retard ou un départ avant l'heure, en rouge pas pointé.</p>
        )}
        {editor && <p className="note">Touche une case vide pour ajouter un service, ou un service pour le modifier. Pour une coupure, touche le petit « + » sous le premier service, ou « Ajouter une coupure » en créant le service.</p>}
        {list.some((s) => s.source === 'sheet') && (
          <p className="note" data-testid="planning-sheet-note">Les services avec un trait à gauche viennent de l'onglet « Planning équipe » du tableau de bord : ils se mettent à jour tout seuls quand le fichier change. Chacun est prévenu quand son planning change.</p>
        )}
      </Section>

      <div className="cols">
        <div className="stack">
          {manager && (pendingLeaves.length > 0 || pendingSwaps.length > 0) && (
            <Section title="Demandes à traiter">
              <div className="list">
                {pendingLeaves.map((l) => leaveRow(l, editor))}
                {pendingSwaps.map((w) => swapRow(w, editor))}
              </div>
            </Section>
          )}

          <Section title="Mes demandes">
            <div className="list">
              {myLeaves.length === 0 && mySwaps.length === 0 && <p className="empty">Aucune demande en cours.</p>}
              {myLeaves.map((l) => leaveRow(l, false))}
              {mySwaps.map((w) => swapRow(w, false))}
            </div>
            <div className="acts">
              <button type="button" className="btn" onClick={() => setLeaveSheet(true)}>{editor ? 'Saisir une absence' : 'Demander un congé'}</button>
              <button type="button" className="btn" onClick={() => setSwapSheet(true)}>Céder un service</button>
              {!pin && <button type="button" className="btn" onClick={() => setArret(true)}><Icon name="doc" size={16} />Envoyer un arrêt de travail</button>}
            </div>
          </Section>
        </div>

        <div className="stack">
          <Section title="Absences de la semaine">
            <div className="list">
              {weekLeaves.length === 0 && <p className="empty">Personne n'est absent cette semaine.</p>}
              {weekLeaves.map((l) => leaveRow(l, false))}
            </div>
          </Section>

          {manager && (
            <Section title="Heures de la semaine">
              <div className="list" data-testid="planning-hours">
                {totals.map(({ p, ms }) => {
                  const cap = p.weekly_hours * 3_600_000;
                  const extra = p.contract === 'extra' || cap === 0;
                  const h = hoursOf.get(p.id);
                  const wk = h ? weekHint(h, weekKey, today) : null;
                  const line = h ? counterLine(h, weekKey, today) : '';
                  const todo = h ? todoLine(h) : '';
                  const goal = h && todo ? todoOf(h) * 60000 : cap;
                  const over = !extra && ms > goal + 15 * 60000;
                  return (
                    <div className="row" key={p.id} data-hours={p.first_name}>
                      <Avatar p={p} />
                      <div className="grow">
                        <span className="t">{fullName(p)}</span>
                        <span className="sub">{[p.job || (extra ? 'Extra' : ''), h && h.worked > 0 ? `pointé ${hm(h.worked)}` : ''].filter(Boolean).join(' · ')}</span>
                        {!extra && <div className={'bar' + (over ? ' over' : '')}><i style={{ width: `${goal > 0 ? Math.min(100, (ms / goal) * 100) : 100}%` }} /></div>}
                        {todo && <span className="sub">Semaine : {todo}.</span>}
                        {line && <span className="sub">{line}</span>}
                      </div>
                      <div style={{ textAlign: 'right' }}>
                        <span className="t num" style={{ display: 'block' }}>{fmtDur(ms)}</span>
                        <span className="sub">{extra ? 'Extra' : h && todo ? `sur ${hm(todoOf(h))} à faire` : `sur ${hours(p.weekly_hours)} h`}</span>
                        {wk && <span className={`pill ${wk.tone}`} data-week-hint style={{ display: 'block', marginTop: 4 }}>{wk.text}</span>}
                      </div>
                    </div>
                  );
                })}
              </div>
            </Section>
          )}
        </div>
      </div>

      {whoSheet && <WhoSheet team={active} onClose={closeWho} />}
      {editing && <ShiftSheet editing={editing} team={shown} sites={(sites.data ?? []).filter((s) => s.active)} leaves={allLeaves} onClose={closeEdit} />}
      {leaveSheet && <LeaveSheet me={me} team={active} onClose={closeLeave} />}
      {arret && <DocumentSheet profileId={me.id} category="arret" onClose={closeArret} />}
      {swapSheet && <SwapSheet me={me} team={active} onClose={closeSwap} />}
    </Layout>
  );
}

/* ---------- Ajouter ou modifier un service (gérant) ---------- */
function ShiftSheet({ editing, team, sites, leaves, onClose }: { editing: Exclude<Editing, null>; team: Profile[]; sites: Site[]; leaves: LeaveRequest[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const old = 'shift' in editing ? editing.shift : null;
  const [who, setWho] = useState(old?.profile_id ?? ('profileId' in editing ? editing.profileId : ''));
  const [day, setDay] = useState(old ? dayKey(old.starts_at) : 'day' in editing ? editing.day : dayKey(new Date()));
  const [start, setStart] = useState(old ? timeInput(old.starts_at) : '18:00');
  const [end, setEnd] = useState(old ? timeInput(old.ends_at) : '00:00');
  const [area, setArea] = useState(old?.area ?? '');
  const [site, setSite] = useState(old?.site_id ?? sites[0]?.id ?? '');
  const [note, setNote] = useState(old?.note ?? '');
  // Coupure : un second service le même jour (même personne, poste, lieu et note).
  const [split, setSplit] = useState(false);
  const [start2, setStart2] = useState('18:30');
  const [end2, setEnd2] = useState('23:00');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [confirm, setConfirm] = useState(false);
  const away = who && day ? onLeave(leaves, who, day) : false;

  async function save(e: FormEvent) {
    e.preventDefault();
    if (!who) return setErr('Choisis la personne.');
    if (!day || !start || !end) return setErr('Indique le jour et les heures.');
    const row = { profile_id: who, site_id: site || null, area, note, ...shiftRange(day, start, end) };
    const rows = [row];
    if (!old && split) {
      if (!start2 || !end2) return setErr('Indique les heures de la reprise.');
      const second = { ...row, ...shiftRange(day, start2, end2) };
      if (second.starts_at < row.ends_at) return setErr('La reprise doit commencer après la fin du premier service. Vérifie les heures.');
      rows.push(second);
    }
    setBusy(true);
    setErr('');
    const { error } = old ? await supabase.from('shifts').update(row).eq('id', old.id) : await supabase.from('shifts').insert(rows);
    setBusy(false);
    if (error) return setErr(/shifts_length/.test(error.message) ? "Un service ne peut pas dépasser 16 heures. Vérifie les heures." : frError(error));
    await refresh('shifts');
    toast(old ? 'Service modifié' : rows.length > 1 ? 'Coupure ajoutée : 2 services' : 'Service ajouté');
    onClose();
  }

  function addSplit() {
    // Sans heure choisie, on propose une coupure classique : midi puis soir.
    if (start === '18:00' && end === '00:00') {
      setStart('10:00');
      setEnd('14:30');
    }
    setSplit(true);
  }

  async function remove() {
    if (!old) return;
    setBusy(true);
    const { error } = await supabase.from('shifts').delete().eq('id', old.id);
    setBusy(false);
    if (error) return setErr(frError(error));
    await refresh('shifts', 'swaps');
    toast('Service supprimé');
    onClose();
  }

  return (
    <Sheet title={old ? 'Modifier le service' : 'Ajouter un service'} onClose={onClose}>
      <form className="form" onSubmit={save}>
        <Field label="Personne">
          <select className="in" id="shift-who" value={who} onChange={(e) => setWho(e.target.value)} required>
            <option value="">Choisir</option>
            {team.map((p) => (<option key={p.id} value={p.id}>{fullName(p)}</option>))}
          </select>
        </Field>
        <Field label="Jour">
          <input className="in" id="shift-day" type="date" value={day} onChange={(e) => setDay(e.target.value)} required />
        </Field>
        <div className="two">
          <Field label="Début">
            <input className="in" id="shift-start" type="time" value={start} onChange={(e) => setStart(e.target.value)} required />
          </Field>
          <Field label="Fin" hint="Une fin après minuit compte pour le lendemain.">
            <input className="in" id="shift-end" type="time" value={end} onChange={(e) => setEnd(e.target.value)} required />
          </Field>
        </div>
        {!old && (split ? (
          <fieldset className="split" data-testid="shift-split">
            <legend>Coupure : reprise le même jour</legend>
            <div className="two">
              <Field label="Reprise">
                <input className="in" id="shift-start2" type="time" value={start2} onChange={(e) => setStart2(e.target.value)} required />
              </Field>
              <Field label="Fin">
                <input className="in" id="shift-end2" type="time" value={end2} onChange={(e) => setEnd2(e.target.value)} required />
              </Field>
            </div>
            <button type="button" className="btn sm" onClick={() => setSplit(false)}>Retirer la coupure</button>
          </fieldset>
        ) : (
          <button type="button" className="btn sm" onClick={addSplit}><Icon name="plus" size={16} />Ajouter une coupure</button>
        ))}
        <Field label="Poste">
          <input className="in" id="shift-area" list="shift-areas" value={area} onChange={(e) => setArea(e.target.value)} placeholder="Salle, Bar, Cuisine…" maxLength={40} />
          <datalist id="shift-areas">{AREAS.map((a) => (<option key={a} value={a} />))}</datalist>
        </Field>
        {sites.length > 1 && (
          <Field label="Lieu">
            <select className="in" id="shift-site" value={site} onChange={(e) => setSite(e.target.value)}>
              {sites.map((s) => (<option key={s.id} value={s.id}>{s.name}</option>))}
            </select>
          </Field>
        )}
        <Field label="Note">
          <input className="in" id="shift-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={120} placeholder="Facultatif" />
        </Field>
        {old?.source === 'sheet' && (
          <p className="note" data-testid="shift-from-sheet">
            Ce service vient de l'onglet « Planning équipe » du tableau de bord. Le poste et la note suivent le fichier.
            Si tu changes ici l'horaire ou la personne, ou si tu le supprimes, l'appli garde ta version : le fichier ne le remettra pas tant que sa ligne ne change pas.
          </p>
        )}
        {away && <p className="err">Cette personne a une absence acceptée ce jour-là.</p>}
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : 'Enregistrer'}</button>
        {old && (confirm ? (
          <div className="acts">
            <button type="button" className="btn" onClick={() => setConfirm(false)}>Garder</button>
            <button type="button" className="btn no" disabled={busy} onClick={() => void remove()}>Supprimer définitivement</button>
          </div>
        ) : (
          <button type="button" className="btn no block" onClick={() => setConfirm(true)}>Supprimer ce service</button>
        ))}
      </form>
    </Sheet>
  );
}

/* ---------- Demander un congé, ou saisir une absence (gérant) ---------- */
function LeaveSheet({ me, team, onClose }: { me: Profile; team: Profile[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const can = useCan();
  const editor = can('planning');
  const [who, setWho] = useState(me.id);
  const [kind, setKind] = useState<LeaveRequest['kind']>('conge');
  const [reason, setReason] = useState<LeaveReason>('conges_payes');
  const [part, setPart] = useState<LeavePart>('full');
  const reasons = ABSENCE_REASONS.filter((r) => editor || r.ask);
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');
  const [note, setNote] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);

  async function save(e: FormEvent) {
    e.preventDefault();
    const end = to || from;
    if (!from) return setErr('Indique la date de début.');
    if (end < from) return setErr('La fin est avant le début.');
    setBusy(true);
    setErr('');
    const single = end === from;
    const row = { profile_id: who, kind, reason: kind === 'conge' ? reason : 'autre', part: single ? part : 'full', start_date: from, end_date: end, note: note.trim() };
    // Le gérant enregistre directement une absence acceptée ; les autres font une demande.
    const payload: Record<string, unknown> = editor ? { ...row, status: 'approved', decided_by: me.id, decided_at: new Date().toISOString() } : row;
    const { error } = await supabase.from('leave_requests').insert(payload);
    setBusy(false);
    if (error) return setErr(/leave_requests_length/.test(error.message) ? 'Trois mois au maximum par demande.' : frError(error));
    await refresh('leaves');
    toast(editor ? 'Absence enregistrée' : 'Demande envoyée au gérant');
    onClose();
  }

  return (
    <Sheet title={editor ? 'Saisir une absence' : 'Demander un congé'} onClose={onClose}>
      <form className="form" onSubmit={save}>
        {editor && (
          <Field label="Personne">
            <select className="in" id="leave-who" value={who} onChange={(e) => setWho(e.target.value)}>
              {team.map((p) => (<option key={p.id} value={p.id}>{fullName(p)}</option>))}
            </select>
          </Field>
        )}
        <Field label="Type">
          <select className="in" id="leave-kind" value={kind} onChange={(e) => setKind(e.target.value as LeaveRequest['kind'])}>
            <option value="conge">Absence ou congé</option>
            <option value="indisponibilite">Indisponibilité (je ne peux pas travailler)</option>
          </select>
        </Field>
        {kind === 'conge' && (
          <Field label="Motif" hint={editor ? undefined : "Malade ? Envoie plutôt ton arrêt de travail : il sera noté tout seul."}>
            <select className="in" id="leave-reason" value={reason} onChange={(e) => setReason(e.target.value as LeaveReason)}>
              {reasons.map((r) => (<option key={r.key} value={r.key}>{r.label}</option>))}
            </select>
          </Field>
        )}
        <div className="two">
          <Field label="Du">
            <input className="in" id="leave-from" type="date" value={from} onChange={(e) => setFrom(e.target.value)} required />
          </Field>
          <Field label="Au" hint="Vide pour une seule journée.">
            <input className="in" id="leave-to" type="date" value={to} min={from || undefined} onChange={(e) => setTo(e.target.value)} />
          </Field>
        </div>
        {(!to || to === from) && (
          <Field label="Durée">
            <select className="in" id="leave-part" value={part} onChange={(e) => setPart(e.target.value as LeavePart)}>
              <option value="full">Toute la journée</option>
              <option value="am">Le matin</option>
              <option value="pm">L'après-midi</option>
            </select>
          </Field>
        )}
        <Field label="Note">
          <input className="in" id="leave-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={120} placeholder="Facultatif" />
        </Field>
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : editor ? 'Enregistrer' : 'Envoyer la demande'}</button>
      </form>
    </Sheet>
  );
}

/* ---------- Céder un de ses services à un collègue ---------- */
function SwapSheet({ me, team, onClose }: { me: Profile; team: Profile[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const range = useMemo(() => ({ from: new Date(), to: addDays(new Date(), 60) }), []);
  const mine = useShifts(range.from, range.to, me.id);
  const [shift, setShift] = useState('');
  const [to, setTo] = useState('');
  const [note, setNote] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);

  async function save(e: FormEvent) {
    e.preventDefault();
    if (!shift || !to) return setErr('Choisis le service et le collègue.');
    setBusy(true);
    setErr('');
    const { error } = await supabase.rpc('request_swap', { p_shift: shift, p_to: to, p_note: note });
    setBusy(false);
    if (error) return setErr(frError(error));
    await refresh('swaps');
    toast('Demande envoyée au gérant');
    onClose();
  }

  return (
    <Sheet title="Céder un service" onClose={onClose}>
      {mine.isLoading ? <Loading /> : (mine.data ?? []).length === 0 ? (
        <p className="empty">Tu n'as aucun service à venir dans le planning.</p>
      ) : (
        <form className="form" onSubmit={save}>
          <Field label="Mon service">
            <select className="in" id="swap-shift" value={shift} onChange={(e) => setShift(e.target.value)} required>
              <option value="">Choisir</option>
              {(mine.data ?? []).map((s) => (<option key={s.id} value={s.id}>{shiftLine(s)}</option>))}
            </select>
          </Field>
          <Field label="Collègue qui le reprend" hint="Mets-toi d'accord avec cette personne avant d'envoyer.">
            <select className="in" id="swap-to" value={to} onChange={(e) => setTo(e.target.value)} required>
              <option value="">Choisir</option>
              {team.filter((p) => p.id !== me.id).map((p) => (<option key={p.id} value={p.id}>{fullName(p)}</option>))}
            </select>
          </Field>
          <Field label="Note">
            <input className="in" id="swap-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={120} placeholder="Facultatif" />
          </Field>
          {err && <p className="err" role="alert">{err}</p>}
          <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : 'Envoyer la demande'}</button>
          <p className="note">Le service ne change de main qu'après l'accord du gérant.</p>
        </form>
      )}
    </Sheet>
  );
}

/** Qui apparaît sur le planning : une case par personne, enregistrée tout de suite. */
function WhoSheet({ team, onClose }: { team: Profile[]; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const [busy, setBusy] = useState('');
  // La case change tout de suite ; elle revient en arrière si la base refuse.
  const [local, setLocal] = useState<Record<string, boolean>>({});
  async function toggle(p: Profile, show: boolean) {
    setBusy(p.id);
    setLocal((l) => ({ ...l, [p.id]: show }));
    const { error } = await supabase.rpc('set_on_planning', { p_id: p.id, p_show: show });
    if (!error) await refresh('team');
    setBusy('');
    if (error) {
      setLocal((l) => ({ ...l, [p.id]: !show }));
      return toast(frError(error), 'bad');
    }
    toast(show ? `${p.first_name} : de nouveau sur le planning` : `${p.first_name} : retiré du planning`);
  }
  return (
    <Sheet title="Qui afficher sur le planning" onClose={onClose}>
      <p className="note">Décoche une personne pour la retirer du planning de toute l'équipe. Ses services restent : elle les voit sur son écran Aujourd'hui et reçoit toujours les e-mails quand son planning change.</p>
      <div className="list">
        {team.map((p) => {
          const on = local[p.id] ?? p.on_planning !== false;
          return (
            <label className="row" key={p.id} style={{ gap: 10 }}>
              <input type="checkbox" checked={on} disabled={busy !== ''} onChange={(e) => void toggle(p, e.target.checked)}
                style={{ width: 22, height: 22, flex: 'none' }} data-who={p.first_name} aria-label={`Afficher ${fullName(p)} sur le planning`} />
              <Avatar p={p} />
              <div className="grow">
                <span className="t">{fullName(p)}</span>
                <span className="sub">{busy === p.id ? 'Enregistrement…' : on ? (p.job || 'Sur le planning') : 'Masqué du planning'}</span>
              </div>
            </label>
          );
        })}
      </div>
    </Sheet>
  );
}

/* ---------- Le bout de la ligne : la semaine en heures à faire, puis le cumul depuis le début du contrat (0047, 0049) ---------- */
function WeekTotal({ h, name, week, today }: { h: PersonWeek | undefined; name: string; week: string; today: string }) {
  if (!h) return <td className="tot" />;
  const wk = weekHint(h, week, today);
  const ce = counterEnd(h);
  const todo = h.tracked && h.started ? todoOf(h) : null;
  const label = [`${name} : ${hm(h.planned)} prévues`, todo !== null ? `sur ${hm(todo)} à faire` : h.tracked ? `sur ${hm(h.expected)}` : '',
    wk?.text ?? '', h.worked > 0 ? `${hm(h.worked)} pointées` : '',
    ce?.value ? `cumul depuis le début du contrat en fin de semaine ${ce.value}, ${ce.hint}` : ce?.hint ?? ''].filter(Boolean).join(', ');
  return (
    <td className="tot" data-week-total={name} aria-label={label}>
      <span className="t num">{hm(h.planned)}{todo !== null ? <small> / {hm(todo)} à faire</small> : h.tracked && <small> / {hm(h.expected)}</small>}</span>
      {wk && <small className={`hint wk ${wk.tone}`} data-week-hint>{wk.text}</small>}
      {h.worked > 0 && <small className="hint num">pointé {hm(h.worked)}</small>}
      {ce?.value && <span className={`pill ${ce.tone}`} data-counter={ce.value}>{ce.value}</span>}
      {ce && <small className="hint" data-counter-hint>{ce.hint}</small>}
      {!h.tracked && <small className="hint">{h.contract === 'extra' ? 'extra' : 'sans compteur'}</small>}
    </td>
  );
}
