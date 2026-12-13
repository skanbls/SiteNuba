import { describe, expect, it } from 'vitest';
import { b64u, concat, encryptPayload, fromB64u, handler, keyHeaders, makeVapidKeys, run, serviceKeys, vapidHeader } from '../../supabase/functions/push/index';

/* La fonction Edge « push » : ce que le téléphone reçoit doit se déchiffrer comme le ferait un navigateur. */
const enc = new TextEncoder();
const hmac = async (key: Uint8Array<ArrayBuffer>, data: Uint8Array<ArrayBuffer>) =>
  new Uint8Array(await crypto.subtle.sign('HMAC', await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']), data));

/** Un « téléphone » : sa paire de clés et son secret, comme pushManager.subscribe() les donne. */
async function phone() {
  const pair = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']) as CryptoKeyPair;
  const pub = new Uint8Array(await crypto.subtle.exportKey('raw', pair.publicKey));
  const auth = crypto.getRandomValues(new Uint8Array(16));
  return { pair, p256dh: b64u(pub), auth: b64u(auth) };
}

/** Déchiffrement côté téléphone (RFC 8291), écrit indépendamment du chiffrement. */
async function decrypt(body: Uint8Array<ArrayBuffer>, ua: Awaited<ReturnType<typeof phone>>) {
  const salt = body.slice(0, 16);
  const rs = new DataView(body.buffer, body.byteOffset + 16, 4).getUint32(0);
  const idlen = body[20];
  const asPublic = body.slice(21, 21 + idlen);
  const cipher = body.slice(21 + idlen);
  const asKey = await crypto.subtle.importKey('raw', asPublic, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: asKey }, ua.pair.privateKey, 256));
  const uaPublic = fromB64u(ua.p256dh);
  const prkKey = await hmac(fromB64u(ua.auth), shared);
  const ikm = await hmac(prkKey, concat(enc.encode('WebPush: info\0'), uaPublic, asPublic, new Uint8Array([1])));
  const prk = await hmac(salt, ikm);
  const cek = (await hmac(prk, concat(enc.encode('Content-Encoding: aes128gcm\0'), new Uint8Array([1])))).slice(0, 16);
  const nonce = (await hmac(prk, concat(enc.encode('Content-Encoding: nonce\0'), new Uint8Array([1])))).slice(0, 12);
  const key = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['decrypt']);
  const plain = new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: nonce }, key, cipher));
  expect(plain[plain.length - 1]).toBe(2);   // un seul enregistrement, le dernier
  return { rs, text: new TextDecoder().decode(plain.slice(0, -1)) };
}

describe('fonction push', () => {
  it('chiffre un message que seul le téléphone abonné relit', async () => {
    const ua = await phone();
    const msg = JSON.stringify({ title: 'Ton planning a changé', body: '+ mar. 8 déc., 18:00 – 23:00, Salle', url: '#/planning' });
    const body = await encryptPayload(msg, ua.p256dh, ua.auth);
    const out = await decrypt(body, ua);
    expect(out).toEqual({ rs: 4096, text: msg });
    // Un autre téléphone ne le lit pas.
    const other = await phone();
    await expect(decrypt(body, { ...other, p256dh: ua.p256dh })).rejects.toThrow();
  });

  it('signe le jeton VAPID pour le service du téléphone', async () => {
    const k = await makeVapidKeys();
    expect(fromB64u(k.publicKey)).toHaveLength(65);
    const h = await vapidHeader('https://web.push.apple.com/abc/def', k.publicKey, k.privateJwk, 'https://nuba.example', Date.UTC(2026, 11, 1));
    const m = /^vapid t=([^.]+)\.([^.]+)\.([^,]+), k=(.+)$/.exec(h)!;
    expect(m[4]).toBe(k.publicKey);
    const claims = JSON.parse(new TextDecoder().decode(fromB64u(m[2])));
    expect(claims).toEqual({ aud: 'https://web.push.apple.com', exp: Date.UTC(2026, 11, 1) / 1000 + 12 * 3600, sub: 'https://nuba.example' });
    const pub = await crypto.subtle.importKey('raw', fromB64u(k.publicKey), { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
    const ok = await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, pub, fromB64u(m[3]), enc.encode(`${m[1]}.${m[2]}`));
    expect(ok).toBe(true);
  });

  it('crée les clés au premier appel, envoie la file et rend compte à la base', async () => {
    const ua = await phone();
    const db: { keys: { public_key: string; private_jwk: string; subject: string } | null; done: unknown[]; calls: string[] } = { keys: null, done: [], calls: [] };
    const received: { url: string; headers: Record<string, string>; body: Uint8Array<ArrayBuffer> }[] = [];
    const fakeFetch = (async (input: string | URL | Request, init?: RequestInit) => {
      const url = String(input);
      const json = (v: unknown) => new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } });
      if (url.startsWith('https://projet.supabase.co/rest/v1/rpc/')) {
        const name = url.split('/').pop()!;
        db.calls.push(name);
        expect((init?.headers as Record<string, string>).Authorization).toBe('Bearer cle-service');
        const args = JSON.parse(String(init?.body ?? '{}'));
        if (name === 'push_keys') return json(db.keys);
        if (name === 'push_set_keys') { db.keys = { public_key: args.p_public, private_jwk: args.p_private, subject: 'https://nuba.example' }; return json(true); }
        if (name === 'push_batch') return json([
          { id: 1, endpoint: 'https://push.example/ok', p256dh: ua.p256dh, auth: ua.auth, payload: { title: 'Essai', body: 'Bonjour' } },
          { id: 2, endpoint: 'https://push.example/parti', p256dh: ua.p256dh, auth: ua.auth, payload: { title: 'Essai' } },
        ]);
        if (name === 'push_done') { db.done = args.p_results; return json(null); }
      }
      received.push({ url, headers: init?.headers as Record<string, string>, body: init?.body as Uint8Array<ArrayBuffer> });
      return new Response(url.endsWith('/ok') ? '' : 'gone', { status: url.endsWith('/ok') ? 201 : 410 });
    }) as typeof fetch;

    const out = await run({ url: 'https://projet.supabase.co/', serviceKey: 'cle-service' }, fakeFetch);
    expect(db.calls).toEqual(['push_keys', 'push_set_keys', 'push_keys', 'push_batch', 'push_done']);
    expect(out).toEqual({ public_key: db.keys!.public_key, sent: 1, failed: 1 });
    expect(db.done).toEqual([{ id: 1, status: 201, error: '' }, { id: 2, status: 410, error: 'gone' }]);
    expect(received[0].headers['Content-Encoding']).toBe('aes128gcm');
    expect(received[0].headers.TTL).toBe('86400');
    expect(received[0].headers.Authorization).toMatch(new RegExp(`^vapid t=.+, k=${db.keys!.public_key}$`));
    expect(JSON.parse((await decrypt(received[0].body, ua)).text)).toEqual({ title: 'Essai', body: 'Bonjour' });

    // Au second appel, les clés existent déjà ; une file vide ne rend compte de rien.
    db.calls = [];
    const again = await handler(new Request('https://f/push', { method: 'POST' }), { url: 'https://projet.supabase.co', serviceKey: 'cle-service' },
      (async (i: string | URL | Request, init?: RequestInit) => (String(i).endsWith('push_batch') ? new Response('[]') : fakeFetch(i, init))) as typeof fetch);
    expect(await again.json()).toEqual({ ok: true, public_key: db.keys!.public_key, sent: 0, failed: 0 });
    expect(db.calls).toEqual(['push_keys']);
    expect((await handler(new Request('https://f/push', { method: 'OPTIONS' }), { url: '', serviceKey: '' })).headers.get('Access-Control-Allow-Origin')).toBe('*');
  });

  it('prend la nouvelle clé « secret » d\'abord ; une clé refusée laisse essayer l\'ancienne', async () => {
    const env: Record<string, string> = { SUPABASE_SECRET_KEYS: JSON.stringify({ default: 'sb_secret_x' }), SUPABASE_SERVICE_ROLE_KEY: 'eyJ.y' };
    expect(serviceKeys((k) => env[k])).toEqual(['sb_secret_x', 'eyJ.y']);
    expect(keyHeaders('sb_secret_x')).toEqual({ apikey: 'sb_secret_x' });
    const seen: string[] = [];
    const f = (async (_u: string | URL | Request, init?: RequestInit) => {
      const h = init?.headers as Record<string, string>;
      seen.push(h.apikey);
      if (h.apikey !== 'eyJ.y') return new Response('{"message":"Invalid API key"}', { status: 401 });
      return new Response(String(_u).endsWith('push_keys') ? JSON.stringify({ public_key: 'P', private_jwk: '{}', subject: 's' }) : '[]');
    }) as typeof fetch;
    expect(await run({ url: 'https://projet.supabase.co', serviceKey: ['sb_secret_x', 'eyJ.y'] }, f)).toEqual({ public_key: 'P', sent: 0, failed: 0 });
    expect(seen).toEqual(['sb_secret_x', 'eyJ.y', 'eyJ.y']);
  });
});
