import { useState, type FormEvent } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Link } from 'react-router-dom';
import { Field, Loading, Section, Sheet, Spinner, useToast } from './ui';
import { useQuickLinks, useRefresh } from '../lib/data';
import { cronsOff, linksToText, parseLinks, sqlEditorUrl, sqlUrl, toInstall, UPDATES, type InstallState } from '../lib/install';
import { frError, supabase, url as projectUrl } from '../lib/supabase';

/** Administration : les mises à jour de la base livrées avec l'appli, et celles qui restent à coller dans Supabase. */
export function InstallAdmin() {
  const toast = useToast();
  const st = useQuery({
    queryKey: ['install'],
    queryFn: async (): Promise<InstallState> => {
      const { data, error } = await supabase.rpc('install_check', { p_items: UPDATES.map(({ id, fn, has }) => ({ id, fn, has: has ?? null })) });
      // La mise à jour qui permet de vérifier n'est pas encore là : c'est la seule qu'on puisse nommer.
      if (error && (error.code === 'PGRST202' || error.code === '42883')) return { missing: ['0050'], crons: null };
      if (error) throw error;
      return data as InstallState;
    },
  });
  const missing = toInstall(st.data?.missing ?? []);
  const next = missing[0];
  const off = cronsOff(st.data?.crons ?? null);
  // Le texte est chargé d'avance : sur iPhone, la copie doit partir au moment où l'on touche le bouton.
  const sql = useQuery({
    queryKey: ['install', 'sql', next?.file],
    enabled: !!next,
    staleTime: Infinity,
    queryFn: async () => {
      const r = await fetch(sqlUrl(next!.file));
      if (!r.ok) throw new Error(`Texte introuvable (${r.status}).`);
      return r.text();
    },
  });
  async function copy() {
    if (!sql.data) return;
    try {
      await navigator.clipboard.writeText(sql.data);
      toast('Copié. Colle-le dans Supabase, puis touche Run.');
    } catch {
      toast('Copie impossible ici : ouvre cette page sur ton ordinateur.', 'bad');
    }
  }
  return (
    <Section title="Mises à jour de la base" right={<button type="button" className="link" disabled={st.isFetching} onClick={() => void st.refetch()}>Vérifier la base</button>}>
      {st.isLoading ? <Loading /> : st.error ? <div className="list"><p className="empty err">{frError(st.error)}</p></div> : (
        <div className="list" data-testid="installation" data-missing={missing.map((x) => x.id).join(',')}>
          {!next && (
            <div className="row wrap">
              <div className="grow"><span className="t">Tout est installé</span><span className="sub">Les {UPDATES.length} mises à jour livrées sont en place. La dernière : {UPDATES[UPDATES.length - 1].label.toLowerCase()} ({UPDATES[UPDATES.length - 1].id}).</span></div>
              <div className="end"><span className="pill ok">À jour</span></div>
            </div>
          )}
          {missing.map((x, i) => (
            <div className="row wrap" key={x.id} data-update={x.id}>
              <div className="grow">
                <span className="t">{x.label}</span>
                <span className="sub">Mise à jour {x.id}{i > 0 ? ', après la précédente' : ''}</span>
                {i === 0 && sql.error && <span className="sub err">Le texte ne se charge pas : vérifie la connexion, puis touche « Vérifier la base ».</span>}
              </div>
              <div className="end">
                {i === 0 ? (
                  <>
                    <button type="button" className="btn sm pri" disabled={!sql.data} onClick={() => void copy()}>{sql.isLoading ? <Spinner /> : 'Copier'}</button>
                    <a className="btn sm" href={sqlEditorUrl(projectUrl)} target="_blank" rel="noreferrer">Ouvrir Supabase</a>
                  </>
                ) : <span className="pill warn">À installer</span>}
              </div>
            </div>
          ))}
          {off.length > 0 && (
            <div className="row wrap" data-testid="crons-off">
              <div className="grow"><span className="t">Tâches automatiques coupées</span><span className="sub">{off.join(', ')}. Elles se planifient avec l'extension pg_cron et les boutons de cet écran (E-mails, Caisse automatique).</span></div>
              <div className="end"><span className="pill warn">À voir</span></div>
            </div>
          )}
        </div>
      )}
      {next && <p className="note">Touche « Copier », ouvre Supabase, colle dans la page vide, touche « Run », puis reviens ici et touche « Vérifier la base ». Une mise à jour à la fois, dans l'ordre.</p>}
    </Section>
  );
}

/** Administration : les liens du gérant, un par ligne. */
export function LinksAdmin() {
  const [open, setOpen] = useState(false);
  const links = useQuickLinks(true);
  if (!links.data) return null;
  const n = links.data.length;
  return (
    <Section title="Mes accès" right={<button type="button" className="link" onClick={() => setOpen(true)} data-testid="links-edit">Régler mes accès</button>}>
      <div className="list">
        <div className="row">
          <div className="grow"><span className="t">{n ? `${n} lien${n > 1 ? 's' : ''} sur ton écran Aujourd'hui` : 'Aucun lien'}</span><span className="sub">{n ? links.data.map((l) => l.label).join(', ') : 'Fichiers, banque, site : tout ce que tu ouvres chaque semaine, en un geste.'}</span></div>
        </div>
      </div>
      <p className="note">Toi seul les vois.</p>
      {open && <LinksSheet text={linksToText(links.data)} onClose={() => setOpen(false)} />}
    </Section>
  );
}

function LinksSheet({ text: old, onClose }: { text: string; onClose: () => void }) {
  const toast = useToast();
  const refresh = useRefresh();
  const [text, setText] = useState(old);
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  async function save(e: FormEvent) {
    e.preventDefault();
    const { links, error: bad } = parseLinks(text);
    if (bad) return setErr(bad);
    setBusy(true);
    const { error } = await supabase.rpc('quick_links_save', { p_links: links });
    setBusy(false);
    if (error) return setErr(frError(error));
    await refresh('links');
    toast('Accès enregistrés');
    onClose();
  }
  return (
    <Sheet title="Mes accès" onClose={onClose}>
      <form className="form" onSubmit={save}>
        <Field label="Un accès par ligne" hint="Le nom, une barre, puis le lien. L'ordre des lignes est celui de l'écran.">
          <textarea className="in" id="links-text" rows={12} value={text} onChange={(e) => setText(e.target.value)} placeholder={'Banque | https://…\nMercuriale | https://…'} spellCheck={false} autoCapitalize="off" />
        </Field>
        {err && <p className="err" role="alert">{err}</p>}
        <button className="btn pri block" disabled={busy}>{busy ? <Spinner /> : 'Enregistrer'}</button>
      </form>
    </Sheet>
  );
}

/** Aujourd'hui, gérant seulement : ses liens, juste sous la carte du jour. */
export function MyLinks() {
  const links = useQuickLinks(true).data;
  if (!links) return null;
  return (
    <Section title="Mes accès" right={<Link className="link" to="/reglages">Régler</Link>}>
      {links.length > 0
        ? <div className="chips" data-testid="mes-acces">{links.map((l) => <a className="chip" key={l.label + l.url} href={l.url} target="_blank" rel="noreferrer">{l.label}</a>)}</div>
        : <p className="note">Ajoute ici tes fichiers, ta banque et ton site, dans Administration.</p>}
    </Section>
  );
}
