/**
 * Notifications de l'appli sur cet appareil (migration 0033, fonction Edge « push »).
 * Sur iPhone et iPad, elles ne marchent qu'avec l'appli installée sur l'écran d'accueil (iOS 16.4 ou plus).
 */
import { supabase } from './supabase';

export type PushState = 'unsupported' | 'needs-install' | 'denied' | 'off' | 'on';

const isIos = () => /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const isStandalone = () => matchMedia('(display-mode: standalone)').matches || (navigator as unknown as { standalone?: boolean }).standalone === true;
const supported = () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;

export function fromB64u(s: string): Uint8Array<ArrayBuffer> {
  const t = s.replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(t + '='.repeat((4 - (t.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

/** Un nom lisible pour l'appareil : « iPhone », « Android », « Mac »… */
export function deviceName(ua = navigator.userAgent): string {
  if (/iPhone/.test(ua)) return 'iPhone';
  if (/iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1)) return 'iPad';
  if (/Android/.test(ua)) return 'Android';
  if (/Macintosh/.test(ua)) return 'Mac';
  if (/Windows/.test(ua)) return 'Windows';
  return 'Navigateur';
}

/** Le service worker de l'appli, sans attendre indéfiniment. */
async function registration(wait = 10_000): Promise<ServiceWorkerRegistration> {
  const r = await Promise.race([navigator.serviceWorker.ready, new Promise<null>((ok) => setTimeout(() => ok(null), wait))]);
  if (!r) throw new Error("L'appli n'est pas encore prête sur cet appareil : ferme-la, rouvre-la, puis réessaie.");
  return r;
}

export async function pushState(): Promise<PushState> {
  if (!supported()) return isIos() && !isStandalone() ? 'needs-install' : 'unsupported';
  if (Notification.permission === 'denied') return 'denied';
  const reg = await navigator.serviceWorker.getRegistration();
  const sub = await reg?.pushManager.getSubscription();
  if (!sub || Notification.permission !== 'granted') return 'off';
  // Le téléphone se croit inscrit : on vérifie que la base le connaît, et on le réinscrit sinon.
  try {
    await ensureRegistered(sub);
    return 'on';
  } catch {
    return 'off';
  }
}

/** Inscrit dans la base l'abonnement de ce téléphone s'il n'y est pas (ou plus) ; lève l'erreur de la base sinon. */
async function ensureRegistered(sub: PushSubscription): Promise<void> {
  const { data, error } = await supabase.from('push_subscriptions').select('id').eq('endpoint', sub.endpoint).maybeSingle();
  if (error) throw error;
  if (data) return;
  await register(sub);
}

async function register(sub: PushSubscription): Promise<void> {
  const j = sub.toJSON();
  const { error } = await supabase.rpc('push_subscribe', { p_endpoint: j.endpoint, p_p256dh: j.keys?.p256dh, p_auth: j.keys?.auth, p_device: deviceName() });
  if (error) throw error;
}

/** La clé publique de l'appli ; la première fois, la fonction « push » la crée. */
async function publicKey(): Promise<string> {
  const { data, error } = await supabase.rpc('push_public_key');
  if (error) throw error;
  if (data) return data as string;
  const r = await supabase.functions.invoke('push', { body: {} });
  const k = (r.data as { public_key?: string } | null)?.public_key;
  if (r.error || !k) throw new Error("Les notifications ne sont pas encore installées. Préviens le gérant (Administration, Notifications de l'appli).");
  return k;
}

/** Active les notifications sur cet appareil. À appeler depuis un toucher (exigé par iPhone). */
export async function enablePush(): Promise<void> {
  const perm = await Notification.requestPermission();
  if (perm !== 'granted') throw new Error("Les notifications ne sont pas autorisées. Sur iPhone : Réglages, Notifications, Nuba, puis « Autoriser les notifications ».");
  const reg = await registration();
  const key = await publicKey();
  let sub = await reg.pushManager.getSubscription();
  // Abonné avec une autre clé (fonction réinstallée) : on recommence.
  const old = sub?.options?.applicationServerKey;
  if (sub && old && btoa(String.fromCharCode(...new Uint8Array(old))) !== btoa(String.fromCharCode(...fromB64u(key)))) {
    await sub.unsubscribe();
    sub = null;
  }
  sub ??= await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: fromB64u(key) });
  try {
    await register(sub);
  } catch (e) {
    // Pas enregistré dans la base : on ne laisse pas le téléphone se croire inscrit.
    await sub.unsubscribe().catch(() => undefined);
    throw e;
  }
}

export async function disablePush(): Promise<void> {
  const reg = await navigator.serviceWorker.getRegistration();
  const sub = await reg?.pushManager.getSubscription();
  if (!sub) return;
  await supabase.rpc('push_unsubscribe', { p_endpoint: sub.endpoint });
  await sub.unsubscribe();
}

/** Notification d'essai ; si la base ne connaît pas ce téléphone, il est réinscrit d'abord (avec la bonne clé). */
export async function testPush(): Promise<number> {
  const reg = await navigator.serviceWorker.getRegistration();
  const sub = await reg?.pushManager.getSubscription();
  if (sub) {
    const key = await publicKey();
    const old = sub.options?.applicationServerKey;
    const same = !old || btoa(String.fromCharCode(...new Uint8Array(old))) === btoa(String.fromCharCode(...fromB64u(key)));
    if (same) await ensureRegistered(sub);
    else {
      // Abonné avec d'anciennes clés : il faut un nouvel abonnement.
      await sub.unsubscribe();
      await enablePush();
    }
  }
  const { data, error } = await supabase.rpc('push_test');
  if (error) throw error;
  return (data as { queued: number }).queued;
}

const ASK_KEY = 'nuba-push-ask';
/** « Plus tard » sur la carte d'Aujourd'hui : on ne redemande pas avant une semaine. */
export const askLater = () => { try { localStorage.setItem(ASK_KEY, String(Date.now())); } catch { /* mémoire indisponible */ } };
export const askedRecently = () => { try { return Date.now() - Number(localStorage.getItem(ASK_KEY) || 0) < 7 * 86_400_000; } catch { return false; } };
