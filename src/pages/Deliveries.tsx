import { useQuery, useQueryClient } from '@tanstack/react-query';
import { useEffect, useMemo, useRef, useState, type ChangeEvent } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Icon } from '../components/Icon';
import { ProductPicker, type Picked } from '../components/ProductPicker';
import { Field, Layout, Loading, Section, Sheet, Spinner, useToast } from '../components/ui';
import { useDeliveries, useMercProducts, useOrders, useProducts, useSuppliers } from '../lib/data';
import { autoState, fmtLeft, fmtQty, isNewLine, lineFlags, lineName, linesTotal, linkHowText, lineUnit, MERC_UNITS, plural, prodKey, resolveUnit, scanErrorText, shownUnit, stockedText, unitAsk, unitPending, type Delivery, type DeliveryLine, type MercProduct } from '../lib/deliveries';
import { useCan } from '../lib/rights';
import type { Product } from '../lib/types';
import { resizePhoto } from '../lib/process';
import { frError, supabase } from '../lib/supabase';
import { dayKey, fmtDate, fmtDayLong, fmtTime } from '../lib/time';

const euro = (n: number | null | undefined) => (n === null || n === undefined ? '–' : n.toLocaleString('fr-FR', { style: 'currency', currency: 'EUR' }));
const num = (s: string) => { const t = s.replace(/\s/g, '').replace(',', '.'); return t === '' ? null : Number(t); };
const str = (n: number | null | undefined) => (n === null || n === undefined ? '' : String(n).replace('.', ','));
const serviceDay = () => dayKey(new Date(Date.now() - 5 * 3600_000));
const cap = (t: string) => t.charAt(0).toUpperCase() + t.slice(1);

/** Une photo en JPEG réduit, en base64 (sans l'en-tête data:). */
async function photoB64(file: Blob): Promise<{ mime: string; data: string }> {
  const small = await resizePhoto(file, 1800);
  const data = await new Promise<string>((ok, ko) => { const r = new FileReader(); r.onload = () => ok(String(r.result).split(',')[1] ?? ''); r.onerror = ko; r.readAsDataURL(small); });
  return { mime: small.type === 'image/png' || small.type === 'image/webp' ? small.type : 'image/jpeg', data };
}

/** Un fichier entier en base64 (sans l'en-tête data:), pour une facture en PDF. */
function fileB64(file: Blob): Promise<string> {
  return new Promise<string>((ok, ko) => { const r = new FileReader(); r.onload = () => ok(String(r.result).split(',')[1] ?? ''); r.onerror = ko; r.readAsDataURL(file); });
}

/**
 * Livraisons : la photo du bon, sa lecture, et la réception qui met le stock à jour. Depuis la 0041, la réception
 * se valide toute seule deux minutes après la lecture (même appli fermée) ; « Je vérifie d'abord » repasse à la main.
 * Toute l'équipe, sur l'iPad (code PIN) comme sur le téléphone. Depuis la 0046, les factures d'achat y entrent aussi
 * (dossier des factures, ou « Ajouter une facture » avec l'accès Stocks), sans compter deux fois ce qu'un bon a apporté.
 */
export default function Deliveries() {
  const [params, setParams] = useSearchParams();
  const id = params.get('l');
  const orderId = params.get('commande');
  const toast = useToast();
  const opening = useRef('');

  // Depuis une commande : la réception est ouverte (ou reprise), puis affichée.
  useEffect(() => {
    if (!orderId || opening.current === orderId) return;
    opening.current = orderId;
    void supabase.rpc('delivery_open', { p_supplier: null, p_supplier_name: '', p_order: orderId }).then(({ data, error }) => {
      if (error) {
        toast(frError(error), 'bad');
        setParams({}, { replace: true });
      } else setParams({ l: (data as Delivery).id }, { replace: true });
    });
  }, [orderId, setParams, toast]);

  return (
    <Layout title="Livraisons">
      {orderId && !id ? <Loading /> : id ? <DeliveryView key={id} id={id} onBack={() => setParams({})} onOpen={(d) => setParams({ l: d })} /> : <DeliveryHome onOpen={(d) => setParams({ l: d })} />}
    </Layout>
  );
}

/* ---------- Accueil : photographier un bon, commandes attendues, dernières livraisons ---------- */
function DeliveryHome({ onOpen }: { onOpen: (id: string) => void }) {
  const toast = useToast();
  const qc = useQueryClient();
  const suppliers = useSuppliers();
  const orders = useOrders();
  const list = useDeliveries();
  const can = useCan();
  const [supplier, setSupplier] = useState('');
  const [busy, setBusy] = useState(false);
  const [sent, setSent] = useState('');
  const expected = (orders.data ?? []).filter((o) => o.status === 'sent');

  // Une facture papier ou reçue autrement (0046) : la base la lit, puis elle entre dans la liste comme un bon.
  async function addInvoice(file: File) {
    setBusy(true);
    setSent('');
    try {
      let mime = file.type;
      let data: string;
      if (mime === 'application/pdf') {
        if (file.size > 4_000_000) throw new Error('PDF trop lourd (4 Mo au plus) : saisis la facture à la main.');
        data = await fileB64(file);
      } else {
        const ph = await photoB64(file);
        mime = ph.mime;
        data = ph.data;
      }
      const { data: r, error } = await supabase.rpc('invoice_upload', { p_name: file.name || 'Facture', p_mime: mime, p_data: data });
      if (error) throw error;
      const { status: st, error: err } = r as { status: string; error?: string };
      setSent(st === 'duplicate' ? 'Cette facture a déjà été reçue : rien de plus.'
        : st === 'error' ? `La facture n'a pas pu être lue : ${err ?? ''}`
        : st === 'new' && err ? `Facture gardée, pas encore lue : ${err}`
        : "Facture envoyée : l'appli la lit. Elle arrive dans « À finir » d'ici une à deux minutes, puis entre en stock toute seule.");
      await qc.invalidateQueries({ queryKey: ['invoices'] });
    } catch (e) {
      toast(frError(e), 'bad');
    } finally {
      setBusy(false);
    }
  }

  async function open(order: string | null, file?: File) {
    setBusy(true);
    try {
      const { data, error } = await supabase.rpc('delivery_open', { p_supplier: order ? null : supplier || null, p_supplier_name: '', p_order: order });
      if (error) throw error;
      const d = data as Delivery;
      if (file) {
        const ph = await photoB64(file);
        const r = await supabase.rpc('delivery_add_photo', { p_id: d.id, p_mime: ph.mime, p_data: ph.data });
        if (r.error) throw r.error;
        // La lecture part tout de suite ; la page suit son avancement.
        await supabase.rpc('delivery_scan', { p_id: d.id });
      }
      await qc.invalidateQueries({ queryKey: ['deliveries'] });
      onOpen(d.id);
    } catch (e) {
      toast(frError(e), 'bad');
    } finally {
      setBusy(false);
    }
  }

  if (list.data === null) {
    return <div className="list"><p className="empty err">Les livraisons attendent la mise à jour 0029 de la base : le gérant doit l'exécuter dans Supabase.</p></div>;
  }
  const drafts = (list.data ?? []).filter((d) => d.status === 'draft');
  const done = (list.data ?? []).filter((d) => d.status === 'done');
  return (
    <>
      <div className="hero" data-testid="delivery-start">
        <p>Une livraison arrive ?</p>
        <p className="big" style={{ fontSize: 22 }}>Photographie le bon de livraison</p>
        <p>C'est tout : l'appli lit le bon (numéro, date, quantités, prix, lots), met le stock à jour et le compare à la commande. Le gérant est prévenu s'il manque quelque chose.</p>
        <label className="btn" style={{ position: 'relative' }}>
          {busy ? <Spinner /> : <><Icon name="cam" />Photographier le bon</>}
          <input id="bl-photo" type="file" accept="image/*" capture="environment" disabled={busy}
            style={{ position: 'absolute', inset: 0, opacity: 0, cursor: 'pointer' }}
            onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) void open(null, f); }} />
        </label>
      </div>
      <Field label="Fournisseur (facultatif)" hint="Sinon, l'appli le lit sur le bon.">
        <select className="in" id="bl-supplier" value={supplier} onChange={(e) => setSupplier(e.target.value)}>
          <option value="">Lu sur le bon</option>
          {(suppliers.data ?? []).filter((s) => s.active).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
        </select>
      </Field>
      <button type="button" className="btn block" disabled={busy} onClick={() => void open(null)}>Saisir sans photo</button>
      {can('stocks') && (
        <>
          <label className="btn block" style={{ position: 'relative' }} data-testid="invoice-add">
            <Icon name="doc" />Ajouter une facture (PDF ou photo)
            <input id="invoice-file" type="file" accept="application/pdf,image/*" disabled={busy}
              style={{ position: 'absolute', inset: 0, opacity: 0, cursor: 'pointer' }}
              onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) void addInvoice(f); }} />
          </label>
          {sent && <p className="note" data-invoice-sent>{sent}</p>}
          <p className="note">Les factures reçues par e-mail arrivent toutes seules. Ce qu'un bon de livraison a déjà fait entrer ne compte pas deux fois.</p>
        </>
      )}

      {expected.length > 0 && (
        <Section title="Commandes attendues">
          <div className="list">
            {expected.map((o) => (
              <button type="button" className="row" key={o.id} data-expected={o.suppliers?.name} disabled={busy} onClick={() => void open(o.id)}>
                <span className="grow"><span className="t">{o.suppliers?.name ?? 'Fournisseur'}</span>
                  <span className="sub">{o.order_lines.length} produit{o.order_lines.length > 1 ? 's' : ''} · envoyée {o.sent_at ? `le ${fmtDate(o.sent_at)}` : ''}</span></span>
                <span className="end"><span className="pill info">Réceptionner</span><span className="chev"><Icon name="chev" size={18} /></span></span>
              </button>
            ))}
          </div>
        </Section>
      )}
      {drafts.length > 0 && (
        <Section title="À finir">
          <div className="list">
            {drafts.map((d) => {
              const auto = d.auto_off === false && (d.scan_status === 'pending' || !!d.auto_after);
              return (
                <button type="button" className="row" key={d.id} data-delivery={d.supplier_name || 'Livraison'} data-kind={d.doc_kind ?? 'bon'} onClick={() => onOpen(d.id)}>
                  <span className="grow"><span className="t">{d.doc_kind === 'facture' ? 'Facture · ' : ''}{d.supplier_name || 'Fournisseur à préciser'}</span>
                    <span className="sub">{d.doc_kind === 'facture' ? 'Reçue' : 'Commencée'} {fmtDayLong(d.created_at)} à {fmtTime(d.created_at)}{d.scan_status === 'pending' ? ' · lecture en cours' : auto ? ' · se valide toute seule' : ''}</span></span>
                  <span className="end">{auto ? <span className="pill info">En cours</span> : <span className="pill warn">À valider</span>}<span className="chev"><Icon name="chev" size={18} /></span></span>
                </button>
              );
            })}
          </div>
        </Section>
      )}
      <Section title="Dernières livraisons">
        <div className="list">
          {list.isLoading && <p className="empty"><Spinner /></p>}
          {!list.isLoading && done.length === 0 && <p className="empty">Aucune livraison réceptionnée pour l'instant.</p>}
          {done.map((d) => {
            // Un nouveau produit ajouté à la mercuriale n'est pas un écart : il se compte à part.
            const gaps = d.issues.filter((i) => i.kind !== 'new').length;
            const added = d.issues.length - gaps;
            return (
              <button type="button" className="row" key={d.id} data-delivery={d.supplier_name || 'Livraison'} data-kind={d.doc_kind ?? 'bon'} onClick={() => onOpen(d.id)}>
                <span className="grow"><span className="t">{d.doc_kind === 'facture' ? 'Facture · ' : ''}{d.supplier_name || 'Fournisseur'}</span>
                  <span className="sub">{d.received_at ? `${fmtDayLong(d.received_at)} à ${fmtTime(d.received_at)}` : ''}{d.bl_number ? (d.doc_kind === 'facture' ? ` · n° ${d.bl_number}` : ` · BL ${d.bl_number}`) : ''}{d.auto && d.doc_kind !== 'facture' ? " · d'après la photo" : ''}{d.invoice_id ? ' · facturé' : ''}{added ? ` · ${added} nouveau${added > 1 ? 'x' : ''} produit${added > 1 ? 's' : ''}` : ''}</span></span>
                <span className="end">
                  {d.ok === false ? <span className="pill bad">Problème</span> : gaps > 0 ? <span className="pill warn">{gaps} écart{gaps > 1 ? 's' : ''}</span> : <span className="pill ok">Conforme</span>}
                  <span className="chev"><Icon name="chev" size={18} /></span>
                </span>
              </button>
            );
          })}
        </div>
      </Section>
    </>
  );
}

/* ---------- Une livraison : photos, lecture, lignes, contrôle, validation ---------- */
function DeliveryView({ id, onBack, onOpen }: { id: string; onBack: () => void; onOpen: (id: string) => void }) {
  const toast = useToast();
  const qc = useQueryClient();
  const can = useCan();
  const products = useProducts();
  const merc = useMercProducts();
  const q = useQuery({
    queryKey: ['delivery', id],
    queryFn: async () => {
      const cur = qc.getQueryData<Delivery>(['delivery', id]);
      // Pendant la lecture, chaque passage relève la réponse si elle est arrivée.
      const { data, error } = await supabase.rpc(cur?.scan_status === 'pending' ? 'delivery_scan_poll' : 'delivery_get', { p_id: id });
      if (error) throw error;
      return data as Delivery;
    },
    // Pendant la lecture, toutes les 2,5 s ; pendant le compte à rebours, la base peut valider d'elle-même.
    refetchInterval: (query) => {
      const x = query.state.data as Delivery | undefined;
      if (x?.scan_status === 'pending') return 2500;
      return x && autoState(x) === 'armed' ? 15_000 : false;
    },
  });
  const d = q.data;
  const [lines, setLines] = useState<DeliveryLine[]>([]);
  const [meta, setMeta] = useState({ bl_number: '', bl_date: '', bl_total_ht: '' });
  const [dirty, setDirty] = useState(false);
  const [ok, setOk] = useState('oui');
  const [temp, setTemp] = useState('');
  const [note, setNote] = useState('');
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState('');
  const [notice, setNotice] = useState('');
  const [editing, setEditing] = useState<number | 'new' | null>(null);
  const [page, setPage] = useState<{ n: number; src: string; pdf: boolean } | null>(null);
  const [linkTo, setLinkTo] = useState('');
  const [confirmDrop, setConfirmDrop] = useState(false);
  const [fixing, setFixing] = useState<number | null>(null);
  const stamp = d ? `${d.scan_status}|${d.lines.length}|${d.status}|${d.pages}|${d.lines.map((l) => `${l.quantity}${l.product_id}${l.skip}${l.unit}${l.unit_issue ?? ''}${l.stocked ?? ''}`).join()}|${d.invoice_id ?? ''}|${(d.bons ?? []).length}` : '';
  const wasDraft = useRef(false);

  // Ce que la base renvoie (lecture du bon, enregistrement) remplace la saisie tant qu'elle n'a pas été modifiée.
  useEffect(() => {
    if (!d || dirty) return;
    setLines(d.lines.map((l) => ({ ...l, quantity: l.quantity === null ? null : Number(l.quantity), unit_price: l.unit_price === null ? null : Number(l.unit_price), ordered: l.ordered === null ? null : Number(l.ordered) })));
    setMeta({ bl_number: d.bl_number, bl_date: d.bl_date ?? '', bl_total_ht: str(d.bl_total_ht) });
    if (d.status === 'done') { setOk(d.ok === false ? 'non' : 'oui'); setTemp(str(d.temp)); setNote(d.note); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [stamp]);

  // Validée par la base pendant que la page est ouverte : le stock et les commandes ont changé.
  useEffect(() => {
    if (!d) return;
    if (d.status === 'done' && wasDraft.current) {
      void qc.invalidateQueries({ queryKey: ['products'] });
      void qc.invalidateQueries({ queryKey: ['orders'] });
      void qc.invalidateQueries({ queryKey: ['deliveries'] });
      void qc.invalidateQueries({ queryKey: ['merc'] });
    }
    wasDraft.current = d.status === 'draft';
  }, [d?.status, qc]); // eslint-disable-line react-hooks/exhaustive-deps

  const prodMap = useMemo(() => new Map((products.data ?? []).map((p) => [p.id, p])), [products.data]);
  if (q.isLoading) return <Loading />;
  if (q.error || !d) return <div className="list"><p className="empty err">{frError(q.error)}</p></div>;
  const draft = d.status === 'draft';
  const bill = d.doc_kind === 'facture';
  const doc = bill ? 'la facture' : 'le bon';
  const auto = autoState(d);
  const editable = draft && !auto;
  // Après la réception (0041) : corriger une ligne pendant 7 jours, noter le contrôle pendant 2 jours.
  const age = d.received_at ? Date.now() - Date.parse(d.received_at) : Infinity;
  const fixable = !draft && d.auto_off !== undefined && age < 7 * 86400_000;
  const reportable = !draft && d.auto_off !== undefined && age < 2 * 86400_000;
  const today = serviceDay();
  const total = linesTotal(lines);
  const blTotal = num(meta.bl_total_ht);
  const unmatched = lines.filter((l) => !l.skip && !l.product_id && !l.merc_key && !isNewLine(l) && (l.quantity ?? 0) > 0).length;
  const newOnes = lines.filter((l) => isNewLine(l) && (l.quantity ?? 0) > 0).length;
  const toCheck = lines.filter((l) => unitPending(l) && (l.quantity ?? 0) > 0).length;
  const edit = (i: number, patch: Partial<DeliveryLine>) => { setDirty(true); setLines((a) => a.map((l, j) => (j === i ? { ...l, ...patch } : l))); };

  async function refresh() {
    setDirty(false);
    await qc.invalidateQueries({ queryKey: ['delivery', id] });
    await qc.invalidateQueries({ queryKey: ['deliveries'] });
  }

  async function scan() {
    setBusy('scan');
    setNotice('');
    const { data, error } = await supabase.rpc('delivery_scan', { p_id: id });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    const r = data as { status: string; message?: string };
    if (r.status !== 'pending') setNotice(r.message ?? 'Lecture impossible : saisis les lignes à la main.');
    await refresh();
  }

  async function addPhoto(e: ChangeEvent<HTMLInputElement>) {
    const f = e.target.files?.[0];
    e.target.value = '';
    if (!f) return;
    setBusy('photo');
    try {
      const ph = await photoB64(f);
      const { error } = await supabase.rpc('delivery_add_photo', { p_id: id, p_mime: ph.mime, p_data: ph.data });
      if (error) throw error;
      setBusy('');
      // Une page de plus : le bon est relu en entier, si personne n'a encore corrigé les lignes.
      if (!dirty) await scan();
      else await refresh();
    } catch (x) {
      setBusy('');
      toast(frError(x), 'bad');
    }
  }

  async function showPage(n: number) {
    const { data } = await supabase.rpc('delivery_photo', { p_id: id, p_page: n });
    const p = data as { mime: string; data: string } | null;
    if (!p) return;
    if (p.mime !== 'application/pdf') return setPage({ n, src: `data:${p.mime};base64,${p.data}`, pdf: false });
    // Une facture en PDF (0046) : ouverte depuis un fichier en mémoire, que l'iPhone sait afficher.
    const bytes = Uint8Array.from(atob(p.data), (c) => c.charCodeAt(0));
    setPage({ n, src: URL.createObjectURL(new Blob([bytes], { type: 'application/pdf' })), pdf: true });
  }

  // Relier ou détacher un bon et une facture (0046, accès Stocks) : le stock suit.
  async function link(bon: string, invoice: string | null) {
    setBusy('link');
    const { error } = await supabase.rpc('delivery_link', { p_bon: bon, p_invoice: invoice });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    setLinkTo('');
    await qc.invalidateQueries({ queryKey: ['products'] });
    await refresh();
    toast(invoice ? 'Bon relié à la facture : le stock ne compte plus deux fois' : 'Bon détaché de la facture, stock mis à jour');
  }

  async function removePage(n: number) {
    const { error } = await supabase.rpc('delivery_remove_photo', { p_id: id, p_page: n });
    if (error) return toast(frError(error), 'bad');
    setPage(null);
    await refresh();
  }

  const payload = () => lines.map((l) => ({
    // Une ligne à vérifier garde l'unité du bon : la base la redemande tant que personne n'a indiqué la quantité.
    label: l.label, product_id: l.product_id, merc_key: l.merc_key, quantity: l.quantity, unit: shownUnit(l), unit_price: l.unit_price,
    lot: l.lot, use_by: l.use_by, ordered: l.ordered, skip: l.skip, source: l.source,
    new_product: !!l.new_product, new_name: l.new_name ?? '', new_category: l.new_category ?? '', new_piece_g: l.new_piece_g ?? null,
    packs: l.packs ?? null, pack_name: l.pack_name ?? '', pack_size: l.pack_size ?? null, unit_ok: !!l.unit_ok,
    line_total: l.line_total ?? null,
  }));
  const metaPayload = () => ({ bl_number: meta.bl_number, bl_date: meta.bl_date, bl_total_ht: meta.bl_total_ht });

  async function save(silent = false) {
    if (lines.some((l) => l.quantity !== null && (Number.isNaN(l.quantity) || l.quantity < 0))) { setErr('Vérifie les quantités.'); return false; }
    const { error } = await supabase.rpc('delivery_save', { p_id: id, p_lines: payload(), p_meta: metaPayload() });
    if (error) { setErr(frError(error)); return false; }
    if (!silent) toast('Brouillon enregistré');
    await refresh();
    return true;
  }

  async function validate() {
    setErr('');
    const t = num(temp);
    if (t !== null && Number.isNaN(t)) return setErr('Vérifie la température.');
    setBusy('validate');
    if (!(await save(true))) return setBusy('');
    const { error } = await supabase.rpc('delivery_validate', { p_id: id, p_ok: ok === 'oui', p_temp: t, p_note: note });
    setBusy('');
    if (error) return setErr(frError(error));
    await qc.invalidateQueries({ queryKey: ['products'] });
    await qc.invalidateQueries({ queryKey: ['orders'] });
    await qc.invalidateQueries({ queryKey: ['tasks'] });
    await qc.invalidateQueries({ queryKey: ['merc'] });   // nouveaux produits de la mercuriale (0042)
    await refresh();
    toast(bill ? 'Facture entrée en stock' : 'Livraison réceptionnée, stock mis à jour');
  }

  // Réception automatique : « Valider maintenant » (force), ou la fin du compte à rebours.
  async function finish(force: boolean) {
    setBusy('finish');
    const { data, error } = await supabase.rpc('delivery_finish', { p_id: id, p_force: force });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    const r = data as Delivery;
    qc.setQueryData(['delivery', id], r);
    if (r.status === 'done') {
      await qc.invalidateQueries({ queryKey: ['products'] });
      await qc.invalidateQueries({ queryKey: ['orders'] });
      await qc.invalidateQueries({ queryKey: ['deliveries'] });
      toast('Livraison réceptionnée, stock mis à jour');
    }
  }

  async function hold() {
    setBusy('hold');
    const { data, error } = await supabase.rpc('delivery_hold', { p_id: id });
    setBusy('');
    if (error) return toast(frError(error), 'bad');
    qc.setQueryData(['delivery', id], data as Delivery);
  }

  async function report() {
    setErr('');
    const t = num(temp);
    if (t !== null && Number.isNaN(t)) return setErr('Vérifie la température.');
    setBusy('report');
    const { data, error } = await supabase.rpc('delivery_report', { p_id: id, p_ok: ok === 'oui', p_temp: t, p_note: note });
    setBusy('');
    if (error) return setErr(frError(error));
    qc.setQueryData(['delivery', id], data as Delivery);
    await qc.invalidateQueries({ queryKey: ['deliveries'] });
    await qc.invalidateQueries({ queryKey: ['orders'] });
    toast(ok === 'oui' ? 'Contrôle enregistré' : 'Problème signalé au gérant');
  }

  async function fixed(r: Delivery) {
    setFixing(null);
    qc.setQueryData(['delivery', id], r);
    await qc.invalidateQueries({ queryKey: ['products'] });
    await qc.invalidateQueries({ queryKey: ['orders'] });
    await qc.invalidateQueries({ queryKey: ['deliveries'] });
    toast('Ligne corrigée, stock mis à jour');
  }

  async function drop() {
    const { error } = await supabase.rpc('delivery_delete', { p_id: id });
    if (error) return toast(frError(error), 'bad');
    await qc.invalidateQueries({ queryKey: ['deliveries'] });
    toast('Réception abandonnée');
    onBack();
  }

  function pick(p: Picked) {
    setDirty(true);
    const patch = { product_id: p.product_id, merc_key: p.product_id ? null : p.merc_key, product_name: p.product_id ? p.name : null, merc_name: p.product_id ? null : p.name, product_unit: p.unit, merc_unit: p.unit, new_product: false, ref_price: null, ref_from: null, product_unit_size: null, product_unit_name: null };
    if (editing === 'new') setLines((a) => [...a, { label: '', quantity: null, unit: p.unit, unit_price: null, lot: '', use_by: null, ordered: null, skip: false, source: 'manual', ...patch }]);
    else if (typeof editing === 'number') edit(editing, { ...patch, skip: false });
    setEditing(null);
  }

  return (
    <div className="form delivery" data-status={d.status}>
      <button type="button" className="link" style={{ alignSelf: 'flex-start' }} onClick={onBack}>Toutes les livraisons</button>
      <p className="lead" data-kind={d.doc_kind ?? 'bon'}>{bill ? 'Facture · ' : ''}{d.supplier_name || 'Livraison'}{d.order_id ? ' · commande de l\'appli' : ''}</p>
      {!draft && (bill ? (
        <p className="note" data-done>
          <span className="pill ok">Entrée en stock</span>{' '}
          {d.auto ? "toute seule, d'après la facture" : `par ${d.received_by_name ?? "l'équipe"}`}{d.received_at ? `, ${fmtDayLong(d.received_at)} à ${fmtTime(d.received_at)}` : ''}.
        </p>
      ) : (
        <p className="note" data-done>
          {d.ok === false ? <span className="pill bad">Problème signalé</span> : <span className="pill ok">Réceptionnée</span>}{' '}
          {d.auto ? "toute seule, d'après la photo de " : 'par '}{d.received_by_name ?? "l'équipe"}{d.received_at ? `, ${fmtDayLong(d.received_at)} à ${fmtTime(d.received_at)}` : ''}{d.temp !== null ? ` · ${str(d.temp)} °C` : ''}.
          {d.note ? ` ${d.note}` : ''}
        </p>
      ))}
      {auto === 'armed' && <AutoPanel d={d} fetchedAt={q.dataUpdatedAt} busy={!!busy} onFinish={(force) => void finish(force)} onHold={() => void hold()} />}
      {draft && !auto && d.auto_error && (
        <p className="err" data-auto="error">La réception ne s'est pas faite toute seule : {d.auto_error} Vérifie les lignes, puis touche « Valider la réception ».</p>
      )}
      {!draft && d.issues.length > 0 && (
        <div className="list" data-testid="delivery-issues">
          {d.issues.map((i, k) => (
            <div className="row" key={k} data-issue={i.kind}>
              <span className="drive-ico"><Icon name={i.kind === 'new' ? 'plus' : 'alert'} size={18} /></span>
              <span className="grow"><span className="t">{i.product || (bill ? 'Facture' : 'Bon de livraison')}</span><span className="sub">{i.text}</span></span>
            </div>
          ))}
        </div>
      )}

      {!draft && (bill || d.invoice || (d.link_options ?? []).length > 0) && (
        <LinkPanel d={d} bill={bill} canLink={can('stocks')} busy={!!busy} linkTo={linkTo} setLinkTo={setLinkTo} onLink={(b, i) => void link(b, i)} onOpen={onOpen} />
      )}

      <Section title={bill ? '1. La facture' : '1. Le bon de livraison'}>
        <div className="acts" style={{ alignItems: 'center' }}>
          {Array.from({ length: d.pages }, (_, k) => (
            <button type="button" className="btn sm" key={k} onClick={() => void showPage(k + 1)}><Icon name="doc" size={16} />{bill && d.pages === 1 ? 'Voir la facture' : `Page ${k + 1}`}</button>
          ))}
          {draft && !bill && (
            <label className="btn sm" style={{ position: 'relative' }}>
              {busy === 'photo' ? <Spinner /> : <><Icon name="cam" size={16} />{d.pages ? 'Ajouter une page' : 'Photographier le bon'}</>}
              <input id="bl-page" type="file" accept="image/*" capture="environment" disabled={!!busy} onChange={(e) => void addPhoto(e)}
                // Une page de plus pendant le compte à rebours : la validation attend la nouvelle lecture.
                onClick={() => { if (auto === 'armed') void supabase.rpc('delivery_wait', { p_id: id }); }}
                style={{ position: 'absolute', inset: 0, opacity: 0, cursor: 'pointer' }} />
            </label>
          )}
        </div>
        {d.scan_status === 'pending' && (
          <p className="note" data-scan="pending"><Spinner /> Lecture {bill ? 'de la facture' : 'du bon'} en cours… (de 10 à 40 secondes){auto === 'reading' ? ". Tu peux fermer l'appli : la réception se fera toute seule." : ''}</p>
        )}
        {auto === 'reading' && (
          <button type="button" className="link" style={{ alignSelf: 'flex-start' }} disabled={!!busy} onClick={() => void hold()}>Je préfère vérifier moi-même avant de valider</button>
        )}
        {d.scan_status === 'error' && <p className="err" data-scan="error">{scanErrorText(d.scan_error)}</p>}
        {d.scan_status === 'done' && <p className="note" data-scan="done">{bill ? 'Facture lue' : 'Bon lu'}{editable ? ' : vérifie chaque ligne avant de valider.' : '.'}{d.scan_note ? ` Remarque : ${d.scan_note}` : ''}</p>}
        {notice && <p className="note" data-scan="unavailable">{notice}</p>}
        {!notice && draft && d.pages > 0 && d.scan_status === 'none' && <p className="note">Le bon n'a pas encore été lu : touche « Lire le bon », ou ajoute les produits livrés à la main.</p>}
        {editable && d.pages > 0 && d.scan_status !== 'pending' && (
          <button type="button" className="btn sm" style={{ alignSelf: 'flex-start' }} disabled={!!busy} onClick={() => void scan()}>
            {busy === 'scan' ? <Spinner /> : `${d.scan_status === 'none' ? 'Lire' : 'Relire'} ${doc}`}
          </button>
        )}
        <div className="two">
          <Field label={bill ? 'N° de la facture' : 'N° du bon'}><input className="in" id="bl-number" value={meta.bl_number} readOnly={!editable} onChange={(e) => { setDirty(true); setMeta((m) => ({ ...m, bl_number: e.target.value })); }} /></Field>
          <Field label={bill ? 'Date de la facture' : 'Date du bon'}><input className="in" id="bl-date" type="date" value={meta.bl_date} readOnly={!editable} onChange={(e) => { setDirty(true); setMeta((m) => ({ ...m, bl_date: e.target.value })); }} /></Field>
        </div>
        <Field label={bill ? 'Total HT de la facture' : 'Total HT du bon'} hint={`Total des lignes : ${euro(total)}`}>
          <input className="in num" id="bl-total" inputMode="decimal" value={meta.bl_total_ht} readOnly={!editable} onChange={(e) => { setDirty(true); setMeta((m) => ({ ...m, bl_total_ht: e.target.value })); }} />
        </Field>
        {blTotal !== null && !Number.isNaN(blTotal) && total > 0 && Math.abs(blTotal - total) > 1 && <p className="note" data-total-gap><span className="pill warn">Total</span> Le total {bill ? 'de la facture' : 'du bon'} ne correspond pas aux lignes : une ligne manque ou une quantité est fausse.</p>}
      </Section>

      <Section title={`2. ${bill ? 'Ce qui est facturé' : 'Ce qui est livré'} (${lines.length})`}>
        <div className="list" data-testid="delivery-lines">
          {lines.length === 0 && <p className="empty">{d.pages ? 'Aucune ligne pour l\'instant.' : 'Photographie le bon, ou ajoute les produits livrés.'}</p>}
          {lines.map((l, i) => {
            const name = lineName(l);
            const p = l.product_id ? prodMap.get(l.product_id) : undefined;
            // 0044 : le prix comparé est le dernier payé (sinon la mercuriale), donné par la base pour chaque ligne.
            const ref = l.ref_price ?? (p?.last_price || p?.unit_price || null);
            const flags = lineFlags(l, today, ref, !!d.order_id, !!auto);
            // Une facture validée : ce que la ligne a fait entrer, quand un bon en avait déjà apporté une partie (0046) ;
            // un bon validé après l'inventaire : la ligne d'un produit déjà compté (0050).
            const st = !draft ? stockedText(l, bill) : null;
            if (st) flags.push(st);
            return (
              <div className="row wrap" key={i} data-line={name || l.label}>
                <div className="grow">
                  <span className="t">{name || (editable || !l.label ? <span style={{ color: editable ? 'var(--bad)' : undefined }}>{editable ? 'Produit à choisir' : 'Ligne du bon'}</span> : l.label)}</span>
                  <span className="sub">{[l.label && name && l.label.toLowerCase() !== name.toLowerCase() ? `Sur le bon : ${l.label}` : !name && editable ? l.label : '',
                    isNewLine(l) && l.new_category ? l.new_category : '',
                    l.unit_price !== null ? `${euro(l.unit_price)} HT${ref && flags.some((f) => f.text.startsWith('Prix')) ? ` (${l.ref_from === 'bon' ? 'dernier bon' : l.ref_from === 'fiche' ? 'fiche' : 'mercuriale'} : ${euro(ref)})` : ''}` : '', l.lot ? `lot ${l.lot}` : '', l.merc_key && !l.product_id ? 'sera suivi en stock' : ''].filter(Boolean).join(' · ')}</span>
                  {flags.length > 0 && <span className="sub" style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 4 }}>{flags.map((f) => <span key={f.text} className={`pill ${f.tone}`} data-flag={f.text}>{f.text}</span>)}</span>}
                  {unitPending(l) && <span className="sub" data-unit-issue>{l.unit_issue}</span>}
                </div>
                <div className="end">
                  {editable && unitPending(l) ? (
                    // L'unité du bon n'est pas celle du stock : la quantité s'indique dans la fiche de la ligne.
                    <>
                      <span className="sub num" data-raw-qty>{l.quantity === null ? '–' : fmtQty(l.quantity)} {l.unit}</span>
                      <button type="button" className="btn sm pri" aria-label={`Vérifier la ligne ${name || l.label}`} onClick={() => setEditing(i)}>Vérifier</button>
                    </>
                  ) : (
                    <>
                      <input className="in qty num" inputMode="decimal" aria-label={`Quantité reçue de ${name || l.label}`} value={l.quantity === null ? '' : str(l.quantity)} readOnly={!editable}
                        onChange={(e) => edit(i, { quantity: num(e.target.value), line_total: null })} placeholder={l.ordered !== null ? fmtQty(l.ordered) : '0'} />
                      <span className="sub" style={{ minWidth: 34 }}>{shownUnit(l)}</span>
                    </>
                  )}
                  {editable && !unitPending(l) && <button type="button" className="btn sm" aria-label={`Modifier la ligne ${name || l.label}`} onClick={() => setEditing(i)}><Icon name="cog" size={16} /></button>}
                  {fixable && l.id && <button type="button" className="btn sm" aria-label={`Corriger la ligne ${name || l.label}`} onClick={() => setFixing(i)}><Icon name="cog" size={16} /></button>}
                </div>
              </div>
            );
          })}
        </div>
        {editable && <button type="button" className="btn sm" style={{ alignSelf: 'flex-start' }} onClick={() => setEditing('new')}><Icon name="plus" size={16} />Ajouter un produit</button>}
        {fixable && <p className="note">Une ligne mal lue ? Touche sa roue pour la corriger : le stock et la commande suivent.</p>}
        {editable && unmatched > 0 && <p className="note"><span className="pill bad">{unmatched}</span> ligne{unmatched > 1 ? 's' : ''} sans produit : touche la roue pour choisir le produit de la mercuriale, coche « nouveau produit », ou marque « pas suivi en stock » (transport, consigne…).</p>}
        {editable && toCheck > 0 && <p className="note" data-unit-pending={toCheck}><span className="pill bad">{toCheck}</span> ligne{toCheck > 1 ? 's' : ''} à vérifier : le bon ne compte pas dans l'unité du stock (colis, poids…). Touche « Vérifier » et indique ce qui est arrivé ; le contenu d'un colis est retenu pour la prochaine fois.</p>}
        {draft && newOnes > 0 && <p className="note" data-new-products={newOnes}><span className="pill info">{newOnes}</span> nouveau{newOnes > 1 ? 'x' : ''} produit{newOnes > 1 ? 's' : ''} : à la validation, {newOnes > 1 ? 'ils entrent' : 'il entre'} en stock et dans la mercuriale (en bas de Saveurs Nomades, avec le prix du bon). Le gérant remplit les allergènes.</p>}
      </Section>

      {reportable && !bill && (
        <Section title="Le contrôle">
          <div className="two">
            <Field label="Marchandise conforme ?">
              <select className="in" id="rec-ok" value={ok} onChange={(e) => setOk(e.target.value)}>
                <option value="oui">Oui</option>
                <option value="non">Non, il y a un problème</option>
              </select>
            </Field>
            <Field label="Température (°C)" hint="Produits frais ou surgelés.">
              <input className="in" id="rec-temp" inputMode="decimal" value={temp} onChange={(e) => setTemp(e.target.value)} />
            </Field>
          </div>
          <Field label="Note" hint="Manquant, casse, produit refusé…">
            <input className="in" id="rec-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={300} />
          </Field>
          {err && <p className="err" role="alert">{err}</p>}
          <button type="button" className="btn" style={{ alignSelf: 'flex-start' }} disabled={!!busy} onClick={() => void report()}>{busy === 'report' ? <Spinner /> : 'Enregistrer le contrôle'}</button>
          <p className="note">Un problème signalé ici prévient le gérant.</p>
        </Section>
      )}

      {editable && bill && (
        <Section title="3. Entrer en stock">
          {err && <p className="err" role="alert">{err}</p>}
          <div className="acts">
            <button type="button" className="btn" disabled={!!busy} onClick={() => void save()}>Enregistrer</button>
            <button type="button" className="btn pri" disabled={!!busy || d.scan_status === 'pending'} onClick={() => void validate()}>{busy === 'validate' ? <Spinner /> : 'Entrer en stock'}</button>
          </div>
          <p className="note">À la validation, la facture est reliée à ses bons de livraison : le stock n'augmente que de ce que les bons n'ont pas déjà fait entrer.</p>
          {confirmDrop ? (
            <div className="acts">
              <button type="button" className="btn" onClick={() => setConfirmDrop(false)}>Garder</button>
              <button type="button" className="btn no" onClick={() => void drop()}>Retirer cette facture</button>
            </div>
          ) : <button type="button" className="link" style={{ alignSelf: 'flex-start' }} onClick={() => setConfirmDrop(true)}>Retirer (pas des marchandises, ou déjà comptée)</button>}
        </Section>
      )}

      {editable && !bill && (
        <Section title="3. Le contrôle">
          <div className="two">
            <Field label="Marchandise conforme ?">
              <select className="in" id="rec-ok" value={ok} onChange={(e) => setOk(e.target.value)}>
                <option value="oui">Oui</option>
                <option value="non">Non, il y a un problème</option>
              </select>
            </Field>
            <Field label="Température (°C)" hint="Produits frais ou surgelés.">
              <input className="in" id="rec-temp" inputMode="decimal" value={temp} onChange={(e) => setTemp(e.target.value)} />
            </Field>
          </div>
          <Field label="Note" hint="Manquant, casse, produit refusé…">
            <input className="in" id="rec-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={300} />
          </Field>
          {err && <p className="err" role="alert">{err}</p>}
          <div className="acts">
            <button type="button" className="btn" disabled={!!busy} onClick={() => void save()}>Enregistrer</button>
            <button type="button" className="btn pri" disabled={!!busy || d.scan_status === 'pending'} onClick={() => void validate()}>{busy === 'validate' ? <Spinner /> : 'Valider la réception'}</button>
          </div>
          <p className="note">À la validation, le stock de chaque produit augmente de la quantité reçue, la commande est close et le gérant est prévenu des écarts.</p>
          {confirmDrop ? (
            <div className="acts">
              <button type="button" className="btn" onClick={() => setConfirmDrop(false)}>Garder</button>
              <button type="button" className="btn no" onClick={() => void drop()}>Abandonner cette réception</button>
            </div>
          ) : <button type="button" className="link" style={{ alignSelf: 'flex-start' }} onClick={() => setConfirmDrop(true)}>Abandonner (commencée par erreur)</button>}
        </Section>
      )}

      {fixing !== null && lines[fixing] && (
        <FixSheet line={lines[fixing]} products={products.data ?? []} merc={merc.data ?? []} onDone={(r) => void fixed(r)} onClose={() => setFixing(null)} />
      )}
      {editing !== null && (editing === 'new' || lines[editing]) && (
        editing === 'new'
          ? <ProductPicker title="Ajouter un produit livré" products={products.data ?? []} merc={merc.data ?? []} onPick={pick} onClose={() => setEditing(null)} />
          : <LineSheet line={lines[editing]} products={products.data ?? []} merc={merc.data ?? []}
              onChange={(patch) => edit(editing, patch)} onPick={pick}
              onRemove={() => { setDirty(true); setLines((a) => a.filter((_, j) => j !== editing)); setEditing(null); }} onClose={() => setEditing(null)} />
      )}
      {page && (
        <Sheet title={page.pdf ? 'Facture' : `${bill ? 'Facture' : 'Bon de livraison'} · page ${page.n}`} onClose={() => { if (page.pdf) URL.revokeObjectURL(page.src); setPage(null); }}>
          {page.pdf ? (
            <>
              <iframe className="pdf" src={page.src} title="Facture" />
              <a className="btn block" href={page.src} target="_blank" rel="noopener">Ouvrir le PDF</a>
            </>
          ) : <img className="poster" src={page.src} alt={`${bill ? 'Facture' : 'Bon de livraison'}, page ${page.n}`} />}
          {editable && !bill && <button type="button" className="btn no block" onClick={() => void removePage(page.n)}>Retirer cette page</button>}
        </Sheet>
      )}
    </div>
  );
}

/* ---------- Une facture et ses bons de livraison (0046) ---------- */
function LinkPanel({ d, bill, canLink, busy, linkTo, setLinkTo, onLink, onOpen }: {
  d: Delivery; bill: boolean; canLink: boolean; busy: boolean; linkTo: string; setLinkTo: (v: string) => void;
  onLink: (bon: string, invoice: string | null) => void; onOpen: (id: string) => void;
}) {
  const options = d.link_options ?? [];
  const label = (x: { bl_number: string; bl_date: string | null }, word: string) => `${word}${x.bl_number ? ` n° ${x.bl_number}` : ''}${x.bl_date ? ` du ${fmtDate(x.bl_date)}` : ''}`;
  return (
    <Section title={bill ? 'Les bons de livraison de cette facture' : 'La facture'}>
      <div className="list" data-testid="delivery-links">
        {bill && (d.bons ?? []).length === 0 && <p className="empty">Aucun bon de livraison relié : tout ce qui est sur la facture est entré en stock.</p>}
        {bill && (d.bons ?? []).map((b) => (
          <div className="row" key={b.id} data-bon={b.bl_number || b.id}>
            <button type="button" className="grow link-row" onClick={() => onOpen(b.id)}>
              <span className="t">{label(b, 'Bon')}</span>
              <span className="sub">{[linkHowText(b.link_how), b.received_at ? `reçu ${fmtDayLong(b.received_at)}` : ''].filter(Boolean).join(' · ')}</span>
            </button>
            {canLink && <span className="end"><button type="button" className="btn sm" disabled={busy} onClick={() => onLink(b.id, null)}>Retirer</button></span>}
          </div>
        ))}
        {!bill && d.invoice && (
          <div className="row" data-invoice={d.invoice.bl_number || d.invoice.id}>
            <button type="button" className="grow link-row" onClick={() => onOpen(d.invoice!.id)}>
              <span className="t">{label(d.invoice, 'Facture')}</span>
              <span className="sub">{[linkHowText(d.link_how), 'ce bon ne compte pas deux fois'].filter(Boolean).join(' · ')}</span>
            </button>
            {canLink && <span className="end"><button type="button" className="btn sm" disabled={busy} onClick={() => onLink(d.id, null)}>Détacher</button></span>}
          </div>
        )}
        {!bill && !d.invoice && <p className="empty">Pas encore de facture reliée.</p>}
      </div>
      {canLink && options.length > 0 && (bill || !d.invoice) && (
        <div className="acts" style={{ alignItems: 'flex-end' }}>
          <Field label={bill ? 'Relier un autre bon' : 'Relier à une facture'}>
            <select className="in" id="link-to" value={linkTo} onChange={(e) => setLinkTo(e.target.value)}>
              <option value="">Choisir…</option>
              {options.map((o) => <option key={o.id} value={o.id}>{label(o, bill ? 'Bon' : 'Facture')}</option>)}
            </select>
          </Field>
          <button type="button" className="btn" disabled={busy || !linkTo} onClick={() => (bill ? onLink(linkTo, d.id) : onLink(d.id, linkTo))}>Relier</button>
        </div>
      )}
      <p className="note">{bill
        ? "Ce qu'un bon a déjà fait entrer ne compte pas deux fois : la facture n'ajoute que le reste. Un bon oublié ? Relie-le ici."
        : 'Relié à sa facture, ce bon ne compte pas deux fois : la facture n\'ajoute que ce que le bon n\'a pas apporté.'}</p>
    </Section>
  );
}

/* ---------- Réception automatique : le compte à rebours ---------- */
function AutoPanel({ d, fetchedAt, busy, onFinish, onHold }: {
  d: Delivery; fetchedAt: number; busy: boolean; onFinish: (force: boolean) => void; onHold: () => void;
}) {
  const deadline = fetchedAt + (d.auto_in ?? 0) * 1000;
  const [now, setNow] = useState(() => Date.now());
  const fired = useRef(0);
  useEffect(() => {
    const t = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(t);
  }, []);
  const left = Math.max(0, Math.ceil((deadline - now) / 1000));
  // L'heure est venue : la base valide (une fois par échéance ; la tâche de chaque minute le fait aussi, appli fermée).
  useEffect(() => {
    if (left > 0 || fired.current === deadline) return;
    fired.current = deadline;
    onFinish(false);
  }, [left, deadline, onFinish]);
  return (
    <div className="hero" data-auto="armed" role="status">
      <p>Bon lu : la réception se valide toute seule</p>
      <p className="big" style={{ fontSize: 22 }} data-auto-left>{left > 0 ? `dans ${fmtLeft(left)}` : 'maintenant…'}</p>
      <p>Le stock sera mis à jour et la livraison comparée à la commande. Une autre page du bon ? Ajoute-la maintenant. Tu peux fermer l'appli.</p>
      <div className="acts">
        <button type="button" className="btn" disabled={busy} onClick={() => onFinish(true)}>Valider maintenant</button>
        <button type="button" className="btn" disabled={busy} onClick={onHold}>Je vérifie d'abord</button>
      </div>
    </div>
  );
}

/* ---------- Après la réception : corriger une ligne mal lue ---------- */
function FixSheet({ line, products, merc, onDone, onClose }: {
  line: DeliveryLine; products: Product[]; merc: MercProduct[]; onDone: (d: Delivery) => void; onClose: () => void;
}) {
  const [qty, setQty] = useState(str(line.quantity));
  const [picked, setPicked] = useState<Picked | null>(null);
  const [skip, setSkip] = useState(line.skip && !line.unmatched);
  const [choosing, setChoosing] = useState(false);
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const name = picked?.name ?? lineName(line);
  const unit = picked?.unit ?? lineUnit(line);

  async function save() {
    const n = num(qty);
    if (n === null || Number.isNaN(n) || n < 0) return setErr('Vérifie la quantité.');
    setBusy(true);
    const { data, error } = await supabase.rpc('delivery_fix_line', {
      p_line: line.id, p_quantity: n, p_product: picked?.product_id ?? null,
      p_merc_key: picked && !picked.product_id ? picked.merc_key : null, p_skip: skip,
    });
    setBusy(false);
    if (error) return setErr(frError(error));
    onDone(data as Delivery);
  }

  if (choosing) return <ProductPicker title="Quel produit ?" products={products} merc={merc} onPick={(p) => { setPicked(p); setSkip(false); setChoosing(false); }} onClose={() => setChoosing(false)} />;
  return (
    <Sheet title={`Corriger : ${name || line.label || 'ligne du bon'}`} onClose={onClose}>
      <div className="form">
        {line.label && <p className="note">Sur le bon : « {line.label} »</p>}
        <Field label={`Quantité reçue${unit ? ` (${unit})` : ''}`}>
          <input className="in num" id="fix-qty" inputMode="decimal" value={qty} onChange={(e) => setQty(e.target.value)} />
        </Field>
        <button type="button" className="btn block" id="fix-product" onClick={() => setChoosing(true)}>{name ? `Produit : ${name} (changer)` : 'Choisir le produit dans la mercuriale'}</button>
        <label className="row" style={{ padding: 0, gap: 10 }}>
          <input id="fix-skip" type="checkbox" checked={skip} onChange={(e) => setSkip(e.target.checked)} style={{ width: 22, height: 22, flex: 'none' }} />
          <span className="grow"><span className="t">Pas suivi en stock</span><span className="sub">Transport, consigne, produit refusé : la ligne ne compte plus dans le stock.</span></span>
        </label>
        {err && <p className="err" role="alert">{err}</p>}
        <button type="button" className="btn pri block" disabled={busy} onClick={() => void save()}>{busy ? <Spinner /> : 'Enregistrer la correction'}</button>
        <p className="note">Le stock et la commande suivent la correction ; le gérant voit les écarts mis à jour.</p>
      </div>
    </Sheet>
  );
}

/* ---------- Une ligne : produit, prix, lot, date limite ---------- */
function LineSheet({ line, products, merc, onChange, onPick, onRemove, onClose }: {
  line: DeliveryLine; products: Product[]; merc: MercProduct[];
  onChange: (patch: Partial<DeliveryLine>) => void; onPick: (p: Picked) => void; onRemove: () => void; onClose: () => void;
}) {
  const [choosing, setChoosing] = useState(false);
  const name = lineName(line);
  const linked = !!(line.product_id || line.merc_key);
  const categories = useMemo(() => [...new Set(merc.map((m) => m.category).filter(Boolean))].sort((a, b) => a.localeCompare(b, 'fr')), [merc]);
  if (choosing) return <ProductPicker title="Quel produit ?" products={products} merc={merc} onPick={(p) => { setChoosing(false); onPick(p); }} onClose={() => setChoosing(false)} />;
  return (
    <Sheet title={name || line.label || 'Ligne du bon'} onClose={onClose}>
      <div className="form">
        {line.label && <p className="note">Sur le bon : « {line.label} »</p>}
        {unitPending(line) && <UnitCheck line={line} onApply={(patch) => { onChange(patch); onClose(); }} />}
        <button type="button" className="btn block" id="line-product" onClick={() => setChoosing(true)}>{linked ? `Produit : ${name} (changer)` : 'Choisir le produit dans la mercuriale'}</button>
        {!linked && (
          <label className="row" style={{ padding: 0, gap: 10 }}>
            <input id="line-new" type="checkbox" checked={!!line.new_product}
              onChange={(e) => onChange({ new_product: e.target.checked, skip: e.target.checked ? false : line.skip, new_name: line.new_name || (e.target.checked ? line.label : '') })}
              style={{ width: 22, height: 22, flex: 'none' }} />
            <span className="grow"><span className="t">Nouveau produit</span><span className="sub">Pas dans la mercuriale : il y est ajouté à la validation (en bas de Saveurs Nomades, avec le prix du bon).</span></span>
          </label>
        )}
        {!linked && line.new_product && (
          <>
            <Field label="Nom dans la mercuriale" hint="Court et clair, comme les autres produits : « Burrata 125 g ».">
              <input className="in" id="line-new-name" value={line.new_name ?? ''} maxLength={120} onChange={(e) => onChange({ new_name: e.target.value })} />
            </Field>
            <div className="two">
              <Field label="Catégorie">
                <select className="in" id="line-new-category" value={categories.find((c) => c.toLowerCase() === (line.new_category ?? '').toLowerCase()) ?? ''} onChange={(e) => onChange({ new_category: e.target.value })}>
                  <option value="">À choisir plus tard</option>
                  {categories.map((c) => <option key={c} value={c}>{c}</option>)}
                </select>
              </Field>
              <Field label="Unité d'achat">
                <select className="in" id="line-new-unit" value={MERC_UNITS.includes(line.unit as never) ? line.unit : ''} onChange={(e) => onChange({ unit: e.target.value })}>
                  {!MERC_UNITS.includes(line.unit as never) && <option value="">{line.unit || '—'}</option>}
                  {MERC_UNITS.map((u) => <option key={u} value={u}>{u}</option>)}
                </select>
              </Field>
            </div>
          </>
        )}
        <div className="two">
          <Field label={`Prix unitaire HT${shownUnit(line) ? ` (par ${shownUnit(line)})` : ''}`}>
            <input className="in num" id="line-price" inputMode="decimal" value={str(line.unit_price)} onChange={(e) => onChange({ unit_price: num(e.target.value), line_total: null })} />
          </Field>
          <Field label="Lot"><input className="in" id="line-lot" value={line.lot} onChange={(e) => onChange({ lot: e.target.value })} maxLength={60} /></Field>
        </div>
        <Field label="Date limite (DLC ou DDM)">
          <input className="in" id="line-use-by" type="date" value={line.use_by ?? ''} onChange={(e) => onChange({ use_by: e.target.value || null })} />
        </Field>
        <label className="row" style={{ padding: 0, gap: 10 }}>
          <input id="line-skip" type="checkbox" checked={line.skip} onChange={(e) => onChange({ skip: e.target.checked, new_product: e.target.checked ? false : line.new_product })} style={{ width: 22, height: 22, flex: 'none' }} />
          <span className="grow"><span className="t">Pas suivi en stock</span><span className="sub">Transport, consigne, remise : la ligne reste sur le bon, sans toucher au stock.</span></span>
        </label>
        <button type="button" className="btn pri block" onClick={onClose}>OK</button>
        <button type="button" className="btn no block" onClick={onRemove}>Retirer cette ligne</button>
      </div>
    </Sheet>
  );
}

/* ---------- Une ligne dont l'unité ne colle pas : la quantité dans l'unité du stock (0043) ---------- */
function UnitCheck({ line, onApply }: { line: DeliveryLine; onApply: (patch: Partial<DeliveryLine>) => void }) {
  const ask = unitAsk(line);
  const isNew = !line.product_id && !line.merc_key;
  const [target, setTarget] = useState<string>(isNew ? (MERC_UNITS.includes(line.unit as never) ? line.unit : 'pièce') : lineUnit(line));
  const [count, setCount] = useState(str(ask.count));
  const [size, setSize] = useState(str(ask.size));
  // 0044 : une ligne déjà dans l'unité du stock (chiffres à vérifier) part de la quantité lue ; le total HT de la ligne
  // (celui du bon) donne le prix, quelle que soit la quantité indiquée.
  const sameUnit = prodKey(line.unit || '') === prodKey(target || '');
  const [qty, setQty] = useState(sameUnit && line.quantity !== null ? str(line.quantity) : '');
  const firstTotal = line.line_total != null && line.line_total > 0 ? line.line_total : line.unit_price !== null && line.quantity ? Math.round(line.unit_price * line.quantity * 100) / 100 : null;
  const [lineTotal, setLineTotal] = useState(str(firstTotal));
  const [err, setErr] = useState('');
  const n = num(count);
  const s = num(size);
  const lt = lineTotal.trim() === '' ? null : num(lineTotal);
  const qv = num(qty);
  const priceNow = ask.mode === 'qty' && lt !== null && !Number.isNaN(lt) && qv !== null && !Number.isNaN(qv) && qv > 0 ? lt / qv : null;
  const many = plural(target || 'unité', 2);
  const total = ask.mode === 'pack' && n !== null && s !== null && n > 0 && s > 0 ? Math.round(n * s * 1000) / 1000 : null;

  function apply() {
    if (ask.mode === 'pack') {
      if (n === null || Number.isNaN(n) || n <= 0) return setErr(`Indique le nombre de ${plural(ask.word, 2)}.`);
      if (s === null || Number.isNaN(s) || s <= 0) return setErr(`Indique combien de ${many} il y a par ${ask.word}.`);
      return onApply(resolveUnit(line, n * s, target, { count: n, size: s, name: ask.word }));
    }
    const q = num(qty);
    if (q === null || Number.isNaN(q) || q < 0) return setErr(`Indique la quantité reçue en ${many}.`);
    if (lt !== null && (Number.isNaN(lt) || lt < 0)) return setErr('Vérifie le total HT de la ligne.');
    onApply(resolveUnit(line, q, target, undefined, lt));
  }

  return (
    <div className="form" data-testid="unit-check" style={{ border: '1px solid var(--line-strong)', borderRadius: 12, padding: 12 }}>
      <p className="note"><span className="pill bad">Unité à vérifier</span> {line.unit_issue}</p>
      {isNew && (
        <Field label="Unité d'achat du nouveau produit">
          <select className="in" id="line-unit-target" value={target} onChange={(e) => setTarget(e.target.value)}>
            {MERC_UNITS.map((u) => <option key={u} value={u}>{u}</option>)}
          </select>
        </Field>
      )}
      {ask.mode === 'pack' ? (
        <div className="two">
          <Field label={`Nombre de ${plural(ask.word, 2)}`}>
            <input className="in num" id="line-pack-count" inputMode="decimal" value={count} onChange={(e) => { setErr(''); setCount(e.target.value); }} />
          </Field>
          <Field label={`${cap(many)} par ${ask.word}`} hint={`1 si le stock compte déjà en ${plural(ask.word, 2)}.`}>
            <input className="in num" id="line-pack-size" inputMode="decimal" value={size} onChange={(e) => { setErr(''); setSize(e.target.value); }} />
          </Field>
        </div>
      ) : (
        <div className="two">
          <Field label={`Quantité reçue (${many})`}>
            <input className="in num" id="line-unit-qty" inputMode="decimal" value={qty} onChange={(e) => { setErr(''); setQty(e.target.value); }} />
          </Field>
          <Field label="Total HT de la ligne" hint="Le montant écrit sur le bon pour ce produit.">
            <input className="in num" id="line-unit-total" inputMode="decimal" value={lineTotal} onChange={(e) => { setErr(''); setLineTotal(e.target.value); }} />
          </Field>
        </div>
      )}
      {priceNow !== null && <p className="note" data-unit-price>Soit {priceNow.toLocaleString('fr-FR', { style: 'currency', currency: 'EUR', minimumFractionDigits: 2, maximumFractionDigits: priceNow < 1 ? 3 : 2 })} HT par {target || 'unité'}.</p>}
      {total !== null && <p className="note" data-unit-total>Soit {fmtQty(total)} {plural(target, total)} en stock. Le contenu d'un {ask.word} est retenu pour ce produit.</p>}
      {err && <p className="err" role="alert">{err}</p>}
      <button type="button" className="btn pri block" id="line-unit-ok" onClick={apply}>C'est bon</button>
    </div>
  );
}
