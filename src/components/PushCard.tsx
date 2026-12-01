import { useCallback, useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { frError } from '../lib/supabase';
import { askLater, askedRecently, disablePush, enablePush, pushState, testPush, type PushState } from '../lib/push';
import { Section, useToast } from './ui';

/** L'état des notifications de cet appareil, relu à la demande. */
export function usePushState() {
  const [state, setState] = useState<PushState | null>(null);
  const reload = useCallback(() => { pushState().then(setState, () => setState('unsupported')); }, []);
  useEffect(reload, [reload]);
  return [state, reload] as const;
}

/** Mon compte : activer, essayer ou couper les notifications sur cet appareil. */
export function PushSettings() {
  const [state, reload] = usePushState();
  const [busy, setBusy] = useState(false);
  const toast = useToast();
  const act = async (run: () => Promise<unknown>, done: string) => {
    setBusy(true);
    try {
      await run();
      toast(done);
    } catch (e) {
      toast(frError(e), 'bad');
    }
    setBusy(false);
    reload();
  };
  if (state === null) return null;
  return (
    <div className="stack" data-push={state}>
      {state === 'on' && <p className="note">Activées sur cet appareil : tu es prévenu quand ton planning est publié ou qu'il change.</p>}
      {state === 'off' && <p className="note">Reçois une notification sur cet appareil quand ton planning est publié ou qu'il change.</p>}
      {state === 'needs-install' && (
        <p className="note">Sur iPhone et iPad, les notifications ne marchent qu'avec l'appli installée sur l'écran d'accueil (iOS 16.4 ou plus récent). <Link to="/installer">Installer l'appli</Link>, puis ouvre-la depuis l'écran d'accueil et reviens ici.</p>
      )}
      {state === 'denied' && <p className="note">Les notifications sont bloquées pour l'appli. Sur iPhone : Réglages, Notifications, Nuba, puis « Autoriser les notifications ». Ensuite, reviens ici.</p>}
      {state === 'unsupported' && <p className="note">Cet appareil ne reçoit pas les notifications de l'appli. Tu reçois toujours l'e-mail quand ton planning change.</p>}
      <div className="acts">
        {state === 'off' && <button type="button" className="btn pri" disabled={busy} onClick={() => void act(enablePush, 'Notifications activées')}>Activer les notifications</button>}
        {state === 'on' && (
          <>
            <button type="button" className="btn" disabled={busy} onClick={() => void act(async () => { if (!(await testPush())) throw new Error("Ce téléphone n'a pas pu être inscrit. Touche « Désactiver », puis « Activer les notifications »."); }, 'Notification d\'essai envoyée')}>Envoyer un essai</button>
            <button type="button" className="btn" disabled={busy} onClick={() => void act(disablePush, 'Notifications coupées sur cet appareil')}>Désactiver</button>
          </>
        )}
      </div>
    </div>
  );
}

/** Aujourd'hui : proposer une fois par semaine d'activer les notifications. */
export function PushInvite() {
  const [state, reload] = usePushState();
  const [hidden, setHidden] = useState(askedRecently);
  const [busy, setBusy] = useState(false);
  const toast = useToast();
  if (hidden || state !== 'off') return null;
  return (
    <Section title="Active les notifications">
      <div className="stack" data-testid="push-invite">
      <p className="note">Tu seras prévenu sur ce téléphone dès que ton planning est publié ou qu'il change.</p>
      <div className="acts">
        <button type="button" className="btn pri" disabled={busy} onClick={async () => {
          setBusy(true);
          try {
            await enablePush();
            toast('Notifications activées');
          } catch (e) {
            toast(frError(e), 'bad');
          }
          setBusy(false);
          reload();
        }}>Activer</button>
        <button type="button" className="btn" onClick={() => { askLater(); setHidden(true); }}>Plus tard</button>
      </div>
      </div>
    </Section>
  );
}
