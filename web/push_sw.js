'use strict';

// Receives the pushes of one identity of this browser, under push/<instance>/,
// see lib/src/push/browser_push_web.dart. What the push server sends is in
// its README: https://github.com/nogringo/nostr-push-server#using-it-from-an-app

const appRoot = new URL('./', self.location.href);
const pushed = 'iolite:pushed';

// Safari takes a subscription back after three pushes that show nothing, and
// so does every browser of an iPhone.
const userAgent = self.navigator.userAgent;
const showsEveryPush =
  /iPhone|iPad|iPod/.test(userAgent) ||
  (/AppleWebKit/.test(userAgent) && !/Chrome|Chromium|Edg/.test(userAgent));

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) =>
  event.waitUntil(self.clients.claim()),
);
self.addEventListener('push', (event) => event.waitUntil(onPush(event)));
self.addEventListener('notificationclick', (event) =>
  event.waitUntil(onClick(event)),
);

function instance() {
  return new URL(self.registration.scope).pathname
    .split('/')
    .filter(Boolean)
    .pop();
}

async function appWindows() {
  const all = await self.clients.matchAll({
    type: 'window',
    includeUncontrolled: true,
  });
  return all.filter((client) =>
    new URL(client.url).pathname.startsWith(appRoot.pathname),
  );
}

async function onPush(event) {
  const data = event.data ? event.data.text() : '';
  const windows = await appWindows();
  for (const client of windows) {
    client.postMessage({ iolite: 'push', instance: instance(), data });
  }
  const isWatched = windows.some(
    (client) => client.focused && client.visibilityState === 'visible',
  );
  if (isWatched || isCallback(data)) {
    if (showsEveryPush) await showForAMoment();
    return;
  }
  // a page in the background replaces it with who wrote and what
  await self.registration.showNotification(await newMessageTitle(), {
    tag: pushed,
    renotify: true,
    icon: new URL('icons/Icon-192.png', appRoot).href,
  });
}

function isCallback(data) {
  try {
    return typeof JSON.parse(data).callback === 'string';
  } catch (_) {
    return false;
  }
}

async function showForAMoment() {
  const tag = 'iolite:quiet';
  await self.registration.showNotification('iolite', { tag, silent: true });
  for (const notification of await self.registration.getNotifications({
    tag,
  })) {
    notification.close();
  }
}

async function newMessageTitle() {
  try {
    const cache = await caches.open('iolite');
    const strings = await cache.match(
      new URL('push/strings.json', appRoot).href,
    );
    if (strings) return (await strings.json()).newMessage;
  } catch (_) {
    // the page never left its texts
  }
  return 'New message';
}

async function onClick(event) {
  event.notification.close();
  const payload = event.notification.data && event.notification.data.payload;
  const windows = await appWindows();
  if (windows.length > 0) {
    const client = windows[0];
    try {
      await client.focus();
    } catch (_) {
      // the browser may refuse, and the page still opens the conversation
    }
    if (payload) client.postMessage({ iolite: 'open', payload });
    return;
  }
  const url = new URL(appRoot);
  if (payload) url.searchParams.set('notification', payload);
  await self.clients.openWindow(url.href);
}
