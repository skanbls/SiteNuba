// Fonction Edge « push » de Nuba Gestion : envoie les notifications de l'appli sur les téléphones (Web Push).
//
// À installer une seule fois dans Supabase : Edge Functions, « Deploy a new function », « Via Editor »,
// nom « push », coller ce fichier en entier, Deploy ; puis, dans ses réglages (Details), couper
// « Verify JWT with legacy secret » (ancien nom : « Enforce JWT verification ») : la clé publique de l'appli
// n'est pas un jeton JWT. Ce réglage peut se remettre seul après un Deploy : le vérifier à chaque fois.
// Aucune clé à recopier : l'adresse du projet et sa clé de service sont fournies par Supabase (la nouvelle clé
// « secret » d'abord, l'ancienne « service_role » sinon),
// et les clés de signature (VAPID) sont créées au premier appel et gardées dans le coffre de la base.
//
// Chaque appel envoie ce qui attend dans la file `push_outbox` de la base, puis rend la clé publique.
// L'appeler sans raison ne fait rien d'autre : il n'y a rien à protéger.

declare const Deno: { serve: (h: (r: Request) => Promise<Response>) => void; env: { get: (k: string) => string | undefined } } | undefined;

const enc = new TextEncoder();
type Bytes = Uint8Array<ArrayBuffer>;

export function b64u(b: ArrayBuffer | Uint8Array): string {
  const bytes = b instanceof Uint8Array ? b : new Uint8Array(b);
  let s = '';
  for (const x of bytes) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function fromB64u(s: string): Bytes {
  const t = s.replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(t + '='.repeat((4 - (t.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

export function concat(...parts: Bytes[]): Bytes {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let i = 0;
  for (const p of parts) { out.set(p, i); i += p.length; }
  return out;
}

async function hmac(key: Bytes, data: Bytes): Promise<Bytes> {
  const k = await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', k, data));
}

/** Une paire de clés VAPID : la publique (brute, base64url) et la privée (JWK en texte). */
export async function makeVapidKeys(): Promise<{ publicKey: string; privateJwk: string }> {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']) as CryptoKeyPair;
  const raw = await crypto.subtle.exportKey('raw', pair.publicKey);
  const jwk = await crypto.subtle.exportKey('jwk', pair.privateKey);
  return { publicKey: b64u(raw), privateJwk: JSON.stringify({ kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y, d: jwk.d }) };
}

/** En-tête Authorization VAPID (RFC 8292) pour un abonnement : jeton signé valable 12 heures. */
export async function vapidHeader(endpoint: string, publicKey: string, privateJwk: string, subject: string, now = Date.now()): Promise<string> {
  const header = b64u(enc.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
  const claims = b64u(enc.encode(JSON.stringify({ aud: new URL(endpoint).origin, exp: Math.floor(now / 1000) + 12 * 3600, sub: subject })));
  const key = await crypto.subtle.importKey('jwk', { ...JSON.parse(privateJwk), ext: true }, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(`${header}.${claims}`));
  return `vapid t=${header}.${claims}.${b64u(sig)}, k=${publicKey}`;
}

/**
 * Chiffre un message pour un abonnement (RFC 8291, « aes128gcm ») : ce que le téléphone saura seul déchiffrer.
 * `salt` et `local` ne servent qu'aux tests.
 */
export async function encryptPayload(payload: string, p256dh: string, auth: string, salt?: Bytes, local?: CryptoKeyPair): Promise<Bytes> {
  const uaPublic = fromB64u(p256dh);
  const authSecret = fromB64u(auth);
  const as = local ?? await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']) as CryptoKeyPair;
  const asPublic = new Uint8Array(await crypto.subtle.exportKey('raw', as.publicKey));
  const uaKey = await crypto.subtle.importKey('raw', uaPublic, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey }, as.privateKey, 256));
  const prkKey = await hmac(authSecret, shared);
  const ikm = await hmac(prkKey, concat(enc.encode('WebPush: info\0'), uaPublic, asPublic, new Uint8Array([1])));
  const s = salt ?? crypto.getRandomValues(new Uint8Array(16));
  const prk = await hmac(s, ikm);
  const cek = (await hmac(prk, concat(enc.encode('Content-Encoding: aes128gcm\0'), new Uint8Array([1])))).slice(0, 16);
  const nonce = (await hmac(prk, concat(enc.encode('Content-Encoding: nonce\0'), new Uint8Array([1])))).slice(0, 12);
  const key = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const cipher = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, key, concat(enc.encode(payload), new Uint8Array([2]))));
  const rs = new Uint8Array([0, 0, 16, 0]);   // 4096
  return concat(s, rs, new Uint8Array([asPublic.length]), asPublic, cipher);
}

export interface PushItem { id: number; endpoint: string; p256dh: string; auth: string; payload: unknown }
export interface PushKeys { public_key: string; private_jwk: string; subject: string }
export interface PushResult { id: number; status: number; error: string }

/** Envoie une notification ; ne lève jamais d'erreur. */
export async function sendOne(item: PushItem, keys: PushKeys, fetchFn: typeof fetch = fetch): Promise<PushResult> {
  try {
    const body = await encryptPayload(JSON.stringify(item.payload), item.p256dh, item.auth);
    const r = await fetchFn(item.endpoint, {
      method: 'POST',
      headers: {
        Authorization: await vapidHeader(item.endpoint, keys.public_key, keys.private_jwk, keys.subject),
        'Content-Encoding': 'aes128gcm',
        'Content-Type': 'application/octet-stream',
        TTL: '86400',
        Urgency: 'normal',
      },
      body,
    });
    return { id: item.id, status: r.status, error: r.ok ? '' : (await r.text().catch(() => '')).slice(0, 300) };
  } catch (e) {
    return { id: item.id, status: 0, error: String((e as Error)?.message ?? e).slice(0, 300) };
  }
}

/**
 * Les clés de service que Supabase donne à la fonction : la nouvelle clé « secret » d'abord (SUPABASE_SECRET_KEYS,
 * un dictionnaire JSON), l'ancienne « service_role » ensuite (désactivée dans certains projets).
 */
export function serviceKeys(get: (k: string) => string | undefined): string[] {
  const out: string[] = [];
  const add = (v: unknown) => { if (typeof v === 'string' && v.trim() && !out.includes(v.trim())) out.push(v.trim()); };
  try {
    const j = JSON.parse(get('SUPABASE_SECRET_KEYS') ?? '');
    if (j && typeof j === 'object' && !Array.isArray(j)) { add(j.default); Object.values(j).forEach(add); }
  } catch { /* pas de nouvelles clés */ }
  add(get('SUPABASE_SECRET_KEY'));
  add(get('SUPABASE_SERVICE_ROLE_KEY'));
  return out;
}

/** Une clé « sb_… » se met seulement dans « apikey » ; l'ancienne clé (un jeton) aussi dans « Authorization ». */
export const keyHeaders = (key: string): Record<string, string> =>
  key.startsWith('sb_') ? { apikey: key } : { apikey: key, Authorization: `Bearer ${key}` };

/** Un appel : crée les clés s'il le faut, envoie la file, rend compte à la base. */
export async function run(env: { url: string; serviceKey: string | string[] }, fetchFn: typeof fetch = fetch) {
  const svc = (Array.isArray(env.serviceKey) ? env.serviceKey : [env.serviceKey]).filter(Boolean);
  let k = 0;
  const rpc = async (name: string, args: Record<string, unknown> = {}) => {
    if (!svc.length) throw new Error(`${name} : aucune clé de service fournie par Supabase`);
    for (;;) {
      const r = await fetchFn(`${env.url.replace(/\/$/, '')}/rest/v1/rpc/${name}`, {
        method: 'POST',
        headers: { ...keyHeaders(svc[k]), 'Content-Type': 'application/json' },
        body: JSON.stringify(args),
      });
      // Une clé refusée laisse essayer la suivante.
      if ((r.status === 401 || r.status === 403) && k < svc.length - 1) { k++; continue; }
      if (!r.ok) throw new Error(`${name} : ${r.status} ${(await r.text()).slice(0, 200)}`);
      return r.json();
    }
  };
  let keys = await rpc('push_keys') as PushKeys | null;
  if (!keys?.public_key || !keys.private_jwk) {
    const k = await makeVapidKeys();
    await rpc('push_set_keys', { p_public: k.publicKey, p_private: k.privateJwk });
    keys = await rpc('push_keys') as PushKeys;
  }
  const items = (await rpc('push_batch') ?? []) as PushItem[];
  const results: PushResult[] = [];
  for (const it of items) results.push(await sendOne(it, keys, fetchFn));
  if (results.length) await rpc('push_done', { p_results: results });
  return {
    public_key: keys.public_key,
    sent: results.filter((r) => r.status >= 200 && r.status < 300).length,
    failed: results.filter((r) => r.status < 200 || r.status >= 300).length,
  };
}

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

export async function handler(req: Request, env: { url: string; serviceKey: string | string[] }, fetchFn: typeof fetch = fetch): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const out = await run(env, fetchFn);
    return new Response(JSON.stringify({ ok: true, ...out }), { headers: { ...cors, 'Content-Type': 'application/json' } });
  } catch (e) {
    return new Response(JSON.stringify({ ok: false, error: String((e as Error)?.message ?? e) }), { status: 500, headers: { ...cors, 'Content-Type': 'application/json' } });
  }
}

if (typeof Deno !== 'undefined') {
  const D = Deno;
  const env = { url: D.env.get('SUPABASE_URL') ?? '', serviceKey: serviceKeys((k) => D.env.get(k)) };
  D.serve((req) => handler(req, env));
}
