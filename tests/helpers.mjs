// Runs the built web app (upstream scripts + native scripts, in index.html order) in a Node vm with a
// minimal fake page, against the mock server's real sync handler.
import { readFileSync } from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { nativeIndex, ROOT } from '../scripts/build-web.mjs';
import { handle, memoryStore, sampleState, TEST_CODE } from '../server/mock-server.mjs';

let requests = 0;
async function answer(request, store) {
  requests++;
  try {
    return await handle(request, store);
  } finally {
    requests--;
  }
}

// Until every request is answered and the page has had time to use the answer, however slow the machine.
export async function settle() {
  let busy;
  do {
    busy = requests > 0;
    await new Promise((r) => setTimeout(r, 15));
  } while (busy || requests > 0);
}

export async function loadApp({ boot, data = sampleState(), storage = {}, now, withPlugin = true, failFetch = false } = {}) {
  const store = memoryStore({ 'shared-workout-database': JSON.stringify(data) });
  const values = new Map(Object.entries(storage));
  class FakeStorage {
    getItem(k) { return values.has(k) ? values.get(k) : null; }
    setItem(k, v) { values.set(k, String(v)); }
    removeItem(k) { values.delete(k); }
  }
  const elements = new Map();
  const element = () => ({ innerHTML: '', textContent: '', value: '', style: {}, focus() {}, click() {}, addEventListener() {}, querySelector: () => null });
  const timers = [];
  const classes = new Set();
  let fetchFails = Boolean(failFetch);
  const sandbox = {
    document: {
      getElementById: (id) => elements.get(id) || elements.set(id, element()).get(id),
      querySelectorAll: () => [],
      createElement: element,
      addEventListener() {},
      hidden: false,
      body: { classList: { add: (c) => classes.add(c), remove: (c) => classes.delete(c) } },
    },
    localStorage: new FakeStorage(),
    navigator: { onLine: !fetchFails },
    location: { origin: 'https://liftlog.test' },
    fetch: (url, init = {}) => {
      if (fetchFails) return Promise.reject(new TypeError('Failed to fetch'));
      return answer(new Request('https://liftlog.test' + url, init), store);
    },
    setTimeout: (fn) => timers.push(fn),
    clearTimeout: (id) => (timers[id - 1] = null),
    setInterval() {},
    confirm: () => true,
    scrollTo() {},
    addEventListener() {},
    console, structuredClone, TextEncoder, crypto: globalThis.crypto, URL, Blob, Response,
    __liftlogBoot: boot || { server: 'https://liftlog.test', code: TEST_CODE, build: 'abc1234' },
  };
  sandbox.window = sandbox;
  const context = vm.createContext(sandbox);
  if (now) vm.runInContext(`(() => { const R = Date; let t = new R('${now}').getTime(); globalThis.setNow = (s) => (t = new R(s).getTime());
    globalThis.Date = class extends R { constructor(...a) { a.length ? super(...a) : super(t); } static now() { return t; } }; })()`, context);
  const html = nativeIndex(readFileSync(path.join(ROOT, 'web/upstream/index.html'), 'utf8'), { preview: withPlugin, buildSha: boot?.build || 'abc1234' });
  for (const [, rawSrc] of html.matchAll(/<script src="([^"]+)"><\/script>/g)) {
    const src = rawSrc.split('?')[0];
    const file = src === 'native/preview-plugin.js' ? 'web/preview-plugin.js'
      : src.startsWith('native/') ? 'web/' + src : 'web/upstream/' + src;
    vm.runInContext(readFileSync(path.join(ROOT, file), 'utf8'), context, { filename: file });
  }
  await settle();
  const run = (code) => vm.runInContext(code, context);
  return {
    run, store, values, classes,
    json: (expr) => JSON.parse(run(`JSON.stringify(${expr})`) ?? 'null'),
    html: (id) => sandbox.document.getElementById(id).innerHTML,
    el: (id) => sandbox.document.getElementById(id),
    calls: (name) => JSON.parse(JSON.stringify((sandbox.Capacitor?.Plugins?.LiftLogNative?.calls || []).filter((c) => c[0] === name).map((c) => c[1] ?? null))),
    cloud: () => JSON.parse(store.map.get('shared-workout-database')),
    setOffline(value) {
      fetchFails = Boolean(value);
      sandbox.navigator.onLine = !fetchFails;
    },
    async upload() { for (const fn of timers.splice(0)) fn?.(); await settle(); },
  };
}
