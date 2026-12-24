import { useState, type FormEvent } from 'react';
import { Icon } from './Icon';
import { Chips, Field, Loading, Section, Sheet, Spinner, useToast } from './ui';
import { useHourBank, useHourBankTeam, useRefresh } from '../lib/data';
import { ADJUST_KIND, balanceText, gapText, hm, parseHours, weekProgress, type AdjustKind, type HourBank, type HourCurrent, type HourWeek } from '../lib/hourBank';
import { frError, supabase } from '../lib/supabase';
import { fromDayKey } from '../lib/time';

const longDate = (d: string) => fromDayKey(d).toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long' });
const weekOf = (d: string) => `Semaine du ${fromDayKey(d).toLocaleDateString('fr-FR', { day: 'numeric', month: 'long' })}`;
const missing = (e: unknown) => /function|schema cache|does not exist/i.test(String((e as Error)?.message ?? e));
const hours = (n: number) => `${String(n).replace('.', ',')} h`;

/** « 30 h pointées + 7 h d'absence sur 35 h ». */
function detail(w: HourWeek | HourCurrent) {
  return `${hm(w.worked)} pointées${w.credit ? ` + ${hm(w.credit)} d'absence` : ''} sur ${hm(w.expected)}`;
}

function Balance({ b }: { b: HourBank }) {
  const t = balanceText(b.balance);
  return <span className={`pill ${t.tone}`} data-balance={b.balance}>{t.text}</span>;
}

function CurrentWeek({ c }: { c: HourCurrent }) {
  const p = weekProgress(c);
  return (
    <div className="row" data-week="current">
      <span className="grow">
        <span className="t">Cette semaine</span>
        <span className="sub">{detail(c)} · {c.left > 0 ? `reste ${hm(c.left)}` : 'contrat fait'}</span>
        <div className={`bar${p.pct >= 100 ? ' full' : ''}`}><i style={{ width: `${p.pct}%` }} /></div>
      </span>
    </div>
  );
}

function Weeks({ weeks, max }: { weeks: HourWeek[]; max: number }) {
  return (
    <>
      {weeks.slice(0, max).map((w) => (
        <div className="row" key={w.week} data-week={w.week}>
          <span className="grow"><span className="t">{weekOf(w.week)}</span><span className="sub">{detail(w)}</span></span>
          <span className="end num"><span className={`pill${w.gap >= 15 ? ' warn' : w.gap <= -15 ? ' bad' : ''}`}>{gapText(w.gap)}</span></span>
        </div>
      ))}
    </>
  );
}

/* ---------- Mon compteur (toute l'équipe, code PIN compris) ---------- */
export function MyHourBank() {
  const bank = useHourBank(null);
  const [all, setAll] = useState(false);
  if (bank.isLoading) return <Section title="Mon compteur d'heures"><Loading /></Section>;
  // Avant la mise à jour 0045 de la base, rien à montrer à l'équipe.
  if (bank.error) return missing(bank.error) ? null : <Section title="Mon compteur d'heures"><p className="empty err">{frError(bank.error)}</p></Section>;
  const b = bank.data;
  if (!b || !b.tracked) return null;
  const weeks = b.weeks ?? [];
  const adjs = b.adjustments ?? [];
  return (
    <Section title="Mon compteur d'heures">
      <div className="list" data-testid="my-hour-bank">
        <div className="row">
          <span className="grow">
            <span className="t">Mon solde</span>
            <span className="sub">{b.started && b.start_on ? `Depuis le ${longDate(b.start_on)}` : 'Pas encore commencé'} · contrat de {hours(b.weekly_hours)} sur {b.work_days} jours</span>
          </span>
          <span className="end"><Balance b={b} /></span>
        </div>
        {!b.started && b.start_on && <p className="empty">Le compteur démarre le {longDate(b.start_on)}.</p>}
        {b.current && <CurrentWeek c={b.current} />}
        <Weeks weeks={weeks} max={all ? weeks.length : 4} />
        {adjs.map((a) => (
          <div className="row" key={a.id} data-adjust={a.kind}>
            <span className="grow"><span className="t">{ADJUST_KIND[a.kind]}</span><span className="sub">{a.note || longDate(a.day)}</span></span>
            <span className="end num">{gapText(a.minutes)}</span>
          </div>
        ))}
      </div>
      {weeks.length > 4 && <button type="button" className="link" style={{ alignSelf: 'flex-start' }} onClick={() => setAll(!all)}>{all ? 'Moins de semaines' : 'Toutes les semaines'}</button>}
      <p className="note">Chaque semaine, du lundi au dimanche : tes heures pointées (pauses déduites) et tes absences acceptées (formation et école comprises) sont comparées à ton contrat, et ton solde les additionne depuis le début de ton contrat. Un service que tu n'as pas pointé manque à ton compteur. Une journée d'absence compte pour {hm((b.weekly_hours * 60) / Math.max(1, b.work_days))} ; la récupération ne compte pas, elle utilise tes heures à récupérer. Un pointage oublié ? Demande au gérant de le corriger.</p>
    </Section>
  );
}

/* ---------- Le compteur de l'équipe (accès « Pointages ») ---------- */
export function TeamHourBank() {
  const team = useHourBankTeam(true);
  const [person, setPerson] = useState<HourBank | null>(null);
  const [settings, setSettings] = useState(false);
  const t = team.data;
  return (
    <Section title="Compteur d'heures" right={t && <button type="button" className="link" id="bank-settings" onClick={() => setSettings(true)}>Réglages</button>}>
      {team.isLoading ? <Loading /> : team.error ? (
        <div className="list"><p className="empty err">{missing(team.error) ? "Le compteur d'heures attend la mise à jour 0045 de la base : le gérant doit l'exécuter dans Supabase." : frError(team.error)}</p></div>
      ) : t && (
        <>
          <div className="list" data-testid="team-hour-bank">
            {t.people.length === 0 && <p className="empty">Personne sous contrat à suivre.</p>}
            {t.people.map((p) => (
              <div className="row" key={p.profile_id} data-bank={p.first_name}>
                <span className="grow">
                  <span className="t">{p.first_name} {p.last_name}</span>
                  <span className="sub">{p.current ? `Cette semaine : ${hm(weekProgress(p.current).done)} sur ${hm(p.current.expected)}` : p.started ? `${hours(p.weekly_hours)} par semaine` : `Démarre le ${longDate(p.start_on ?? t.start_on)}`}</span>
                </span>
                <span className="end">
                  <Balance b={p} />
                  <button type="button" className="btn sm" aria-label={`Compteur de ${p.first_name}`} onClick={() => setPerson(p)}>Détail<Icon name="chev" size={16} /></button>
                </span>
              </div>
            ))}
          </div>
          <p className="note">
            Chacun part du début de son contrat (fiche dans Équipe), jamais avant le {longDate(t.start_on)}. Positif : heures à récupérer ; négatif : heures à rattraper.
            {t.untracked.length > 0 && ` Sans compteur (extra ou 0 h) : ${t.untracked.join(', ')}.`}
          </p>
        </>
      )}
      {person && <PersonSheet first={person} onClose={() => setPerson(null)} />}
      {settings && t && <SettingsSheet onClose={() => setSettings(false)} />}
    </Section>
  );
}

/* Le détail d'une personne : ses semaines, ses ajustements, et en ajouter un. */
function PersonSheet({ first, onClose }: { first: HourBank; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const bank = useHourBank(first.profile_id);
  const b = bank.data ?? first;
  const [kind, setKind] = useState<AdjustKind>('depart');
  const [sign, setSign] = useState<'plus' | 'moins'>('plus');
  const [amount, setAmount] = useState('');
  const [note, setNote] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState('');

  async function add(e: FormEvent) {
    e.preventDefault();
    const m = parseHours(amount);
    if (!m) return setErr('Indique un nombre d\'heures : 3, 3,5 ou 3h30.');
    if (kind === 'correction' && !note.trim()) return setErr('Explique la correction en quelques mots.');
    const minutes = kind === 'paiement' || sign === 'moins' ? -m : m;
    setBusy('add');
    setErr('');
    const { error } = await supabase.rpc('hours_adjust', { p_profile: b.profile_id, p_minutes: minutes, p_kind: kind, p_note: note.trim(), p_day: null });
    setBusy('');
    if (error) return setErr(frError(error));
    setAmount('');
    setNote('');
    await refresh('entries');
    toast('Compteur mis à jour');
  }

  async function remove(id: string) {
    setBusy(id);
    const { error } = await supabase.rpc('hours_adjust_delete', { p_id: id });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    await refresh('entries');
    toast('Ajustement retiré');
  }

  return (
    <Sheet title={`Compteur de ${b.first_name}`} onClose={onClose}>
      <div className="list" data-testid="person-hour-bank">
        <div className="row">
          <span className="grow">
            <span className="t">Solde</span>
            <span className="sub">{b.start_on ? `Depuis le ${longDate(b.start_on)}` : ''} · {hours(b.weekly_hours)} sur {b.work_days} jours{b.adjust_total ? ` · dont ajustements ${gapText(b.adjust_total)}` : ''}</span>
          </span>
          <span className="end"><Balance b={b} /></span>
        </div>
        {b.current && <CurrentWeek c={b.current} />}
        {bank.isLoading ? <Loading /> : <Weeks weeks={b.weeks ?? []} max={26} />}
      </div>
      {(b.adjustments ?? []).length > 0 && (
        <div className="list">
          {(b.adjustments ?? []).map((a) => (
            <div className="row" key={a.id} data-adjust={a.kind}>
              <span className="grow">
                <span className="t">{ADJUST_KIND[a.kind]} · {gapText(a.minutes)}</span>
                <span className="sub">{[a.note, longDate(a.day), a.by_name].filter(Boolean).join(' · ')}</span>
              </span>
              <button type="button" className="btn sm no" aria-label={`Retirer : ${ADJUST_KIND[a.kind]}`} disabled={!!busy} onClick={() => void remove(a.id)}>
                {busy === a.id ? <Spinner /> : <Icon name="x" size={16} />}
              </button>
            </div>
          ))}
        </div>
      )}
      <form className="form" onSubmit={add}>
        <p className="lead">Ajouter un ajustement</p>
        <Chips value={kind} options={[['depart', ADJUST_KIND.depart], ['paiement', ADJUST_KIND.paiement], ['correction', ADJUST_KIND.correction]]} onChange={setKind} label="Sorte d'ajustement" />
        {kind !== 'paiement' && (
          <Chips value={sign} options={[['plus', 'À récupérer'], ['moins', 'À rattraper']]} onChange={setSign} label="Sens" />
        )}
        <div className="two">
          <Field label={kind === 'paiement' ? 'Heures payées' : 'Heures'} hint="3, 3,5 ou 3h30">
            <input className="in num" id="adj-hours" inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} />
          </Field>
          <Field label={kind === 'correction' ? 'Pourquoi (obligatoire)' : 'Note'}>
            <input className="in" id="adj-note" value={note} maxLength={200} onChange={(e) => setNote(e.target.value)}
              placeholder={kind === 'depart' ? 'Solde au départ' : kind === 'paiement' ? 'Payées sur décembre' : ''} />
          </Field>
        </div>
        <p className="note">{kind === 'depart' ? 'Les heures que la personne avait déjà à récupérer (ou à rattraper) au départ du compteur.'
          : kind === 'paiement' ? 'Des heures supplémentaires payées sur le bulletin : elles sortent du compteur.'
          : 'Un oubli ou une erreur que les pointages ne montrent pas.'}</p>
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={!!busy}>{busy === 'add' ? <Spinner /> : 'Ajouter au compteur'}</button>
      </form>
    </Sheet>
  );
}

/* Le départ du compteur et les jours où la Nuba est fermée. */
function SettingsSheet({ onClose }: { onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const team = useHourBankTeam(true);
  const t = team.data;
  const [start, setStart] = useState(t?.start_on ?? '');
  const [day, setDay] = useState('');
  const [note, setNote] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState('');

  async function run(key: string, op: () => PromiseLike<{ error: { message: string } | null }>, done: string) {
    setBusy(key);
    setErr('');
    const { error } = await op();
    setBusy('');
    if (error) return setErr(frError(error));
    await refresh('entries');
    toast(done);
  }

  return (
    <Sheet title="Réglages du compteur" onClose={onClose}>
      <div className="form">
        <Field label="Départ du compteur" hint="Aucun compteur ne part avant ce jour. Après, chacun part du début de son contrat (sa fiche dans Équipe), sinon de son arrivée dans l'appli.">
          <input className="in" type="date" id="bank-start" value={start} onChange={(e) => setStart(e.target.value)} />
        </Field>
        <button type="button" className="btn" disabled={!!busy || !start || start === t?.start_on}
          onClick={() => void run('start', () => supabase.rpc('hours_bank_start', { p_start: start }), 'Départ enregistré')}>
          {busy === 'start' ? <Spinner /> : 'Enregistrer le départ'}
        </button>
        <div className="field">
          <span>Jours où la Nuba est fermée</span>
          <small>Vacances, travaux… Ces jours comptent pour tout le monde comme une journée d'absence. Le lundi ne compte jamais.</small>
          <div className="list">
            {(t?.closed_days ?? []).length === 0 && <p className="empty">Aucun jour de fermeture noté.</p>}
            {(t?.closed_days ?? []).map((c) => (
              <div className="row" key={c.day} data-closed-day={c.day}>
                <span className="grow"><span className="t">{longDate(c.day)}</span>{c.note && <span className="sub">{c.note}</span>}</span>
                <button type="button" className="btn sm no" aria-label={`Rouvrir le ${longDate(c.day)}`} disabled={!!busy}
                  onClick={() => void run(c.day, () => supabase.rpc('hours_closed_day', { p_day: c.day, p_closed: false, p_note: '' }), 'Jour rouvert')}>
                  {busy === c.day ? <Spinner /> : <Icon name="x" size={16} />}
                </button>
              </div>
            ))}
          </div>
        </div>
        <div className="two">
          <Field label="Jour fermé"><input className="in" type="date" id="closed-day" value={day} onChange={(e) => setDay(e.target.value)} /></Field>
          <Field label="Note"><input className="in" id="closed-note" value={note} maxLength={120} onChange={(e) => setNote(e.target.value)} placeholder="Vacances de Noël" /></Field>
        </div>
        <button type="button" className="btn" disabled={!!busy || !day}
          onClick={() => void run('day', async () => {
            const r = await supabase.rpc('hours_closed_day', { p_day: day, p_closed: true, p_note: note.trim() });
            if (!r.error) { setDay(''); setNote(''); }
            return r;
          }, 'Jour de fermeture noté')}>
          {busy === 'day' ? <Spinner /> : <><Icon name="plus" />Ajouter ce jour</>}
        </button>
        {err && <p className="err" role="alert">{err}</p>}
      </div>
    </Sheet>
  );
}
