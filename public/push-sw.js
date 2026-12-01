/* Notifications de l'appli (migration 0033) : chargé par le service worker de l'appli (importScripts). */
self.addEventListener('push', (event) => {
  let d = {};
  try { d = event.data ? event.data.json() : {}; } catch (e) { d = { body: event.data ? event.data.text() : '' }; }
  const scope = self.registration.scope;
  event.waitUntil(self.registration.showNotification(d.title || 'Nuba Gestion', {
    body: d.body || '',
    tag: d.tag || undefined,
    renotify: Boolean(d.tag),
    icon: scope + 'icon-192.png',
    badge: scope + 'icon-192.png',
    data: { url: new URL(d.url || '#/', scope).href },
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const url = (event.notification.data && event.notification.data.url) || self.registration.scope;
  event.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) {
      if (c.url.startsWith(self.registration.scope)) {
        await c.focus();
        if ('navigate' in c) { try { await c.navigate(url); } catch (e) { /* page d'un autre état : on garde le focus */ } }
        return;
      }
    }
    await self.clients.openWindow(url);
  })());
});
