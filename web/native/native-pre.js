// Loaded FIRST. Connects the unchanged web app to the iPhone app:
// - /api/sync goes through native code (the server allows no cross-origin browser requests);
// - the sync code lives in the iOS Keychain instead of localStorage.
// `__liftlogBoot` is injected by BridgeViewController.swift before any page script runs.

const nativeBoot = window.__liftlogBoot || {};
const nativePlugin = window.Capacitor?.Plugins?.LiftLogNative || null;
let nativeServer = nativeBoot.server || '';

function nativeCall(method, options = {}) {
  if (!nativePlugin) return Promise.reject(Error('Native plugin missing'));
  return nativePlugin[method](options);
}

(() => {
  // Neutralize upstream main.js's service worker registration and clear any leftover SW/CacheStorage entries:
  // assets are bundled inside the iOS app and must never be shadowed by a cached web shell.
  if ('serviceWorker' in navigator && navigator.serviceWorker) {
    try {
      navigator.serviceWorker
        .getRegistrations?.()
        .then((regs) => Promise.all(regs.map((r) => r.unregister().catch(() => {}))))
        .catch(() => {});
      Object.defineProperty(navigator.serviceWorker, 'register', {
        configurable: true,
        value: () => Promise.resolve(null),
      });
    } catch {}
  }
  if (typeof caches !== 'undefined' && caches?.keys) {
    caches
      .keys()
      .then((keys) => Promise.all(keys.map((k) => caches.delete(k).catch(() => {}))))
      .catch(() => {});
  }

  const CODE_KEY = 'pf-liftlog-v2:sync-code'; // SYNC_CODE_KEY in store.js
  let code = nativeBoot.code || '';
  const proto = Object.getPrototypeOf(localStorage);
  const { getItem, setItem, removeItem } = proto;
  const saveCode = (value) => {
    code = value;
    nativeCall('setCode', { code }).catch(() => toast('Could not save the sync code in Keychain'));
  };
  proto.getItem = function (key) {
    return key === CODE_KEY ? code || null : getItem.call(this, key);
  };
  proto.setItem = function (key, value) {
    if (key === CODE_KEY) saveCode(String(value));
    else setItem.call(this, key, value);
  };
  proto.removeItem = function (key) {
    if (key === CODE_KEY) saveCode('');
    else removeItem.call(this, key);
  };

  const webFetch = window.fetch.bind(window);
  window.fetch = async (url, init = {}) => {
    if (url !== '/api/sync') return webFetch(url, init);
    if (!nativeServer) throw TypeError('No server address set');
    const auth = init.headers?.Authorization || '';
    const { status, body } = await nativeCall('sync', {
      method: init.method || 'GET',
      code: auth.replace(/^Bearer /, ''),
      body: init.body ?? '',
    });
    return new Response(body, { status, headers: { 'Content-Type': 'application/json' } });
  };
})();
