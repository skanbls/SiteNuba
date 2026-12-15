import { useEffect, useMemo, useState, type FormEvent } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Field, Spinner } from '../components/ui';
import { appUrl, supabase } from '../lib/supabase';
import { addDays, dayKey, fromDayKey } from '../lib/time';
import { CLOSURE_PART, type BookingClosure, type BookingInfo } from '../lib/types';
import { BrandHead } from '../components/Logo';

/* Pages publiques, pour les clients : on les vouvoie, contrairement au reste de l'appli. */

const longDay = (k: string) => fromDayKey(k).toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long' });
const isoWeekday = (k: string) => ((fromDayKey(k).getDay() + 6) % 7) + 1;
const people = (n: number) => `${n} personne${n > 1 ? 's' : ''}`;
const unreachable = 'Connexion impossible pour le moment. Réessayez dans un instant, ou appelez-nous.';
/** Un jour fermé à la réservation en ligne, dit au client : « Le soir, la réservation en ligne est fermée ce jour-là. Soirée privée. » */
const closedText = (c: BookingClosure) =>
  (c.part === 'jour' ? 'La réservation en ligne est fermée ce jour-là.' : `${CLOSURE_PART[c.part].replace(/^./, (x) => x.toUpperCase())}, la réservation en ligne est fermée ce jour-là.`)
  + (c.note ? ` ${c.note}` : '');

const BOOK_ERROR: Record<string, string> = {
  slot: "Ce créneau vient d'être pris ou n'est plus disponible. Choisissez-en un autre.",
  contact: 'Indiquez votre nom et un numéro de téléphone valide.',
  party: 'Pour un groupe de cette taille, appelez-nous.',
  too_many: 'Trop de demandes en même temps. Réessayez dans quelques minutes, ou appelez-nous.',
  too_many_phone: 'Vous avez déjà plusieurs réservations à venir avec ce numéro. Appelez-nous pour en ajouter une.',
  disabled: "La réservation en ligne est fermée pour l'instant. Appelez-nous.",
};

function Phone({ phone }: { phone: string }) {
  return phone ? <a className="link" href={`tel:${phone.replace(/\s/g, '')}`}>{phone}</a> : <span>par téléphone</span>;
}

/** Réserver une table : page publique, ouverte par un lien ou intégrée dans le site web. */
export default function Booking() {
  const [info, setInfo] = useState<BookingInfo | null>(null);
  const [loadErr, setLoadErr] = useState('');
  const [party, setParty] = useState(2);
  const [big, setBig] = useState(false);
  const [day, setDay] = useState('');
  const [slots, setSlots] = useState<string[] | null>(null);
  const [slot, setSlot] = useState('');
  const [name, setName] = useState('');
  const [phone, setPhone] = useState('');
  const [email, setEmail] = useState('');
  const [note, setNote] = useState('');
  const [trap, setTrap] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<{ id: string; code: string; emailed: boolean; pending: boolean } | null>(null);

  useEffect(() => {
    document.title = 'Réserver une table · La Nuba';
    void supabase.rpc('booking_info').then(({ data, error }) => {
      if (error || !data) return setLoadErr(unreachable);
      setInfo(data as BookingInfo);
    });
  }, []);

  // Les quatorze prochains jours ; les jours de fermeture sont affichés mais inactifs.
  const days = useMemo(() => (info ? Array.from({ length: 14 }, (_, i) => dayKey(addDays(fromDayKey(info.today), i))) : []), [info]);
  const closure = (k: string) => info?.closed?.find((c) => c.day === k);
  const weekdayOpen = (k: string) => !!info && info.open_weekdays.includes(isoWeekday(k));
  const isOpen = (k: string) => weekdayOpen(k) && closure(k)?.part !== 'jour';

  useEffect(() => {
    if (!day || big) return;
    let alive = true;
    setSlots(null);
    setSlot('');
    void supabase.rpc('booking_slots', { p_day: day, p_party: party }).then(({ data, error }) => {
      if (!alive) return;
      if (error) setErr(unreachable);
      else setSlots((data as string[] | null) ?? []);
    });
    return () => {
      alive = false;
    };
  }, [day, party, big]);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!day || !slot) return setErr("Choisissez un jour et une heure.");
    setBusy(true);
    setErr('');
    const { data, error } = await supabase.rpc('book_table', { p_day: day, p_slot: slot, p_party: party, p_name: name, p_phone: phone, p_email: email, p_note: note, p_trap: trap });
    setBusy(false);
    if (error) return setErr(unreachable);
    const r = data as { ok: boolean; id?: string; code?: string; emailed?: boolean; status?: string; error?: string };
    if (r.ok && r.id && r.code) return setDone({ id: r.id, code: r.code, emailed: !!r.emailed, pending: r.status === 'pending' });
    setErr(BOOK_ERROR[r.error ?? ''] ?? 'La réservation n\'a pas pu être enregistrée.');
    if (r.error === 'slot') {
      setSlot('');
      const again = await supabase.rpc('booking_slots', { p_day: day, p_party: party });
      setSlots((again.data as string[] | null) ?? []);
    }
  }

  if (loadErr) return <div className="full"><div className="card wide"><BrandHead /><h1 className="vh">La Nuba</h1><p className="err" role="alert">{loadErr}</p></div></div>;
  const review = !!info && info.review_from != null && party >= info.review_from;
  if (!info) return <div className="full"><Spinner /></div>;

  if (done) {
    const link = `${appUrl()}#/reservation?r=${done.id}&c=${done.code}`;
    return (
      <div className="full">
        <div className="card wide">
          <BrandHead />
          <div>
            <h1>{done.pending ? 'Demande envoyée' : "C'est réservé"}</h1>
            <p className="sub">{done.pending ? "L'équipe vous répond très vite." : 'La Nuba vous attend.'}</p>
          </div>
          <div className="list">
            <div className="row"><div className="grow"><span className="sub">Quand</span><span className="t">{longDay(day)} à {slot.replace(':', ' h ')}</span></div></div>
            <div className="row"><div className="grow"><span className="sub">Pour</span><span className="t">{people(party)}, au nom de {name.trim()}</span></div></div>
          </div>
          {done.pending ? (
            <p>Pour un groupe, l'équipe confirme chaque réservation. Votre table vous est gardée en attendant {done.emailed ? 'et vous recevez sa réponse par e-mail.' : ': suivez sa réponse avec ce lien.'}</p>
          ) : <p>Un empêchement ? Annulez en un geste avec ce lien, à garder précieusement :</p>}
          <a className="btn" href={link}>{done.pending ? 'Suivre ma demande' : 'Voir ou annuler ma réservation'}</a>
          <p className="note">{done.emailed ? (done.pending ? 'Un e-mail part à votre adresse, avec ce lien.' : 'Une confirmation part à votre adresse e-mail, avec ce lien.') : 'Faites une capture d\'écran de cette page ou enregistrez le lien.'} Pour toute question, joignez-nous <Phone phone={info.phone} />.</p>
        </div>
      </div>
    );
  }

  return (
    <div className="full">
      <form className="card wide" onSubmit={submit}>
        <BrandHead />
        <div>
          <h1>Réserver une table</h1>
          <p className="sub">La Nuba, Toulouse{info.notice ? ` · ${info.notice}` : ''}</p>
        </div>

        {!info.online_enabled ? (
          <p>La réservation en ligne est fermée pour l'instant. Pour réserver, joignez-nous <Phone phone={info.phone} />.</p>
        ) : (
          <>
            <section className="sec">
              <span className="t">Combien serez-vous ?</span>
              <div className="chips" role="group" aria-label="Nombre de personnes" style={{ flexWrap: 'wrap', overflow: 'visible' }}>
                {Array.from({ length: info.max_party_online }, (_, i) => i + 1).map((n) => (
                  <button type="button" key={n} className="chip" aria-pressed={!big && party === n} onClick={() => { setBig(false); setParty(n); }} aria-label={people(n)}>{n}</button>
                ))}
                <button type="button" className="chip" aria-pressed={big} onClick={() => setBig(true)}>{info.max_party_online + 1} ou plus</button>
              </div>
            </section>

            {big ? (
              <p>À partir de {info.max_party_online + 1} personnes, nous préparons votre venue avec vous : joignez-nous <Phone phone={info.phone} />.</p>
            ) : (
              <>
                <section className="sec">
                  <span className="t">Quel jour ?</span>
                  <div className="chips" role="group" aria-label="Jour">
                    {days.map((k) => (
                      <button type="button" key={k} className="chip" aria-pressed={day === k} disabled={!isOpen(k)} onClick={() => setDay(k)} aria-label={longDay(k) + (!weekdayOpen(k) ? ', fermé' : isOpen(k) ? '' : ', réservation en ligne fermée')}>
                        {fromDayKey(k).toLocaleDateString('fr-FR', { weekday: 'short', day: 'numeric' })}
                      </button>
                    ))}
                  </div>
                  <Field label="Ou une autre date">
                    <input className="in" id="book-day" type="date" value={day} min={info.today} max={dayKey(addDays(fromDayKey(info.today), info.max_days_ahead))} onChange={(e) => setDay(e.target.value)} />
                  </Field>
                </section>

                {day && (
                  <section className="sec">
                    <span className="t">À quelle heure ?</span>
                    {closure(day) && slots && slots.length > 0 && <p className="note" id="book-closed">{closedText(closure(day)!)}</p>}
                    {!slots ? <Spinner /> : slots.length === 0 ? (
                      <p className="note" id="book-none">{!weekdayOpen(day) ? 'Nous sommes fermés ce jour-là.' : closure(day) ? <>{closedText(closure(day)!)} Pour réserver, joignez-nous <Phone phone={info.phone} />.</> : "Plus de créneau disponible ce jour-là. Essayez un autre jour, ou appelez-nous."}</p>
                    ) : (
                      <div className="slots" role="group" aria-label="Heure">
                        {slots.map((t) => (<button type="button" key={t} className="chip" aria-pressed={slot === t} onClick={() => setSlot(t)}>{t}</button>))}
                      </div>
                    )}
                  </section>
                )}

                {slot && (
                  <section className="form">
                    <span className="t">Vos coordonnées</span>
                    <Field label="Nom">
                      <input className="in" id="book-name" value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" required maxLength={80} />
                    </Field>
                    <Field label="Téléphone" hint="Pour vous prévenir en cas d'imprévu.">
                      <input className="in" id="book-phone" type="tel" inputMode="tel" value={phone} onChange={(e) => setPhone(e.target.value)} autoComplete="tel" required maxLength={30} />
                    </Field>
                    <Field label="Adresse e-mail" hint="Facultative.">
                      <input className="in" id="book-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email" maxLength={120} />
                    </Field>
                    <Field label="Un mot pour l'équipe" hint="Facultatif : allergie, anniversaire, poussette…">
                      <input className="in" id="book-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={300} />
                    </Field>
                    {/* Champ piège, invisible : seuls les robots le remplissent. */}
                    <div aria-hidden="true" style={{ position: 'absolute', left: -9999, width: 1, height: 1, overflow: 'hidden' }}>
                      <label>Site web<input tabIndex={-1} autoComplete="off" value={trap} onChange={(e) => setTrap(e.target.value)} /></label>
                    </div>
                    {review && <p className="note" id="book-review">À partir de {people(info.review_from ?? 0)}, l'équipe confirme chaque réservation : vous recevez sa réponse très vite.</p>}
                    <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : `${review ? 'Demander une table' : 'Réserver'} pour ${people(party)}, ${fromDayKey(day).toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long' })} à ${slot}`}</button>
                    <p className="note">Vos coordonnées servent uniquement à gérer cette réservation. Seule l'équipe de la Nuba y a accès.</p>
                  </section>
                )}
              </>
            )}
          </>
        )}
        {err && <p className="err" role="alert">{err}</p>}
      </form>
    </div>
  );
}

const MANAGE_TITLE: Record<string, string> = {
  cancelled: 'Réservation annulée', pending: 'Demande en attente', declined: 'Demande non retenue',
  seated: 'Votre réservation', no_show: 'Votre réservation', confirmed: 'Votre réservation confirmée',
};

/** Voir ou annuler sa réservation, avec le lien reçu à la confirmation. */
export function BookingManage() {
  const [params] = useSearchParams();
  const id = params.get('r') ?? '';
  const code = params.get('c') ?? '';
  const [b, setB] = useState<{ day: string; slot: string; party: number; name: string; status: string; phone: string } | null | undefined>(undefined);
  const [confirm, setConfirm] = useState(false);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');

  useEffect(() => {
    document.title = 'Ma réservation · La Nuba';
    void supabase.rpc('my_booking', { p_id: id, p_code: code }).then(({ data, error }) => setB(error ? null : ((data as typeof b) ?? null)));
  }, [id, code]);

  async function cancel() {
    setBusy(true);
    const { data, error } = await supabase.rpc('cancel_booking', { p_id: id, p_code: code });
    setBusy(false);
    if (error || !data) return setErr("L'annulation n'a pas pu être enregistrée. Appelez-nous.");
    setB((x) => (x ? { ...x, status: 'cancelled' } : x));
  }

  if (b === undefined) return <div className="full"><Spinner /></div>;
  return (
    <div className="full">
      <div className="card wide">
        <BrandHead />
        {!b ? (
          <>
            <h1>Réservation introuvable</h1>
            <p>Ce lien ne correspond à aucune réservation. Vérifiez que vous l'avez copié en entier.</p>
          </>
        ) : (
          <>
            <div>
              <h1>{MANAGE_TITLE[b.status] ?? 'Votre réservation'}</h1>
              <p className="sub">La Nuba, Toulouse</p>
            </div>
            <div className="list">
              <div className="row"><div className="grow"><span className="sub">Quand</span><span className="t">{longDay(b.day)} à {b.slot.replace(':', ' h ')}</span></div></div>
              <div className="row"><div className="grow"><span className="sub">Pour</span><span className="t">{people(b.party)}, au nom de {b.name}</span></div></div>
            </div>
            {b.status === 'cancelled' && <p>Votre réservation est bien annulée. À une prochaine fois.</p>}
            {b.status === 'pending' && <p>L'équipe n'a pas encore confirmé votre demande : votre table vous est gardée en attendant sa réponse.</p>}
            {b.status === 'declined' && <p>Nous ne pouvons pas vous accueillir à cette date. Appelez-nous : nous trouverons peut-être une autre solution ensemble.</p>}
            {(b.status === 'confirmed' || b.status === 'pending') && (confirm ? (
              <div className="acts">
                <button type="button" className="btn" onClick={() => setConfirm(false)}>Je la garde</button>
                <button type="button" className="btn no" disabled={busy} onClick={() => void cancel()}>{busy ? <Spinner /> : 'Oui, annuler'}</button>
              </div>
            ) : <button type="button" className="btn no" onClick={() => setConfirm(true)}>{b.status === 'pending' ? 'Annuler ma demande' : 'Annuler ma réservation'}</button>)}
            {err && <p className="err" role="alert">{err}</p>}
            <p className="note">Pour modifier l'heure ou le nombre de personnes, joignez-nous <Phone phone={b.phone} />.</p>
            <a className="link" href={`${appUrl()}#/reserver`}>Faire une nouvelle réservation</a>
          </>
        )}
      </div>
    </div>
  );
}

const REQUEST_ERROR: Record<string, string> = {
  contact: 'Indiquez votre nom et un numéro de téléphone valide.',
  kind: "Choisissez le type d'événement.",
  day: 'Indiquez une date à venir.',
  guests: 'Indiquez le nombre de personnes.',
  too_many: 'Trop de demandes en même temps. Réessayez dans quelques minutes, ou appelez-nous.',
};
const GROUP_ERROR: Record<string, string> = {
  ...REQUEST_ERROR,
  guests: 'Indiquez le nombre de personnes (au moins 2).',
  slot: "Cette heure n'est plus possible ce jour-là. Choisissez-en une autre.",
  too_many: 'Vous avez déjà plusieurs demandes à venir avec ce numéro, ou trop de demandes arrivent en même temps. Appelez-nous.',
};

/** Un groupe ou un événement : une grande table (réservation à confirmer), une privatisation ou une prestation extérieure. Page publique. */
export function EventRequest() {
  const [kind, setKind] = useState('groupe');
  const [day, setDay] = useState('');
  const [slots, setSlots] = useState<string[] | null>(null);
  const [slot, setSlot] = useState('');
  const [guests, setGuests] = useState('');
  const [name, setName] = useState('');
  const [company, setCompany] = useState('');
  const [phone, setPhone] = useState('');
  const [email, setEmail] = useState('');
  const [message, setMessage] = useState('');
  const [trap, setTrap] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  const [table, setTable] = useState<{ id: string; code: string; emailed: boolean } | null>(null);
  const [nubaPhone, setNubaPhone] = useState('');
  const [closed, setClosed] = useState<BookingClosure[]>([]);
  const group = kind === 'groupe';
  const dayClosure = closed.find((c) => c.day === day);

  useEffect(() => {
    document.title = 'Groupes et événements · La Nuba';
    void supabase.rpc('booking_info').then(({ data }) => {
      setNubaPhone((data as BookingInfo | null)?.phone ?? '');
      setClosed((data as BookingInfo | null)?.closed ?? []);
    });
  }, []);

  // Une grande table : les heures d'ouverture du jour choisi.
  useEffect(() => {
    if (!group || !day) return;
    let alive = true;
    setSlots(null);
    void supabase.rpc('group_slots', { p_day: day }).then(({ data, error }) => {
      if (!alive) return;
      if (error) setErr(unreachable);
      const list = (data as string[] | null) ?? [];
      setSlots(list);
      setSlot((s) => (list.includes(s) ? s : ''));
    });
    return () => {
      alive = false;
    };
  }, [group, day]);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (group && !slot) return setErr("Choisissez l'heure d'arrivée.");
    setBusy(true);
    setErr('');
    if (group) {
      const { data, error } = await supabase.rpc('request_group_table', {
        p_day: day, p_slot: slot, p_party: Number(guests), p_name: name, p_company: company, p_phone: phone, p_email: email, p_message: message, p_trap: trap,
      });
      setBusy(false);
      if (error) return setErr(unreachable);
      const r = data as { ok: boolean; id?: string; code?: string; emailed?: boolean; error?: string };
      if (r.ok && r.id && r.code) return setTable({ id: r.id, code: r.code, emailed: !!r.emailed });
      return setErr(GROUP_ERROR[r.error ?? ''] ?? "La demande n'a pas pu être envoyée.");
    }
    const { data, error } = await supabase.rpc('request_private_event', {
      p_kind: kind, p_day: day, p_guests: Number(guests), p_name: name, p_company: company, p_phone: phone, p_email: email, p_message: message, p_trap: trap,
    });
    setBusy(false);
    if (error) return setErr(unreachable);
    const r = data as { ok: boolean; error?: string };
    if (r.ok) return setDone(true);
    setErr(REQUEST_ERROR[r.error ?? ''] ?? "La demande n'a pas pu être envoyée.");
  }

  if (table) {
    const link = `${appUrl()}#/reservation?r=${table.id}&c=${table.code}`;
    return (
      <div className="full">
        <div className="card wide">
          <BrandHead />
          <div>
            <h1>Demande envoyée</h1>
            <p className="sub">L'équipe vous répond très vite.</p>
          </div>
          <div className="list">
            <div className="row"><div className="grow"><span className="sub">Quand</span><span className="t">{longDay(day)} à {slot.replace(':', ' h ')}</span></div></div>
            <div className="row"><div className="grow"><span className="sub">Pour</span><span className="t">{people(Number(guests))}, au nom de {name.trim()}</span></div></div>
          </div>
          <p>Pour un groupe, l'équipe confirme chaque table. Votre place vous est gardée en attendant {table.emailed ? 'et vous recevez sa réponse par e-mail.' : ': suivez sa réponse avec ce lien.'}</p>
          <a className="btn" href={link}>Suivre ma demande</a>
          <p className="note">{table.emailed ? 'Un e-mail part à votre adresse, avec ce lien.' : "Faites une capture d'écran de cette page ou enregistrez le lien."} Pour toute question, joignez-nous <Phone phone={nubaPhone} />.</p>
        </div>
      </div>
    );
  }

  if (done)
    return (
      <div className="full">
        <div className="card wide">
          <BrandHead />
          <div>
            <h1>Demande envoyée</h1>
            <p className="sub">La Nuba, Toulouse</p>
          </div>
          <p>Merci {name.trim()}. Nous avons bien reçu votre demande pour le {longDay(day)} et nous vous rappelons au {phone.trim()} pour en parler.</p>
          <p className="note">Votre date n'est pas encore réservée : elle le sera une fois le devis accepté.</p>
        </div>
      </div>
    );

  return (
    <div className="full">
      <form className="card wide" onSubmit={submit}>
        <BrandHead />
        <div>
          <h1>Votre groupe ou votre événement à la Nuba</h1>
          <p className="sub">{group ? "Une grande table pour votre groupe, sans privatiser la salle, qui reste ouverte à tous : l'équipe vous confirme la réservation." : 'Dites-nous ce que vous imaginez : nous vous rappelons avec une proposition.'}</p>
        </div>
        <Field label="Votre projet">
          <select className="in" id="pe-kind" value={kind} onChange={(e) => { setKind(e.target.value); setErr(''); }}>
            <option value="groupe">Une grande table pour un groupe</option>
            <option value="privatisation">Privatiser toute la salle</option>
            <option value="exterieur">Une prestation chez vous (cocktail, traiteur, bar)</option>
          </select>
        </Field>
        <div className="two">
          <Field label="Date souhaitée"><input className="in" id="pe-day" type="date" value={day} min={dayKey(new Date())} onChange={(e) => setDay(e.target.value)} required /></Field>
          <Field label="Nombre de personnes"><input className="in" id="pe-guests" type="number" inputMode="numeric" min={group ? 2 : 1} max={group ? 500 : 2000} value={guests} onChange={(e) => setGuests(e.target.value)} required /></Field>
        </div>
        {group && day && (!slots ? <Spinner /> : slots.length === 0 ? (
          <p className="note" id="pe-slot-none">{dayClosure ? <>{closedText(dayClosure)} Choisissez une autre date, ou joignez-nous <Phone phone={nubaPhone} />.</> : 'Nous sommes fermés ce jour-là, ou il est trop tard pour réserver. Choisissez une autre date.'}</p>
        ) : (
          <>
            <Field label="Heure d'arrivée">
              <select className="in" id="pe-slot" value={slot} onChange={(e) => setSlot(e.target.value)} required>
                <option value="">Choisir l'heure</option>
                {slots.map((t) => <option key={t} value={t}>{t.replace(':', ' h ')}</option>)}
              </select>
            </Field>
            {dayClosure && <p className="note" id="pe-closed">{closedText(dayClosure)}</p>}
          </>
        ))}
        <Field label="Nom"><input className="in" id="pe-name" value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" required maxLength={80} /></Field>
        <Field label="Société ou association" hint="Facultatif."><input className="in" id="pe-company" value={company} onChange={(e) => setCompany(e.target.value)} autoComplete="organization" maxLength={100} /></Field>
        <div className="two">
          <Field label="Téléphone"><input className="in" id="pe-phone" type="tel" inputMode="tel" value={phone} onChange={(e) => setPhone(e.target.value)} autoComplete="tel" required maxLength={30} /></Field>
          <Field label="Adresse e-mail" hint="Facultative."><input className="in" id="pe-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email" maxLength={120} /></Field>
        </div>
        <Field label="Votre message" hint={group ? 'Occasion, allergies, envies…' : 'Occasion, horaires, budget, envies…'}><textarea className="in" id="pe-message" value={message} onChange={(e) => setMessage(e.target.value)} maxLength={group ? 250 : 1000} /></Field>
        <div aria-hidden="true" style={{ position: 'absolute', left: -9999, width: 1, height: 1, overflow: 'hidden' }}>
          <label>Site web<input tabIndex={-1} autoComplete="off" value={trap} onChange={(e) => setTrap(e.target.value)} /></label>
        </div>
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : group ? 'Demander une table' : 'Envoyer ma demande'}</button>
        <p className="note">Vos coordonnées servent uniquement à répondre à cette demande. Seule l'équipe de la Nuba y a accès.</p>
      </form>
    </div>
  );
}
