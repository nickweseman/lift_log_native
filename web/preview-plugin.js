// Browser preview and tests only (never in the app): a simplified stand-in for the Swift plugin.
// The real timer rules are in Core/ and are tested there.
(() => {
  let timer = null, banked = 0, undo = null, listener = () => {};
  let pending = [], handled = new Set();
  const view = () => ({ timer: timer && { ...timer }, banked, haptics: true, pending: [...pending], watch: { paired: false } });
  const over = () => (timer?.kind === 'working' ? Math.max(0, ((timer.pausedAt ?? Date.now()) - timer.endsAt) / 1000) : 0);
  const done = () => (listener(view()), view());
  const plugin = {
    calls: [],
    getState: async () => view(),
    startRest: async ({ key, label, kind, seconds }) => {
      undo = { timer, banked, stoppedKey: null };
      banked += over();
      timer = { key, label, kind, endsAt: Date.now() + seconds * 1000 };
      return done();
    },
    stopForFinalSet: async ({ key }) => {
      undo = { timer, banked, stoppedKey: key };
      banked += over();
      timer = null;
      return done();
    },
    undoRest: async ({ key }) => {
      if ((timer?.key === key || (!timer && undo?.stoppedKey === key)) && undo) ({ timer, banked } = undo);
      undo = null;
      return done();
    },
    togglePause: async () => {
      if (!timer) return done();
      if (timer.pausedAt == null) timer.pausedAt = Date.now();
      else {
        timer.endsAt += Date.now() - timer.pausedAt;
        delete timer.pausedAt;
      }
      return done();
    },
    shorten: async () => {
      if (!timer) return done();
      const ref = timer.pausedAt ?? Date.now();
      if (timer.endsAt > ref) timer.endsAt = Math.max(ref, timer.endsAt - 30000);
      return done();
    },
    extend: async () => {
      if (!timer) return done();
      timer.endsAt = Math.max(timer.endsAt, timer.pausedAt ?? Date.now()) + 30000;
      return done();
    },
    stop: async () => ((banked += over()), (timer = null), done()),
    finishSession: async () => {
      const overtime = banked;
      timer = null;
      banked = 0;
      return { ...done(), overtime };
    },
    setWorkout: async ({ workout, applied }) => {
      plugin.workout = workout;
      pending = pending.filter((e) => !applied.includes(e.id));
      return view();
    },
    setHaptics: async () => done(),
    setServer: async ({ url }) => ({ server: url }),
    setCode: async () => ({}),
    shareFile: async () => ({}),
    sync: async ({ method, code, body }) => {
      const r = await plugin.realFetch('/api/sync', { method, headers: { Authorization: 'Bearer ' + code }, body: body || undefined });
      return { status: r.status, body: await r.text() };
    },
    addListener: (_event, fn) => (listener = fn),
    realFetch: window.fetch.bind(window),
    // For tests: what Swift does when the Watch sends events.
    fromWatch(...events) {
      for (const e of events) if (!handled.has(e.id)) (handled.add(e.id), pending.push(e));
      done();
    },
  };
  for (const [name, fn] of Object.entries(plugin))
    if (!['calls', 'addListener', 'realFetch', 'fromWatch'].includes(name))
      plugin[name] = (options) => (plugin.calls.push([name, options]), fn(options || {}));
  window.Capacitor = { Plugins: { LiftLogNative: plugin } };
  window.__liftlogBoot ||= { server: location.origin, code: 'test-only-sync-code-0001', build: 'preview' };
})();
