import { useQuery } from '@tanstack/react-query';
import { useState } from 'react';
import caisseSource from '../../supabase/functions/caisse/index.ts?raw';
import { PAY_KINDS, autoError, kickBusy, kickDiagnosis, type AutoYavin, type AutoZelty, type KickCheck, type Kinds, type PayKind } from '../lib/cash';
import { frError, supabase, url as projectUrl } from '../lib/supabase';
import { dayKey, fmtDay, fmtTime } from '../lib/time';
import { Field, Loading, Section, Sheet, Spinner, useToast } from './ui';
import { Icon } from './Icon';

const euro = new Intl.NumberFormat('fr-FR', { style: 'currency', currency: 'EUR' });
const eur = (n: number | null | undefined) => (n === null || n === undefined ? '–' : euro.format(n));
const plural = (n: number, w: string) => `${n} ${w}${n > 1 ? 's' : ''}`;
const box = { width: 22, height: 22, flex: '0 0 auto' };

interface Status {
  function_url: string; zelty_key: boolean; yavin_key: boolean; configured: boolean; scheduled: boolean;
  usual_float: number | null; tips_in_amount: boolean; serials: string[]; method_kinds: Record<string, PayKind>;
  methods: { id: string; name: string; guess: PayKind }[]; terminals: string[];
  zelty_ok_at: string | null; yavin_ok_at: string | null; zelty_error: string; yavin_error: string;
  recent: { day: string; status: string; finished_at: string | null; error: string; ca_ttc: number | null; tpe: number | null }[];
  day: null | { day: string; status: string; requested_at: string; finished_at: string | null; error: string; zelty: AutoZelty | null; yavin: AutoYavin | null; diag: unknown; kinds: Kinds | null };
}

/** La veille (jour de service, de 5 h à 5 h). */
const yesterday = () => dayKey(new Date(Date.now() - 29 * 3600_000));

/**
 * Caisse automatique (migration 0035) : la fonction « caisse » à coller une fois dans Supabase, les clés de Zelty et Yavin
 * au coffre, un essai sur un jour passé, et les réglages (fond habituel, sorte de chaque moyen de paiement, terminaux).
 */
export function CaisseAutoAdmin() {
  const toast = useToast();
  const [open, setOpen] = useState(false);
  const fnUrl = `${(projectUrl ?? '').replace(/\/$/, '')}/functions/v1/caisse`;
  const st = useQuery({
    queryKey: ['caisse-auto'],
    queryFn: async () => {
      const read = async () => {
        const { data, error } = await supabase.rpc('cash_auto_status', { p_day: null });
        if (error) throw error;
        return data as Status;
      };
      let d = await read();
      // La base apprend l'adresse de la fonction : celle du projet de l'appli.
      if (d.function_url !== fnUrl && projectUrl) {
        const { error } = await supabase.rpc('cash_auto_setup', { p_function_url: fnUrl });
        if (!error) d = await read();
      }
      return d;
    },
  });
  const d = st.data;
  const missing = /function|schema cache|does not exist/i.test(String((st.error as Error | null)?.message ?? ''));

  async function schedule() {
    const { data, error } = await supabase.rpc('schedule_booking_reminders');
    if (error) return toast(frError(error), 'bad');
    if (!data) return toast("pg_cron n'est pas activé : dans Supabase, Database, Extensions, active « pg_cron », puis réessaie.", 'bad');
    await st.refetch();
    toast('Relecture programmée : chaque heure, les trois derniers jours');
  }

  const line = (name: string, key: boolean, ok: string | null, error: string) => (
    <div className="row wrap" data-source={name}>
      <div className="grow">
        <span className="t">{name}</span>
        <span className="sub">{!key ? `Pas encore de clé au coffre (${name === 'Zelty' ? 'zelty_api_key' : 'yavin_api_key'}).`
          : error ? autoError(`${name} : ${error}`) : ok ? `Lu le ${fmtDay(ok)} à ${fmtTime(ok)}.` : 'Clé au coffre, pas encore lu.'}</span>
      </div>
      <span className="end"><span className={`pill ${!key ? '' : error ? 'bad' : ok ? 'ok' : 'warn'}`}>{!key ? 'À relier' : error ? 'Erreur' : ok ? 'Relié' : 'En attente'}</span></span>
    </div>
  );

  return (
    <Section title="Caisse automatique (Zelty et Yavin)" right={!missing && <button type="button" className="link" onClick={() => setOpen(true)} data-testid="caisse-auto-admin">{d?.configured ? 'Réglages' : 'Installer'}</button>}>
      {st.isLoading ? <Loading /> : missing ? (
        <div className="list"><p className="empty">La caisse automatique attend la mise à jour 0035 de la base : colle-la dans l'éditeur SQL de Supabase.</p></div>
      ) : st.error ? <div className="list"><p className="empty err">{frError(st.error)}</p></div> : d && (
        <div className="list">
          {line('Zelty', d.zelty_key, d.zelty_ok_at, d.zelty_error)}
          {line('Yavin', d.yavin_key, d.yavin_ok_at, d.yavin_error)}
          {d.configured && !d.scheduled && (
            <div className="row wrap">
              <div className="grow"><span className="t">Relecture de chaque heure</span><span className="sub">Pas encore programmée : sans elle, le chiffre définitif d'une journée n'arrive qu'à la prochaine fermeture.</span></div>
              <div className="end"><button type="button" className="btn sm" onClick={() => void schedule()}>Programmer</button></div>
            </div>
          )}
        </div>
      )}
      <p className="note">Le soir, l'équipe ne compte que les espèces : le CA, les paiements et le terminal CB sont lus dans Zelty et Yavin, et les écarts relevés. Chaque matin, le script Google recopie la veille dans « Ventes du jour » du tableau de bord.</p>
      {open && d && <CaisseAutoSheet status={d} onClose={() => setOpen(false)} onSaved={() => void st.refetch()} />}
    </Section>
  );
}

/**
 * La forme des réponses (sans client) : Zelty d'abord, les champs d'une addition en clair (pour savoir
 * si Zelty donne les articles vendus), et un bouton pour copier le tout.
 */
export function DiagShape({ diag }: { diag: unknown }) {
  const toast = useToast();
  const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
  const d = obj(diag);
  const zelty = obj(d?.zelty);
  const order = obj(zelty?.order);
  const text = JSON.stringify(d ? { zelty: d.zelty, yavin: d.yavin, ...d } : diag, null, 1);
  // Les champs d'une addition, et ceux des listes qu'elle contient (articles, paiements…).
  const lists = order ? Object.entries(order).filter(([, v]) => Array.isArray(v) && obj(v[0])).map(([k, v]) => `${k} : ${Object.keys(obj((v as unknown[])[0])!).join(', ')}`) : [];
  async function copy() {
    try {
      await navigator.clipboard.writeText(text);
      toast('Forme des réponses copiée');
    } catch {
      toast('Copie impossible ici : sélectionne le texte dans le cadre et copie-le.', 'bad');
    }
  }
  return (
    <details className="row" style={{ display: 'block' }} data-testid="caisse-diag">
      <summary className="sub">Forme des réponses (sans client), pour le réglage</summary>
      {order && (
        <p className="sub" data-testid="caisse-diag-order" style={{ overflowWrap: 'anywhere', margin: '10px 0' }}>
          <b>Une addition Zelty contient :</b> {Object.keys(order).join(', ')}.
          {lists.map((l) => <span key={l}><br />{l}.</span>)}
        </p>
      )}
      <button type="button" className="btn sm" onClick={() => void copy()}><Icon name="copy" size={16} />Copier la forme des réponses</button>
      <pre style={{ whiteSpace: 'pre-wrap', fontSize: 11, maxHeight: 240, overflow: 'auto' }}>{text}</pre>
    </details>
  );
}

function CaisseAutoSheet({ status, onClose, onSaved }: { status: Status; onClose: () => void; onSaved: () => void }) {
  const toast = useToast();
  const [floatTxt, setFloatTxt] = useState(status.usual_float === null ? '' : String(status.usual_float).replace('.', ','));
  const [tips, setTips] = useState(status.tips_in_amount);
  const [kinds, setKinds] = useState<Record<string, PayKind>>(status.method_kinds ?? {});
  const [serials, setSerials] = useState<string[]>(status.serials ?? []);
  const [day, setDay] = useState(yesterday());
  const [test, setTest] = useState<Status['day']>(null);
  const [busy, setBusy] = useState('');
  const [err, setErr] = useState('');
  const [testErr, setTestErr] = useState<{ text: string; detail: string } | null>(null);

  async function copy() {
    try {
      await navigator.clipboard.writeText(caisseSource);
      toast('Code copié');
    } catch {
      toast('Copie impossible ici : sélectionne le code dans le cadre et copie-le.', 'bad');
    }
  }

  async function save() {
    setBusy('save');
    setErr('');
    const f = floatTxt.trim() === '' ? null : Number(floatTxt.replace(/\s/g, '').replace(',', '.'));
    if (f !== null && (!Number.isFinite(f) || f < 0)) { setBusy(''); return setErr('Le fond habituel est un montant en euros, par exemple 150.'); }
    const { error } = await supabase.rpc('cash_auto_save', { p: { usual_float: f, tips_in_amount: tips, method_kinds: kinds, serials } });
    setBusy('');
    if (error) return setErr(frError(error));
    onSaved();
    toast('Réglages de la caisse enregistrés');
    onClose();
  }

  /**
   * Lit un jour passé et montre ce qui est arrivé. Un jour pas encore pris au bout de 12 secondes : la base relit la
   * réponse de Supabase à son dernier appel (0037). Si la fonction lit d'autres jours, on attend (90 secondes au plus) ;
   * sinon l'écran dit pourquoi.
   */
  async function tryDay() {
    setBusy('test');
    setTestErr(null);
    setTest(null);
    const r = await supabase.rpc('cash_sync_request', { p_day: day, p_force: true });
    if (r.error) { setBusy(''); return setTestErr({ text: frError(r.error), detail: '' }); }
    const kicked = (r.data as { kicked?: boolean }).kicked;
    if (!(r.data as { configured?: boolean }).configured) { setBusy(''); return setTestErr({ text: 'Il manque encore une clé au coffre (étape 3).', detail: '' }); }
    const check = () => supabase.rpc('cash_auto_check', { p_day: day });
    let got: Status['day'] = null;
    const t0 = Date.now();
    for (;;) {
      await new Promise((ok) => setTimeout(ok, 2500));
      const s = await supabase.rpc('cash_auto_status', { p_day: day });
      got = (s.data as Status | null)?.day ?? null;
      if (got && (got.status === 'done' || got.status === 'error')) break;
      const waited = Date.now() - t0;
      if (waited > 90_000) break;
      if (got?.status === 'running' || waited < 12_000) continue;
      const c = await check();
      if (c.error || !kickBusy(c.data as KickCheck)) break;
    }
    if (!got || got.status === 'queued' || got.status === 'running') {
      const c = await check();
      setBusy('');
      onSaved();
      if (c.error) {
        // L'erreur telle quelle, pour une capture : la 0037 n'est en cause que si la base ne connaît pas la fonction.
        const raw = [c.error.code, c.error.message, c.error.details, c.error.hint].filter(Boolean).join(' · ').slice(0, 300);
        const detail = [kicked === false ? "La base n'a pas pu appeler la fonction" : '', `Erreur : ${raw}`].filter(Boolean).join(' · ');
        return setTestErr(/PGRST202|schema cache|Could not find the function|does not exist/i.test(raw)
          ? { text: "La fonction « caisse » ne répond pas. Pour savoir pourquoi, colle la mise à jour 0037 dans l'éditeur SQL de Supabase, puis réessaie.", detail }
          : { text: "La fonction « caisse » ne répond pas, et l'appli n'arrive pas à savoir pourquoi. Envoie une capture de cet écran.", detail });
      }
      return setTestErr(kickDiagnosis(c.data as KickCheck));
    }
    setBusy('');
    onSaved();
    setTest(got);
  }

  const methods = status.methods ?? [];
  const kindOf = (m: { id: string; guess: PayKind }) => kinds[m.id] ?? m.guess;
  const paid = test?.zelty?.payments.reduce((t, p) => t + p.amount, 0) ?? 0;

  return (
    <Sheet title="Caisse automatique" onClose={onClose}>
      <ol className="steps">
        <li>Zelty : dans le back-office, <b>Configuration</b>, <b>Accès API</b>, crée une clé (ou demande-la à tech@zelty.fr).</li>
        <li>Yavin : sur my.yavin.com, onglet <b>API</b>, copie la clé de la société.</li>
        <li>Dans Supabase, ouvre Vault (dans Integrations, ou dans Project Settings). Ajoute deux secrets nommés exactement <b>zelty_api_key</b> et <b>yavin_api_key</b>, avec chaque clé comme valeur. Ne les colle nulle part ailleurs : ni ici, ni dans une conversation.</li>
        <li>Touche <b>Copier le code</b>. Dans Supabase, <b>Edge Functions</b>, <b>Deploy a new function</b>, <b>Via Editor</b>. <b>Avant de déployer</b>, dans le champ du nom (en bas, à côté de Deploy function), remplace le nom proposé (par exemple « dynamic-worker ») par <b>caisse</b>, en minuscules. Remplace tout le code par le code copié, puis <b>Deploy function</b>. L'adresse affichée sous le nom doit finir par <b>/functions/v1/caisse</b> : changer le nom après coup ne change pas l'adresse.</li>
        <li>Dans ses réglages (onglet <b>Details</b>), coupe <b>Verify JWT with legacy secret</b> (ancien nom : <b>Enforce JWT verification</b>), puis <b>Save changes</b>. Après chaque <b>Deploy</b>, vérifie qu'il est resté coupé.</li>
        <li>Choisis un jour passé et touche <b>Lire ce jour</b> : compare avec le Z et le ticket du terminal de ce jour-là.</li>
      </ol>
      <div className="acts">
        <button type="button" className="btn" onClick={() => void copy()}>Copier le code</button>
      </div>
      <textarea className="in" readOnly value={caisseSource} rows={4} aria-label="Code de la fonction caisse" style={{ fontFamily: 'ui-monospace, monospace', fontSize: 12 }} onFocus={(e) => e.currentTarget.select()} />

      <div className="acts">
        <input className="in" type="date" id="caisse-test-day" value={day} max={yesterday()} onChange={(e) => setDay(e.target.value || day)} aria-label="Jour à lire" style={{ flex: '1 1 160px' }} />
        <button type="button" className="btn pri" disabled={!!busy || !status.configured} onClick={() => void tryDay()}>{busy === 'test' ? <Spinner /> : 'Lire ce jour'}</button>
      </div>
      {!status.configured && <p className="note">Le bouton s'active quand au moins une clé est au coffre.</p>}
      {busy === 'test' && <p className="note">Lecture en cours : Zelty répond une fois par seconde, cela peut prendre une à deux minutes.</p>}
      {testErr && (
        <div className="list" data-testid="caisse-test-erreur">
          <p className="empty err" role="alert">{testErr.text}</p>
          {testErr.detail && <p className="note" style={{ wordBreak: 'break-word', padding: '0 14px 10px' }}><small>{testErr.detail}</small></p>}
        </div>
      )}
      {test && (
        <div className="list" data-testid="caisse-test">
          {test.error && <p className="empty err">{autoError(test.error)}</p>}
          {test.zelty && (
            <>
              <div className="row"><span className="grow t">Zelty · CA TTC</span><span className="end num"><b>{eur(test.zelty.ca_ttc)}</b></span></div>
              <div className="row"><span className="grow t">Additions</span><span className="end num">{plural(test.zelty.tickets, 'addition')}{test.zelty.covers ? ` · ${plural(test.zelty.covers, 'couvert')}` : ' · couverts non comptés'}</span></div>
              {test.zelty.payments.map((p) => (
                <div className="row" key={p.id}><span className="grow"><span className="t">{p.name || `Moyen ${p.id}`}</span><span className="sub">{PAY_KINDS.find(([k]) => k === (kinds[p.id] ?? p.guess))?.[1]}</span></span><span className="end num">{eur(p.amount)}</span></div>
              ))}
              {Math.abs(paid - test.zelty.ca_ttc) > 1 && (
                <p className="note" data-testid="caisse-test-ecart"><span className="pill warn">À vérifier</span> Les paiements lus ({eur(paid)}) ne font pas le CA ({eur(test.zelty.ca_ttc)}). Envoie cet écran à la personne qui t'aide pour l'appli.</p>
              )}
              {test.zelty.z_ttc !== null && test.zelty.z_ttc !== undefined && <div className="row"><span className="grow t">Z de Zelty n° {test.zelty.z_number}</span><span className="end num">{eur(test.zelty.z_ttc)}</span></div>}
            </>
          )}
          {test.yavin && (
            <div className="row"><span className="grow"><span className="t">Yavin · terminal</span><span className="sub">{plural(test.yavin.count, 'paiement')} · pourboires {eur(test.yavin.gifts)} · remboursements {eur(test.yavin.refunds)}</span></span><span className="end num"><b>{eur(test.yavin.total)}</b></span></div>
          )}
          {test.diag !== null && test.diag !== undefined && <DiagShape diag={test.diag} />}
        </div>
      )}

      <Field label="Fond de caisse habituel" hint="Laissé chaque soir pour le lendemain : il se préremplit à la fermeture.">
        <input className="in num" id="caisse-float" inputMode="decimal" value={floatTxt} onChange={(e) => setFloatTxt(e.target.value)} placeholder="150" />
      </Field>
      {methods.length > 0 && (
        <div className="field">
          <span>Moyens de paiement de Zelty</span>
          <div className="list">
            {methods.map((m) => (
              <div className="row wrap" key={m.id} data-method={m.name}>
                <span className="grow t">{m.name || `Moyen ${m.id}`}</span>
                <select className="in" aria-label={`Sorte de paiement : ${m.name}`} value={kindOf(m)} style={{ maxWidth: 240 }}
                  onChange={(e) => setKinds((x) => ({ ...x, [m.id]: e.target.value as PayKind }))}>
                  {PAY_KINDS.map(([k, label]) => <option key={k} value={k}>{label}</option>)}
                </select>
              </div>
            ))}
          </div>
          <small>Les titres-restaurant par carte passent par le terminal : ils comptent dans l'écart du terminal.</small>
        </div>
      )}
      {status.terminals.length > 1 && (
        <div className="field">
          <span>Terminaux Yavin de la Nuba</span>
          {status.terminals.map((t) => (
            <label className="row" style={{ padding: 0, gap: 10 }} key={t}>
              <input type="checkbox" style={box} checked={serials.length === 0 || serials.includes(t)}
                onChange={(e) => setSerials((x) => {
                  const all = x.length === 0 ? status.terminals : x;
                  const next = e.target.checked ? [...new Set([...all, t])] : all.filter((y) => y !== t);
                  return next.length === status.terminals.length ? [] : next;
                })} />
              <span className="t">{t}</span>
            </label>
          ))}
          <small>Décoche un terminal qui n'est pas celui de la Nuba (traiteur, autre lieu).</small>
        </div>
      )}
      <label className="row" style={{ padding: 0, gap: 10 }}>
        <input type="checkbox" id="caisse-tips" checked={tips} onChange={(e) => setTips(e.target.checked)} style={box} />
        <span className="grow"><span className="t">Le montant Yavin comprend les pourboires</span><span className="sub">Coche-le si, chaque jour, l'écart du terminal est égal aux pourboires.</span></span>
      </label>
      {err && <p className="err" role="alert">{err}</p>}
      <button type="button" className="btn pri block" disabled={!!busy} onClick={() => void save()}>{busy === 'save' ? <Spinner /> : 'Enregistrer les réglages'}</button>
    </Sheet>
  );
}
