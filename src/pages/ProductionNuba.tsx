import { useQueryClient } from '@tanstack/react-query';
import { useCallback, useMemo, useRef, useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { Icon } from '../components/Icon';
import { Chips, Field, Loading, Section, Sheet, useToast } from '../components/ui';
import { Carte, KIND_LABEL, fmtAmount, lineKey, plan, type MenuItem, type MenuKind } from '../lib/carte';
import { useMenuItems, useMenuLineCosts, useMenuLines, useMercProducts, useProdChecks, useProdDays, useProdNeeds, type ProdNeed } from '../lib/data';
import { asText, dishKey, groups, ingredients, prepKey, tasks, wantsOf } from '../lib/prodNuba';
import { fmtEuro, type MercSource } from '../lib/production';
import { useCan } from '../lib/rights';
import { frError, supabase } from '../lib/supabase';
import { addDays, dayKey, fmtDay, fmtDayLong, fromDayKey } from '../lib/time';

/** Le jour de service : avant 5 h, c'est encore la veille. */
const serviceDay = () => dayKey(new Date(Date.now() - 5 * 3600_000));
const num = (s: string) => Number(s.replace(',', '.').trim());
const fr = (v: number) => v.toLocaleString('fr-FR', { maximumFractionDigits: 2 });
const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
const longDay = (d: string) => cap(fmtDayLong(fromDayKey(d)));
const shift = (d: string, n: number) => dayKey(addDays(fromDayKey(d), n));
/** Unité d'un besoin : portions pour un plat ou une boisson, unité du rendement pour une préparation. */
const unitOf = (i: MenuItem | null, kind: MenuKind) => (kind === 'preparation' ? i?.yield_unit || 'unités' : 'portions');
const portions = (n: number) => `${fr(n)} portion${n > 1 ? 's' : ''}`;

/**
 * Production du jour de la cuisine Nuba : la cheffe écrit ce qu'il faut (fiches de la mercuriale Nuba et
 * quantités, avec ce qui est déjà prêt) ; l'appli en tire les préparations maison à faire et les ingrédients
 * à sortir. Toute l'équipe coche ce qui est fait, iPad compris.
 */
export default function ProductionNuba({ source, boss }: { source: MercSource | undefined; boss: boolean }) {
  const can = useCan();
  const editor = can('production');
  const money = can('fiches');
  const on = !!source?.synced_at;
  const today = serviceDay();
  const [day, setDay] = useState(today);
  const items = useMenuItems(on);
  const lines = useMenuLines(on);
  const lineCosts = useMenuLineCosts(on && money);
  const products = useMercProducts(on);
  const needs = useProdNeeds(on ? day : '');
  const checks = useProdChecks(on ? day : '');
  const days = useProdDays(today);

  const carte = useMemo(() => new Carte(items.data ?? [], lines.data ?? []), [items.data, lines.data]);
  const costs = useMemo(() => (money ? new Map((lineCosts.data ?? []).map((c) => [lineKey(c), c.cost])) : undefined), [money, lineCosts.data]);
  const list = useMemo(() => needs.data ?? [], [needs.data]);
  const p = useMemo(() => plan(carte, wantsOf(list), costs), [carte, list, costs]);
  const rows = useMemo(() => ingredients(p.raw, products.data ?? []), [p.raw, products.data]);

  if (!on) {
    return (
      <div className="list">
        <p className="empty">
          La production du jour se calcule avec la mercuriale Nuba, qui n'est pas encore reliée.{' '}
          {boss ? <>Relie-la dans <Link className="link" to="/reglages">Administration</Link>, rubrique « Mercuriales Google Sheets ».</> : 'Le gérant la relie dans Administration.'}
        </p>
      </div>
    );
  }
  if (items.isLoading || lines.isLoading || needs.isLoading) return <Loading />;
  const error = items.error ?? lines.error ?? needs.error;
  if (error) {
    return <div className="list"><p className="empty err">{/relation|prod_needs|does not exist|schema cache/i.test(String((error as Error).message)) ? 'La production du jour arrive avec la mise à jour 0036 de la base : le gérant la colle dans Supabase.' : frError(error)}</p></div>;
  }

  // Jours proposés : aujourd'hui, demain, puis ceux qui ont déjà des besoins.
  const choices = Array.from(new Set([today, shift(today, 1), ...(days.data ?? [])])).sort().slice(0, 8);
  const label = (d: string) => (d === today ? "Aujourd'hui" : d === shift(today, 1) ? 'Demain' : cap(fmtDay(fromDayKey(d))));

  return (
    <>
      <div className="acts">
        <Field label="Jour de production">
          <input className="in" id="prod-day" type="date" value={day} onChange={(e) => e.target.value && setDay(e.target.value)} />
        </Field>
      </div>
      <Chips value={choices.includes(day) ? day : ''} options={choices.map((d) => [d, label(d)] as [string, string])} onChange={setDay} label="Jours" />
      <h2 className="prod-day" data-testid="prod-day">{longDay(day)}</h2>

      {editor ? <NeedsEditor day={day} carte={carte} needs={list} /> : list.length > 0 && <NeedsList carte={carte} needs={list} />}

      {list.length === 0 ? (
        <div className="list">
          <p className="empty">
            Rien de prévu pour ce jour.{' '}
            {editor ? 'Ajoute les fiches et les quantités ci-dessus, ou reprends un autre jour.' : 'La cheffe écrit ici ce qu\'il faut produire.'}
          </p>
        </div>
      ) : (
        <Todo day={day} carte={carte} p={p} rows={rows} money={money} editor={editor} checks={checks} />
      )}
    </>
  );
}

/* ---------- Les besoins, écrits par la cheffe ---------- */
function NeedsEditor({ day, carte, needs }: { day: string; carte: Carte; needs: ProdNeed[] }) {
  const toast = useToast();
  const qc = useQueryClient();
  const [pick, setPick] = useState('');
  const [qty, setQty] = useState('');
  const [ready, setReady] = useState('');
  const [note, setNote] = useState('');
  const [copying, setCopying] = useState(false);
  const [busy, setBusy] = useState(false);
  const closeCopy = useCallback(() => setCopying(false), []);
  const [kind, ...rest] = pick.split('|');
  const name = rest.join('|');
  const picked = name ? carte.get(kind as MenuKind, name) : null;

  async function save(k: MenuKind, n: string, q: number, r: number, t: string) {
    const { error } = await supabase.rpc('prod_save', { p_day: day, p_kind: k, p_name: n, p_qty: q, p_ready: r, p_note: t });
    if (error) toast(frError(error), 'bad');
    await qc.invalidateQueries({ queryKey: ['prod'] });
    return !error;
  }
  async function add(e: FormEvent) {
    e.preventDefault();
    const q = qty.trim() ? num(qty) : 0;
    const r = ready.trim() ? num(ready) : 0;
    if (!name || !(q >= 0) || !(r >= 0) || (q === 0 && r === 0)) {
      toast(name ? 'Écris la quantité voulue, ou ce qui est déjà prêt.' : 'Choisis une fiche.', 'bad');
      return;
    }
    const cur = needs.find((n) => n.kind === kind && n.name === name);
    setBusy(true);
    // Une fiche déjà dans la liste : la quantité s'ajoute, comme dans Quantités.
    const ok = await save(kind as MenuKind, name, (cur ? Number(cur.qty) : 0) + q, r || (cur ? Number(cur.ready) : 0), note.trim() || cur?.note || '');
    setBusy(false);
    if (ok) {
      setPick('');
      setQty('');
      setReady('');
      setNote('');
    }
  }

  return (
    <Section title="Besoins du jour" right={<button type="button" className="link" onClick={() => setCopying(true)}>Reprendre un autre jour</button>}>
      <form className="prod-add" onSubmit={(e) => void add(e)} data-testid="prod-add">
        <select className="in" id="prod-pick" aria-label="Fiche" value={pick} onChange={(e) => setPick(e.target.value)}>
          <option value="">Choisir une fiche de la carte…</option>
          {(['plat', 'boisson', 'preparation'] as MenuKind[]).map((k) => (
            <optgroup key={k} label={k === 'preparation' ? 'Préparations maison' : KIND_LABEL[k]}>
              {carte.of(k).map((i) => (<option key={i.name} value={`${k}|${i.name}`}>{i.name}</option>))}
            </optgroup>
          ))}
        </select>
        <div className="prod-add-n">
          <Field label={`Il en faut (${unitOf(picked, kind as MenuKind)})`}>
            <input className="in num" id="prod-qty" inputMode="decimal" value={qty} onChange={(e) => setQty(e.target.value)} placeholder="0" />
          </Field>
          <Field label="Déjà prêt">
            <input className="in num" id="prod-ready" inputMode="decimal" value={ready} onChange={(e) => setReady(e.target.value)} placeholder="0" />
          </Field>
        </div>
        <input className="in" id="prod-note" aria-label="Note" maxLength={200} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Note (facultatif) : pour le soir, privatisation…" />
        <button className="btn pri" disabled={!pick || busy}><Icon name="plus" size={16} />Ajouter</button>
      </form>
      <p className="note">Un reste d'une préparation maison ? Choisis-la et remplis seulement « Déjà prêt » : l'appli le retire de ce que demandent les plats.</p>
      <div className="list" data-testid="prod-needs">
        {needs.map((n) => {
          const i = carte.get(n.kind, n.name);
          const u = unitOf(i, n.kind);
          return (
            <div className="row wrap" key={`${n.kind}|${n.name}`} data-need={n.name}>
              <span className="grow">
                <span className="t">{n.name}</span>
                <span className="sub">{[KIND_LABEL[n.kind], !i ? 'plus dans la carte' : null, n.note || null].filter(Boolean).join(' · ')}</span>
              </span>
              <span className="end prod-inputs">
                <label className="prod-mini"><span>Il en faut</span>
                  <input key={`q${n.qty}`} className="in num" inputMode="decimal" aria-label={`Il en faut, ${n.name}`} defaultValue={Number(n.qty) ? fr(Number(n.qty)) : ''} placeholder="0"
                    onBlur={(e) => { const v = e.target.value.trim() ? num(e.target.value) : 0; if (v >= 0 && v !== Number(n.qty)) void save(n.kind, n.name, v, Number(n.ready), n.note); }} />
                </label>
                <label className="prod-mini"><span>Prêt</span>
                  <input key={`r${n.ready}`} className="in num" inputMode="decimal" aria-label={`Déjà prêt, ${n.name}`} defaultValue={Number(n.ready) ? fr(Number(n.ready)) : ''} placeholder="0"
                    onBlur={(e) => { const v = e.target.value.trim() ? num(e.target.value) : 0; if (v >= 0 && v !== Number(n.ready)) void save(n.kind, n.name, Number(n.qty), v, n.note); }} />
                </label>
                <span className="sub">{u}</span>
                <button type="button" className="btn sm no" aria-label={`Retirer ${n.name}`} onClick={() => void save(n.kind, n.name, 0, 0, '')}><Icon name="x" size={16} /></button>
              </span>
            </div>
          );
        })}
      </div>
      {copying && <CopySheet day={day} onClose={closeCopy} />}
    </Section>
  );
}

function CopySheet({ day, onClose }: { day: string; onClose: () => void }) {
  const toast = useToast();
  const qc = useQueryClient();
  const [from, setFrom] = useState(shift(day, -7));
  const [replace, setReplace] = useState(false);
  const [busy, setBusy] = useState(false);
  async function go() {
    setBusy(true);
    const { data, error } = await supabase.rpc('prod_copy', { p_from: from, p_to: day, p_replace: replace });
    setBusy(false);
    if (error) {
      toast(frError(error), 'bad');
      return;
    }
    await qc.invalidateQueries({ queryKey: ['prod'] });
    const n = Number(data) || 0;
    toast(n ? `${n} fiche${n > 1 ? 's' : ''} reprise${n > 1 ? 's' : ''}` : 'Rien à reprendre ce jour-là');
    onClose();
  }
  return (
    <Sheet title="Reprendre un autre jour" onClose={onClose}>
      <p className="sub">Les fiches et les quantités du jour choisi sont recopiées pour le {fmtDayLong(fromDayKey(day))}. « Déjà prêt » et les cases cochées ne le sont pas.</p>
      <Field label="Reprendre le">
        <input className="in" id="prod-copy-from" type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
      </Field>
      <label className="row" style={{ padding: 0 }}>
        <input id="prod-copy-replace" type="checkbox" checked={replace} onChange={(e) => setReplace(e.target.checked)} style={{ width: 22, height: 22, flex: 'none' }} />
        <span className="grow">Remplacer ce qui est déjà écrit pour ce jour</span>
      </label>
      <button type="button" className="btn pri block" disabled={busy || !from || from === day} onClick={() => void go()}>Reprendre</button>
    </Sheet>
  );
}

/** Ce que voit l'équipe sans l'accès : la liste écrite par la cheffe. */
function NeedsList({ carte, needs }: { carte: Carte; needs: ProdNeed[] }) {
  return (
    <Section title="Besoins du jour">
      <div className="list" data-testid="prod-needs">
        {needs.map((n) => {
          const u = unitOf(carte.get(n.kind, n.name), n.kind);
          return (
            <div className="row" key={`${n.kind}|${n.name}`} data-need={n.name}>
              <span className="grow">
                <span className="t">{n.name}</span>
                <span className="sub">{[KIND_LABEL[n.kind], Number(n.ready) ? `${fr(Number(n.ready))} ${u} prêts` : null, n.note || null].filter(Boolean).join(' · ')}</span>
              </span>
              <span className="end"><span className="num">{Number(n.qty) ? `${fr(Number(n.qty))} ${u}` : 'déjà prêt'}</span></span>
            </div>
          );
        })}
      </div>
    </Section>
  );
}

/* ---------- Ce qu'il faut faire : à cocher par toute l'équipe ---------- */
function Todo({ day, carte, p, rows, money, editor, checks }: {
  day: string; carte: Carte; p: ReturnType<typeof plan>; rows: ReturnType<typeof ingredients>; money: boolean; editor: boolean;
  checks: ReturnType<typeof useProdChecks>;
}) {
  const toast = useToast();
  const qc = useQueryClient();
  const [by, setBy] = useState<'family' | 'supplier'>('family');
  // Ce qui vient d'être touché sur cet appareil s'affiche tout de suite, avant la réponse de la base.
  const [mine, setMine] = useState<Record<string, boolean>>({});
  const pending = useRef(0);
  const server = new Set((checks.data ?? []).map((c) => c.item));
  const isOn = (k: string) => mine[k] ?? server.has(k);
  const todo = tasks(p);
  const done = todo.filter(isOn).length;
  const doneSet = new Set([...todo, ...rows.map((r) => r.key)].filter(isOn));

  async function tick(key: string, val: boolean) {
    setMine((m) => (key ? { ...m, [key]: val } : Object.fromEntries([...todo, ...rows.map((r) => r.key)].map((k) => [k, false]))));
    pending.current++;
    const { error } = await supabase.rpc('prod_check', { p_day: day, p_item: key, p_on: val });
    if (error) toast(frError(error), 'bad');
    await qc.invalidateQueries({ queryKey: ['prod', 'checks', day] });
    pending.current--;
    if (pending.current === 0) setMine({});
  }
  async function copy() {
    try {
      await navigator.clipboard.writeText(asText(`Production du ${fmtDayLong(fromDayKey(day))}`, p, rows, by, doneSet));
      toast('Liste copiée : colle-la dans un message');
    } catch {
      toast("La copie n'a pas marché sur cet appareil", 'bad');
    }
  }

  const box = (key: string, label: string) =>
    !checks.error && <input type="checkbox" className="shop-box" checked={isOn(key)} onChange={(e) => void tick(key, e.target.checked)} aria-label={label} />;
  const preps = p.preps;
  const dishes = p.dishes;

  return (
    <>
      {!checks.error && todo.length > 0 && (
        <div className="shop-progress" data-testid="prod-progression">
          <div className="bar"><i style={{ width: `${(done / todo.length) * 100}%` }} /></div>
          <span className="num">{done} sur {todo.length} fait{done > 1 ? 's' : ''}</span>
          {done > 0 && <button type="button" className="link" onClick={() => void tick('', false)}>Tout décocher</button>}
        </div>
      )}

      {preps.length > 0 && (
        <Section title="Préparations maison à faire">
          <div className="list" data-testid="prod-preps">
            {preps.map((x) => {
              const k = prepKey(x.item.name);
              const nothing = x.make <= 1e-9;
              return (
                <label className={`row shop-row${isOn(k) || nothing ? ' done' : ''}`} key={x.item.name} data-prep={x.item.name}>
                  {nothing ? <span className="shop-box" aria-hidden="true" /> : box(k, `${x.item.name} fait`)}
                  <span className="grow">
                    <span className="t">{x.item.name}</span>
                    <span className="sub">{[`il en faut ${fmtAmount(x.qty, x.unit)}`, x.ready ? `${fmtAmount(x.ready, x.unit)} prêts` : null, x.item.yield_qty ? `la recette donne ${fmtAmount(x.item.yield_qty, x.item.yield_unit)}` : null].filter(Boolean).join(' · ')}</span>
                  </span>
                  <span className="end"><strong className="num">{nothing ? 'déjà prêt' : fmtAmount(x.make, x.unit)}</strong></span>
                </label>
              );
            })}
          </div>
          {editor && <p className="note">Pour un reste déjà prêt, ajoute la préparation dans les besoins avec seulement « Déjà prêt ».</p>}
        </Section>
      )}

      {dishes.length > 0 && (
        <Section title="Plats et boissons">
          <div className="list" data-testid="prod-dishes">
            {dishes.map((d) => {
              const k = dishKey(d.item.kind, d.item.name);
              const nothing = d.make <= 1e-9;
              return (
                <label className={`row shop-row${isOn(k) || nothing ? ' done' : ''}`} key={k} data-dish={d.item.name}>
                  {nothing ? <span className="shop-box" aria-hidden="true" /> : box(k, `${d.item.name} fait`)}
                  <span className="grow">
                    <span className="t">{d.item.name}</span>
                    <span className="sub">{[KIND_LABEL[d.item.kind], `il en faut ${portions(d.qty)}`, d.ready ? `${fr(d.ready)} prêtes` : null].filter(Boolean).join(' · ')}</span>
                  </span>
                  <span className="end"><strong className="num">{nothing ? 'déjà prêt' : portions(d.make)}</strong></span>
                </label>
              );
            })}
          </div>
          <p className="note"><Link className="link" to="/fiches">Fiches techniques</Link> : recettes, quantités et allergènes de chaque plat.</p>
        </Section>
      )}

      {rows.length > 0 && (
        <>
          <div className="acts">
            <Chips value={by} options={[['family', 'Par famille'], ['supplier', 'Par fournisseur']]} onChange={setBy} label="Classer les ingrédients" />
          </div>
          {groups(rows, by).map(([g, list]) => {
            const sub = money && list.every((r) => r.cost != null) ? list.reduce((t, r) => t + (r.cost ?? 0), 0) : null;
            return (
              <Section key={g} title={`Ingrédients · ${g}`} right={sub != null ? <span className="num">{fmtEuro(sub)}</span> : undefined}>
                <div className="list" data-family={g}>
                  {[...list].sort((a, b) => Number(isOn(a.key)) - Number(isOn(b.key))).map((r) => (
                    <label className={`row shop-row${isOn(r.key) ? ' done' : ''}`} key={r.key} data-raw={r.ingredient}>
                      {box(r.key, `${r.ingredient} sorti`)}
                      <span className="grow">
                        <span className="t">{r.ingredient}</span>
                        <span className="sub">{[by === 'family' ? r.buyer : r.family, Math.abs(r.gross - r.net) > 1e-6 ? `net ${fmtAmount(r.net, r.unit, r.prefer)}` : null].filter(Boolean).join(' · ')}</span>
                      </span>
                      <span className="end">
                        <strong className="num">{fmtAmount(r.gross, r.unit, r.prefer)}</strong>
                        {money && <span className="num sub">{fmtEuro(r.cost)}</span>}
                      </span>
                    </label>
                  ))}
                </div>
              </Section>
            );
          })}
        </>
      )}

      {p.issues.length > 0 && (
        <Section title="À compléter dans la mercuriale">
          <div className="list" data-testid="prod-manques">
            {p.issues.map((x) => (<div className="row" key={x}><span className="grow sub err">{x}</span></div>))}
          </div>
        </Section>
      )}
      {checks.error && <p className="note">Les cases à cocher arrivent avec la mise à jour 0036 de la base.</p>}
      {money && <p className="note">Coût matière estimé : <strong>{fmtEuro(p.cost)}</strong> HT{p.costMissing > 0 ? `, sans ${p.costMissing} ligne${p.costMissing > 1 ? 's' : ''} encore sans prix` : ''}.</p>}
      <p className="note">Quantités à sortir, pertes comprises, comme dans la mercuriale Nuba. Ce qui est déjà prêt est retiré avant le calcul. {carte.items.length ? '' : 'La carte est vide : vérifie la mercuriale Nuba.'}</p>
      <div className="acts no-print">
        <button type="button" className="btn" onClick={() => void copy()}><Icon name="copy" />Copier ce qui reste à faire</button>
        <button type="button" className="btn" onClick={() => window.print()}><Icon name="doc" />Imprimer</button>
      </div>
    </>
  );
}

