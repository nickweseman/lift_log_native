// Browser preview and tests only (never in the app): a simplified stand-in for the Swift plugin.
// The real timer rules are in Core/ and are tested there.
(() => {
  const SESSION_ABANDONED_MS = 12 * 3600 * 1000;
  const bootState = window.__liftlogBoot?.state || {};
  let timer = bootState.timer ? { ...bootState.timer } : null,
    banked = typeof bootState.banked === 'number' ? bootState.banked : 0,
    sessionStartedAt = typeof bootState.sessionStartedAt === 'number' ? bootState.sessionStartedAt : null,
    sessionAbandoned = bootState.sessionAbandoned === true,
    undo = null,
    listener = () => {};
  let allowanceSetup = typeof bootState.allowanceSetup === 'number' ? bootState.allowanceSetup : 10,
    allowancePerRep = typeof bootState.allowancePerRep === 'number' ? bootState.allowancePerRep : 4;
  let pending = Array.isArray(bootState.pending) ? [...bootState.pending] : [],
    handled = new Set();
  const recordStart = (ms) => {
    if (typeof ms !== 'number' || !Number.isFinite(ms)) return;
    if (sessionStartedAt == null || ms < sessionStartedAt) sessionStartedAt = ms;
  };
  const view = () => ({
    timer: timer && { ...timer },
    banked,
    sessionStartedAt,
    sessionAbandoned,
    haptics: true,
    allowanceSetup,
    allowancePerRep,
    pending: [...pending],
    watch: { paired: false },
  });
  const over = (allowanceOverride) => {
    if (!timer || timer.kind === 'test') return 0;
    const ref = timer.pausedAt ?? Date.now();
    const allowance = Math.max(0, allowanceOverride ?? timer.allowanceSeconds ?? 0);
    return Math.max(0, (ref - (timer.endsAt + allowance * 1000)) / 1000);
  };
  const done = () => (listener(view()), view());
  const plugin = {
    calls: [],
    getState: async () => view(),
    startRest: async ({ key, label, kind, seconds, allowance = 0, allowanceReps, previousAllowance }) => {
      undo = { timer, banked, sessionStartedAt, stoppedKey: null };
      banked += over(previousAllowance);
      const now = Date.now();
      if (kind === 'warmup' || kind === 'working') recordStart(now);
      sessionAbandoned = false;
      timer = {
        key,
        label,
        kind,
        startedAt: now,
        endsAt: now + seconds * 1000,
        allowanceSeconds: kind === 'test' ? 0 : Math.max(0, Number(allowance) || 0),
        allowanceReps: kind === 'test' || allowanceReps == null ? null : Math.max(0, Number(allowanceReps) || 0),
      };
      return done();
    },
    stopForFinalSet: async ({ key, previousAllowance }) => {
      undo = { timer, banked, sessionStartedAt, stoppedKey: key };
      banked += over(previousAllowance);
      recordStart(Date.now());
      sessionAbandoned = false;
      timer = null;
      return done();
    },
    setAllowance: async ({ seconds, reps }) => {
      if (timer && timer.kind !== 'test') {
        timer.allowanceSeconds = Math.max(0, Number(seconds) || 0);
        if (reps != null) timer.allowanceReps = Math.max(0, Number(reps) || 0);
      }
      return done();
    },
    setAllowanceConfig: async ({ setup, perRep }) => {
      if (Number.isFinite(Number(setup))) allowanceSetup = Math.min(60, Math.max(0, Number(setup)));
      if (Number.isFinite(Number(perRep))) allowancePerRep = Math.min(15, Math.max(0, Number(perRep)));
      if (timer && timer.kind !== 'test' && timer.allowanceReps != null) {
        timer.allowanceSeconds = allowanceSetup + allowancePerRep * timer.allowanceReps;
      }
      return done();
    },
    undoRest: async ({ key }) => {
      if ((timer?.key === key || (!timer && undo?.stoppedKey === key)) && undo)
        ({ timer, banked, sessionStartedAt } = undo);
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
      const overtime = banked + over();
      const finishedSessionStartedAt = sessionStartedAt;
      timer = null;
      banked = 0;
      sessionStartedAt = null;
      sessionAbandoned = false;
      undo = null;
      return { ...done(), overtime, finishedSessionStartedAt };
    },
    restoreSessionTimer: async ({ startedAt, overageSeconds }) => {
      if (typeof startedAt === 'number' && Number.isFinite(startedAt) && startedAt > 0) {
        if (!timer && Date.now() - startedAt > SESSION_ABANDONED_MS) return done();
        recordStart(startedAt);
        sessionAbandoned = false;
      }
      if (
        typeof overageSeconds === 'number' &&
        Number.isFinite(overageSeconds) &&
        overageSeconds > 0 &&
        !timer &&
        overageSeconds > banked
      ) {
        banked = overageSeconds;
        sessionAbandoned = false;
      }
      return done();
    },
    resetSession: async ({ keepStartedAt } = {}) => {
      const keepMs =
        typeof keepStartedAt === 'number' && Number.isFinite(keepStartedAt) && keepStartedAt > 0
          ? keepStartedAt
          : null;
      if (keepMs != null) {
        timer = timer && typeof timer.startedAt === 'number' && timer.startedAt >= keepMs ? timer : null;
        banked = 0;
        sessionStartedAt = keepMs;
      } else {
        timer = null;
        banked = 0;
        sessionStartedAt = null;
      }
      sessionAbandoned = false;
      undo = null;
      return done();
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
      for (const e of events)
        if (!handled.has(e.id)) {
          handled.add(e.id);
          pending.push(e);
          if ((e.kind === 'warmup' || e.kind === 'log') && typeof e.at === 'number' && Number.isFinite(e.at)) {
            recordStart(e.at);
            sessionAbandoned = false;
            if (typeof e.restSeconds === 'number' && Number.isFinite(e.restSeconds) && e.restSeconds > 0) {
              banked += over(e.previousAllowance);
              const suffix = e.side ? `:${e.side}` : '';
              timer = {
                key: `${e.kind === 'warmup' ? 'warmup' : 'set'}:${e.exercise}:${e.set ?? 0}${suffix}`,
                label: e.label || e.exercise,
                kind: e.kind === 'warmup' ? 'warmup' : 'working',
                startedAt: e.at,
                endsAt: e.at + e.restSeconds * 1000,
                allowanceSeconds: Math.max(0, Number(e.allowanceSeconds) || 0),
              };
            }
          }
        }
      done();
    },
  };
  for (const [name, fn] of Object.entries(plugin))
    if (!['calls', 'addListener', 'realFetch', 'fromWatch'].includes(name))
      plugin[name] = (options) => (plugin.calls.push([name, options]), fn(options || {}));
  window.Capacitor = { Plugins: { LiftLogNative: plugin } };
  window.__liftlogBoot ||= { server: location.origin, code: 'test-only-sync-code-0001', build: 'preview' };
})();
