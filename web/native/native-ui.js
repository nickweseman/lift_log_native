// Native-only screens, added on top of the unchanged web app by wrapping its global functions.
// Loaded after the web app's screens and before main.js (which draws the first screen).
// A marker missing after `npm run web:sync` fails tests/native-ui.test.mjs.

let native = {
  timer: null,
  banked: 0,
  sessionStartedAt: null,
  sessionAbandoned: false,
  haptics: true,
  allowanceSetup: ALLOWANCE_SETUP_DEFAULT,
  allowancePerRep: ALLOWANCE_PER_REP_DEFAULT,
  watch: {},
  pending: [],
  ...nativeBoot.state,
};
let finishingSession = 0,
  pullingCloud = 0;

const WATCH_STARTS_KEY = 'liftlog-native:watch-starts';

function readAppliedWatchStarts() {
  const saved = readNative(WATCH_STARTS_KEY);
  return Array.isArray(saved.starts) ? saved.starts.filter((e) => e && typeof e.at === 'number') : [];
}

function writeAppliedWatchStarts(starts) {
  writeNative(WATCH_STARTS_KEY, { starts });
}

function rememberAppliedWatchStarts(events) {
  const starts = readAppliedWatchStarts();
  for (const event of events || []) {
    if (!event || typeof event.at !== 'number' || !Number.isFinite(event.at)) continue;
    if (event.kind === 'warmup' || event.kind === 'log') {
      if (!starts.some((s) => s.id === event.id)) {
        starts.push({
          id: event.id,
          at: event.at,
          kind: event.kind,
          exercise: event.exercise,
          set: event.set ?? null,
        });
      }
    } else if (event.kind === 'undo' && event.undoes) {
      const at = starts.findIndex((s) => s.id === event.undoes);
      if (at >= 0) starts.splice(at, 1);
    } else if (event.kind === 'undoWarmup') {
      const at = starts.findIndex(
        (s) => s.kind === 'warmup' && s.exercise === event.exercise && s.set === (event.set ?? null),
      );
      if (at >= 0) starts.splice(at, 1);
    }
  }
  writeAppliedWatchStarts(starts);
}

function clearAppliedWatchStarts(beforeMs) {
  if (beforeMs == null) {
    writeAppliedWatchStarts([]);
    return;
  }
  writeAppliedWatchStarts(readAppliedWatchStarts().filter((e) => e.at >= beforeMs));
}

function sessionHasLoggedWork() {
  if (typeof state === 'undefined' || !state?.session) return false;
  if (Object.values(state.session.sets || {}).some((rows) => (rows || []).some((row) => row?.logged))) {
    return true;
  }
  if (typeof warmupPlan !== 'function' || !Array.isArray(state.exercises)) return false;
  return state.exercises.some((exercise) => warmupPlan(exercise).some((step) => step.done));
}

function nativeSessionEmpty() {
  const nativeStartedMs =
    typeof native.sessionStartedAt === 'number' && Number.isFinite(native.sessionStartedAt)
      ? native.sessionStartedAt
      : null;
  const nativeBanked = nonNegativeInt(native.banked);
  return nativeStartedMs == null && !native.timer && (nativeBanked == null || nativeBanked === 0);
}

// #16 closes the native session when Stop is followed by unchecking the last set or warm-up.
// That update arrives without clearWhenEmpty, so drop a leftover timer instead of restoring it.
// Persist locally only: marking dirty here would upload a stale copy and can wipe a PWA workout
// saved while this phone was offline (warm-ups reset each day, so yesterday's leftover looks empty).
function discardClosedSessionTimer() {
  if (typeof state === 'undefined' || !state?.session) return false;
  if (!nativeSessionEmpty() || sessionHasLoggedWork()) return false;
  if (state.session.timer !== undefined) {
    delete state.session.timer;
    persistSessionTimer(false);
  }
  return true;
}

function addBefore(html, marker, addition) {
  const at = html.indexOf(marker);
  if (at < 0) {
    console.error('Native screen marker missing: ' + marker);
    return html + addition;
  }
  return html.slice(0, at) + addition + html.slice(at);
}

function persistSessionTimer(markDirty) {
  if (markDirty) save();
  else {
    try {
      localStorage.setItem(KEY, JSON.stringify(state));
    } catch {}
  }
}

// Mirrors live native session timer state (startedAt + accumulated overage + allowance params)
// onto the in-progress session so crash/relaunch never loses it.
function syncSessionTimerFromNative({ markDirty = false, clearWhenEmpty = false } = {}) {
  if (typeof state === 'undefined' || !state?.session || finishingSession > 0 || pullingCloud > 0) return;
  if ((native.pending || []).length > 0) return; // wait until drainWatch pulls & applies pending events
  if (discardClosedSessionTimer()) return;
  const rawExisting = readSessionTimer(state.session);
  const nativeStartedMs =
    typeof native.sessionStartedAt === 'number' && Number.isFinite(native.sessionStartedAt)
      ? native.sessionStartedAt
      : null;
  const nativeBanked = nonNegativeInt(native.banked);
  const nativeEmpty =
    nativeStartedMs == null && !native.timer && (nativeBanked == null || nativeBanked === 0);
  if (
    rawExisting &&
    nativeEmpty &&
    (native.sessionAbandoned === true || isSessionTimerAbandoned(rawExisting))
  ) {
    delete state.session.timer;
    persistSessionTimer(false);
    return;
  }
  if (clearWhenEmpty && nativeEmpty) {
    if (state.session.timer !== undefined) {
      delete state.session.timer;
      persistSessionTimer(markDirty);
    }
    return;
  }
  const existing = rawExisting && !isSessionTimerAbandoned(rawExisting) ? rawExisting : null;
  const startedAtMs =
    existing?.startedAtMs != null && nativeStartedMs != null
      ? Math.min(existing.startedAtMs, nativeStartedMs)
      : (nativeStartedMs ?? existing?.startedAtMs ?? null);
  const hasActiveNative =
    nativeStartedMs != null ||
    native.timer?.kind === 'working' ||
    native.timer?.kind === 'warmup' ||
    (nativeBanked != null && nativeBanked > 0);
  const overageSeconds = hasActiveNative
    ? (nativeBanked ?? existing?.overageSeconds ?? 0)
    : (existing?.overageSeconds ?? null);
  const allowance = hasNativeAllowanceParams(native)
    ? allowanceParamsFromNative(native)
    : existing?.allowance || allowanceParamsFromNative(native);
  const nextTimer = buildInProgressTimer({ startedAtMs, overageSeconds, allowance });
  if (!nextTimer) return;
  if (JSON.stringify(state.session.timer ?? null) !== JSON.stringify(nextTimer)) {
    state.session.timer = nextTimer;
    persistSessionTimer(markDirty);
  }
}

// Reconciles persisted in-progress `state.session.timer` with native `RestSession` on relaunch or cloud pull.
// Discards abandoned (>12h idle or dropped by Swift) timers so old workouts never bleed into a new day.
function reconcileSessionTimer() {
  if (typeof state === 'undefined' || !state?.session || finishingSession > 0 || pullingCloud > 0) return;
  if (discardClosedSessionTimer()) return;
  const saved = readSessionTimer(state.session);
  const nativeStartedMs =
    typeof native.sessionStartedAt === 'number' && Number.isFinite(native.sessionStartedAt)
      ? native.sessionStartedAt
      : null;
  const nativeBanked = nonNegativeInt(native.banked) ?? 0;
  const nativeEmpty = !native.timer && nativeStartedMs == null && nativeBanked === 0;
  if (saved && nativeEmpty && (native.sessionAbandoned === true || isSessionTimerAbandoned(saved))) {
    delete state.session.timer;
    persistSessionTimer(false);
    return;
  }
  const activeSaved = saved && !isSessionTimerAbandoned(saved) ? saved : null;
  const needsStarted =
    activeSaved?.startedAtMs != null &&
    (nativeStartedMs == null || activeSaved.startedAtMs < nativeStartedMs);
  const needsOverage =
    activeSaved?.overageSeconds != null &&
    activeSaved.overageSeconds > 0 &&
    !native.timer &&
    activeSaved.overageSeconds > nativeBanked;
  if (nativePlugin && (needsStarted || needsOverage)) {
    const payload = {};
    if (activeSaved.startedAtMs != null) payload.startedAt = activeSaved.startedAtMs;
    if (activeSaved.overageSeconds != null) payload.overageSeconds = activeSaved.overageSeconds;
    nativeCall('restoreSessionTimer', payload).then(nativeUpdate, () => {});
    return;
  }
  syncSessionTimerFromNative({ markDirty: !document.hidden && !needsPull });
}

// Finds the earliest timestamp of Watch `warmup`/`log` events (pending or already applied) or an
// active warm-up/working rest that belong to the newly pulled session (timestamp >= newSessionMs).
function pendingNewSessionStartMs(newSessionMs) {
  const applied =
    typeof readNative === 'function' && typeof APPLIED_KEY !== 'undefined'
      ? readNative(APPLIED_KEY)
      : {};
  const pending = (native.pending || []).filter((e) => e && !(e.id in applied));
  const undoneLogIds = new Set(
    pending.filter((e) => e.kind === 'undo' && e.undoes).map((e) => e.undoes),
  );
  const starts = [];
  for (let i = 0; i < pending.length; i++) {
    const e = pending[i];
    if (typeof e.at !== 'number' || !Number.isFinite(e.at) || e.at < newSessionMs) continue;
    if (e.kind === 'log') {
      if (!undoneLogIds.has(e.id)) starts.push(e.at);
    } else if (e.kind === 'warmup') {
      const undoneLater = pending
        .slice(i + 1)
        .some((u) => u.kind === 'undoWarmup' && u.exercise === e.exercise && u.set === e.set);
      if (!undoneLater) starts.push(e.at);
    }
  }
  for (const event of readAppliedWatchStarts()) {
    if (event.at >= newSessionMs) starts.push(event.at);
  }
  const timer = native.timer;
  if (
    timer &&
    (timer.kind === 'warmup' || timer.kind === 'working') &&
    typeof timer.startedAt === 'number' &&
    Number.isFinite(timer.startedAt) &&
    timer.startedAt >= newSessionMs
  ) {
    starts.push(timer.startedAt);
  }
  return starts.length ? Math.min(...starts) : null;
}

// Clears stale native timer state when a cloud pull replaces the session with a new one (e.g. finished in PWA).
// If the native start is already at or after the new session date, it belongs to the new workout: keep it
// and its overage. If the native start is from the old workout, keep the earliest new-session Watch start
// (including warm-ups already applied without a pull) and drop the old overage.
async function resetNativeSessionForNewCloudSession() {
  const newSessionMs = parseIsoMs(state.session?.date) ?? 0;
  const nativeStartedMs =
    typeof native.sessionStartedAt === 'number' && Number.isFinite(native.sessionStartedAt)
      ? native.sessionStartedAt
      : null;
  clearAppliedWatchStarts(newSessionMs);
  if (nativeStartedMs != null && nativeStartedMs >= newSessionMs) {
    return;
  }
  const keepStartedAt = pendingNewSessionStartMs(newSessionMs);
  const hadNativeSession =
    native.timer != null ||
    nativeStartedMs != null ||
    (nonNegativeInt(native.banked) ?? 0) > 0;
  const keptTimer =
    keepStartedAt != null &&
    native.timer &&
    typeof native.timer.startedAt === 'number' &&
    native.timer.startedAt >= keepStartedAt
      ? native.timer
      : null;
  native = {
    ...native,
    timer: keptTimer,
    banked: 0,
    sessionStartedAt: keepStartedAt,
    sessionAbandoned: false,
  };
  drawRestBar();
  if (nativePlugin && (hadNativeSession || keepStartedAt != null)) {
    try {
      const next = await nativeCall(
        'resetSession',
        keepStartedAt != null ? { keepStartedAt } : undefined,
      );
      if (next) {
        native = { ...native, ...next };
        drawRestBar();
      }
    } catch {}
  }
}

function nativeUpdate(next, options = {}) {
  if (next) native = { ...native, ...next };
  drawRestBar();
  const status = $('nativeStatus');
  if (status) status.innerHTML = nativeStatusHtml();
  syncSessionTimerFromNative({
    markDirty: options.markDirty ?? (!document.hidden && !needsPull),
    clearWhenEmpty: options.clearWhenEmpty === true,
  });
}

// Runs a native command and shows its new state. Failures are visible, never silent.
async function nativeRun(method, options) {
  try {
    const next = await nativeCall(method, options);
    nativeUpdate(next, {
      markDirty: ['startRest', 'stopForFinalSet', 'undoRest', 'stop', 'setAllowanceConfig'].includes(method),
      clearWhenEmpty: method === 'undoRest',
    });
    return next;
  } catch (e) {
    toast(e?.message || 'The timer did not respond');
    return null;
  }
}

// ---- Rest bar ----

let restPhase = null;

function drawRestBar() {
  const bar = $('restbar');
  if (!bar) return;
  document.body.classList[native.timer ? 'add' : 'remove']('resting');
  if (!native.timer) {
    restPhase = null;
    bar.innerHTML = '';
    return;
  }
  const t = native.timer,
    d = restDisplay(t, native.banked);
  restPhase = d.phase;
  const cls = d.phase === 'overtime' ? 'over' : d.phase === 'allowance' ? 'allowance' : '';
  const suffix =
    (t.kind === 'warmup' ? ' · warm-up' : '') + (d.phase === 'allowance' ? ' · set time' : '');
  bar.innerHTML = `<div class="restbox ${cls}"><div class="restcopy"><span class="restlabel">${esc(t.label)}${suffix}</span><strong class="resttime" id="restTime" role="timer">${d.text}</strong><span class="resttotal" id="restTotal">Session overtime ${d.total}</span></div><div class="restbtns"><button class="btn subtle small" onclick="nativeRun('togglePause')">${d.paused ? 'Resume' : 'Pause'}</button><button class="btn subtle small" onclick="nativeRun('shorten')">-30s</button><button class="btn subtle small" onclick="nativeRun('extend')">+30s</button><button class="btn subtle small" onclick="nativeRun('stop')">Stop</button></div></div>`;
}

function tickRestBar() {
  if (!native.timer || document.hidden) return;
  const d = restDisplay(native.timer, native.banked);
  if (d.phase !== restPhase) {
    restPhase = d.phase;
    drawRestBar();
    return;
  }
  const time = $('restTime'),
    total = $('restTotal');
  if (time) time.textContent = d.text;
  if (total) total.textContent = 'Session overtime ' + d.total;
}

// ---- Logging a set starts its rest ----

// Updates displayed allowance only when the user explicitly edits the upcoming unlogged set's reps.
function syncEditedAllowance(id, rowIndex) {
  if (!native.timer || native.timer.kind === 'test') return;
  const match = /^(?:set|warmup):([^:]+):/.exec(native.timer.key || '');
  const currentId = typeof todayRecord === 'function' ? todayRecord().current : selected;
  const activeId = match ? match[1] : currentId;
  if (id && activeId && id !== activeId) return;
  const e = ex(activeId);
  if (!e) return;
  const rows = typeof peekSets === 'function' ? peekSets(e.id) : sets(e.id);
  const nextIdx = rows.findIndex((r) => !r.logged);
  if (nextIdx < 0 || (rowIndex != null && rowIndex !== nextIdx)) return;
  const nextRow = rows[nextIdx];
  const seconds = rowAllowance(e, nextRow);
  const reps = rowReps(e, nextRow);
  if (seconds !== native.timer.allowanceSeconds || reps !== native.timer.allowanceReps) {
    nativeRun('setAllowance', { seconds, reps });
  }
}

const webToggle = toggle;
toggle = function (id, i) {
  const before = !!sets(id)[i]?.logged;
  webToggle(id, i);
  const rows = sets(id);
  const after = !!rows[i]?.logged;
  if (before === after) return;
  noteLogged(id, i);
  const e = ex(id),
    key = `set:${id}:${i}`;
  if (after) {
    claimFirst(e);
    // Previous set's reps are the default proxy for the displayed allowance; recorded overtime
    // also banks using the actual reps logged at this checkmark.
    const loggedAllowance = rowAllowance(e, rows[i]);
    const loggedReps = rowReps(e, rows[i]);
    const nextRow = rows.find((r) => !r.logged);
    if (nextRow) {
      nativeRun('startRest', {
        key,
        label: e.name,
        kind: 'working',
        seconds: restTarget(e),
        allowance: loggedAllowance,
        allowanceReps: loggedReps,
        previousAllowance: loggedAllowance,
      });
    } else {
      nativeRun('stopForFinalSet', { key, previousAllowance: loggedAllowance });
    }
  } else nativeRun('undoRest', { key });
};

const webChange = change;
change = function (id, i, k, delta) {
  webChange(id, i, k, delta);
  if (k === 'reps' || k === 'repsL') syncEditedAllowance(id, i);
};

function toggleWarmup(id, i) {
  const e = ex(id),
    step = warmupPlan(e)[i],
    key = `warmup:${id}:${i}`;
  if (!step) return;
  setWarmup(e, i, !step.done);
  publishWorkout();
  render();
  if (!step.done) {
    nativeRun('startRest', {
      key,
      label: e.name,
      kind: 'warmup',
      seconds: step.seconds,
      allowance: warmupAllowance(e, step),
      allowanceReps: warmupTotalReps(e, step),
    });
  } else nativeRun('undoRest', { key });
}

// ---- Exercise screen ----

function warmupBlock(e) {
  const plan = warmupPlan(e),
    part = bodyPart(e);
  return `<div class="section">Warm-up <span class="tiny">· ${isFirstForPart(e) ? 'first' : 'another'} ${esc(part)} exercise today</span></div><div class="warmups">${plan
    .map(
      (s, i) =>
        `<button class="warmup ${s.done ? 'done' : ''}" onclick="toggleWarmup('${e.id}',${i})" aria-label="${s.done ? 'Undo' : 'Complete'} warm-up ${i + 1}" aria-pressed="${s.done}"><span class="logged ${s.done ? 'yes' : ''}">${icon('check')}</span><span class="grow">${s.label}</span><span class="tiny">${s.seconds}s rest</span></button>`,
    )
    .join('')}</div>`;
}

function restSettingsBlock(e) {
  return `<div class="detailrow"><div class="grow"><div class="tiny">Rest after each set (this phone only)</div><b>${clock(restTarget(e))}</b></div><button class="btn subtle small" onclick="changeRest('${e.id}',-1)" aria-label="Shorter rest">−15s</button><button class="btn subtle small" onclick="changeRest('${e.id}',1)" aria-label="Longer rest">+15s</button></div><div class="detailrow"><label class="grow" for="bodyPart"><span class="tiny">Body part for warm-ups (this phone only)</span></label><select class="select partselect" id="bodyPart" onchange="changePart('${e.id}',this.value)">${BODY_PARTS.map((p) => `<option ${p === bodyPart(e) ? 'selected' : ''}>${p}</option>`).join('')}</select></div>`;
}

function changeRest(id, direction) {
  const next = restTarget(ex(id)) + direction * REST_STEP;
  setExercisePref(id, { rest: Math.min(REST_MAX, Math.max(REST_MIN, next)) });
  publishWorkout();
  render();
}

function changePart(id, part) {
  setExercisePref(id, { part });
  publishWorkout();
  render();
}

const LOG_MARKER = '<div class="section">Log working sets',
  DETAILS_MARKER = '<div class="section">Exercise details</div><div class="list">';
const webDetail = detail;
detail = function () {
  const e = ex(selected);
  const html = addBefore(webDetail(), LOG_MARKER, warmupBlock(e));
  return html.includes(DETAILS_MARKER)
    ? html.replace(DETAILS_MARKER, () => DETAILS_MARKER + restSettingsBlock(e))
    : addBefore(html, DETAILS_MARKER, '');
};

// ---- Today, finishing, History ----

const webHome = home;
home = function () {
  const connect = nativeServer
    ? ''
    : `<div class="card syncwarn"><b>Connect to your Lift Log</b><p class="desc">Enter the server address and sync code in Settings to load your workouts.</p><button class="btn full" onclick="go('settings')">Open Settings</button></div>`;
  return connect + webHome();
};

const webFinish = finish;
finish = function () {
  const before = state.history.length;
  const rawPrevSessionTimer = readSessionTimer(state.session);
  const prevSessionTimer =
    rawPrevSessionTimer && !isSessionTimerAbandoned(rawPrevSessionTimer) ? rawPrevSessionTimer : null;
  const preNative = {
    timer: native.timer ? { ...native.timer } : null,
    sessionStartedAt: native.sessionStartedAt,
    banked: native.banked,
    allowanceSetup: native.allowanceSetup,
    allowancePerRep: native.allowancePerRep,
  };
  const finishNowMs = Date.now();
  webFinish();
  if (state.history.length === before) return; // nothing logged: not finished
  const entry = state.history[0];
  const id = entry.id;
  const finishedAtMs = parseIsoMs(entry.date) ?? finishNowMs;

  const applyFinalTimer = (overtime, nativeStartedAtMs, allowanceSource) => {
    const target = state.history.find((h) => h.id === id);
    if (!target) return null;
    const startedCandidates = [prevSessionTimer?.startedAtMs, nativeStartedAtMs].filter(
      (x) => typeof x === 'number' && Number.isFinite(x),
    );
    const startedAtMs = startedCandidates.length ? Math.min(...startedCandidates) : null;
    const allowance = hasNativeAllowanceParams(allowanceSource)
      ? allowanceParamsFromNative(allowanceSource)
      : prevSessionTimer?.allowance || allowanceParamsFromNative(allowanceSource);
    const finalTimer = buildFinishedTimer({
      startedAtMs,
      finishedAtMs,
      overageSeconds: overtime,
      allowance,
    });
    if (finalTimer) {
      if (JSON.stringify(target.timer ?? null) !== JSON.stringify(finalTimer)) {
        target.timer = finalTimer;
        save();
      }
    } else if (target.timer !== undefined) {
      delete target.timer;
      save();
    }
    return finalTimer;
  };

  const syncOverage =
    sessionTotalOverage(preNative.timer, preNative.banked, finishNowMs) ??
    prevSessionTimer?.overageSeconds ??
    null;
  const syncTimer = applyFinalTimer(syncOverage, preNative.sessionStartedAt, preNative);
  if (syncTimer && page === 'history') render();

  clearAppliedWatchStarts();
  finishingSession++;
  nativeRun('finishSession')
    .then((result) => {
      if (!result) return;
      const authStartedMs =
        typeof result.finishedSessionStartedAt === 'number' &&
        Number.isFinite(result.finishedSessionStartedAt)
          ? result.finishedSessionStartedAt
          : preNative.sessionStartedAt;
      const authOverage =
        typeof result.overtime === 'number' && Number.isFinite(result.overtime)
          ? result.overtime
          : syncOverage;
      const finalTimer = applyFinalTimer(authOverage, authStartedMs, result);
      if (finalTimer?.overageSeconds != null) {
        writeNative(OVERTIME_KEY, { id, seconds: finalTimer.overageSeconds });
      }
      if (page === 'history') render();
    })
    .finally(() => {
      finishingSession = Math.max(0, finishingSession - 1);
    });
};

function injectHistoryTimerStats(html) {
  for (const h of state.history.slice(0, historyShown)) {
    const text = formatTimerStats(h);
    if (!text) continue;
    const marker = `<button class="btn subtle small" onclick="openEditSession('${h.id}')">Edit</button>`;
    const at = html.indexOf(marker);
    if (at < 0) continue;
    const closeGrow = html.lastIndexOf('</div>', at);
    if (closeGrow < 0) continue;
    html =
      html.slice(0, closeGrow) +
      `<div class="tiny timerstats">${esc(text)}</div>` +
      html.slice(closeGrow);
  }
  return html;
}

const webHistoryView = historyView;
historyView = function () {
  const latest = state.history[0];
  const latestTimer = readSessionTimer(latest);
  const last = readNative(OVERTIME_KEY);
  const latestOverage =
    latestTimer?.overageSeconds != null
      ? latestTimer.overageSeconds
      : latest && last.id && last.id === latest.id && nonNegativeInt(last.seconds) != null
        ? nonNegativeInt(last.seconds)
        : null;
  return (
    (latestOverage != null
      ? `<div class="card overtimecard"><div class="tiny">Rest overtime in your latest workout</div><strong>${clock(latestOverage)}</strong></div>`
      : '') + injectHistoryTimerStats(webHistoryView())
  );
};

// ---- Settings ----

function nativeStatusHtml() {
  const w = native.watch || {},
    waiting = (native.pending || []).length;
  const watch = !w.paired
    ? 'No Watch paired'
    : !w.installed
      ? 'Watch app not installed'
      : w.reachable
        ? 'Watch app open and connected'
        : 'Watch app installed, not open';
  const bridgeWarn = nativePlugin
    ? ''
    : '<p class="tiny sizewarn" id="bridgeMissing">Native bridge unavailable — rest timer and Keychain sync require the iOS app.</p>';
  return `${bridgeWarn}<div class="tiny">Watch</div><b>${watch}</b><div class="tiny" id="watchReceipt">${native.lastWatchEvent ? `Last tap received ${esc(new Date(native.lastWatchEvent).toLocaleTimeString())}` : 'Nothing received from the Watch yet'}${waiting ? ` · ${waiting} waiting to be saved` : ''}</div>${native.activityError ? `<p class="tiny sizewarn">Live Activity: ${esc(native.activityError)}</p>` : ''}`;
}

function allowanceSettingsHtml() {
  const cfg = allowanceConfig();
  return `<div class="line"></div><div class="fieldlabel">Set-time allowance</div><div class="detailrow"><div class="grow"><div class="tiny">Setup time (before reps)</div><b id="allowanceSetupVal">${cfg.setup}s</b></div><button class="btn subtle small" onclick="changeAllowance('setup',-1)" aria-label="Shorter setup time">−1s</button><button class="btn subtle small" onclick="changeAllowance('setup',1)" aria-label="Longer setup time">+1s</button></div><div class="detailrow"><div class="grow"><div class="tiny">Time per rep</div><b id="allowancePerRepVal">${cfg.perRep}s</b></div><button class="btn subtle small" onclick="changeAllowance('perRep',-1)" aria-label="Less time per rep">−1s</button><button class="btn subtle small" onclick="changeAllowance('perRep',1)" aria-label="More time per rep">+1s</button></div><p class="tiny">Grace window after rest target: setup + per-rep × reps (e.g. 7 reps → ${setAllowanceSeconds(7, null, cfg)}s). Overtime starts after the allowance.</p>`;
}

async function changeAllowance(field, delta) {
  const cfg = allowanceConfig();
  const setup =
    field === 'setup'
      ? Math.min(ALLOWANCE_SETUP_MAX, Math.max(ALLOWANCE_SETUP_MIN, cfg.setup + delta))
      : cfg.setup;
  const perRep =
    field === 'perRep'
      ? Math.min(ALLOWANCE_PER_REP_MAX, Math.max(ALLOWANCE_PER_REP_MIN, cfg.perRep + delta))
      : cfg.perRep;
  native = { ...native, allowanceSetup: setup, allowancePerRep: perRep };
  if (nativePlugin) {
    await nativeRun('setAllowanceConfig', { setup, perRep });
  }
  if (page === 'settings') render();
}

const webSettings = settings;
settings = function () {
  return (
    `<div class="section">Server</div><div class="card"><label class="fieldlabel" for="serverUrl">Lift Log address</label><input class="field" id="serverUrl" type="url" inputmode="url" autocomplete="off" autocapitalize="off" spellcheck="false" placeholder="https://" value="${esc(nativeServer)}"><button class="btn subtle full savebtn" onclick="saveServer()">Save address</button><p class="tiny">The same address you open the web app at. Kept in this phone’s Keychain.</p></div>` +
    webSettings() +
    `<div class="section">Rest timer</div><div class="card"><label class="checkopt"><input type="checkbox" id="hapticsOn" ${native.haptics ? 'checked' : ''} onchange="nativeRun('setHaptics',{on:this.checked})"> <span><b>Haptics</b><small>On logging, at zero, and each overtime minute while the app is open</small></span></label>${allowanceSettingsHtml()}<div class="line"></div><div class="fieldlabel">Test the timer</div><div class="actions">${[
      [10, '10s'],
      [60, '60s'],
      [120, '2 min'],
    ]
      .map(([s, label]) => `<button class="btn subtle" onclick="testRest(${s})">${label}</button>`)
      .join('')}</div><p class="tiny">Tests log nothing and do not count toward session overtime.</p><div class="line"></div><div id="nativeStatus">${nativeStatusHtml()}</div></div><p class="tiny buildmark">Lift Log Native · Build ${esc(nativeBoot.build || 'dev')}</p>`
  );
};

function testRest(seconds) {
  nativeRun('startRest', { key: 'test', label: 'Timer test', kind: 'test', seconds });
}

async function saveServer() {
  const url = ($('serverUrl')?.value || '').trim();
  try {
    nativeServer = (await nativeCall('setServer', { url })).server;
  } catch (e) {
    toast(e?.message || 'That address does not work');
    return;
  }
  toast('Address saved');
  render();
  pull(true);
}

// A web view cannot download files: hand the backup to the iOS share sheet.
exportJSON = function () {
  nativeCall('shareFile', {
    name: 'lift-log-' + new Date().toISOString().slice(0, 10) + '.json',
    text: JSON.stringify(state, null, 2),
  }).catch(() => toast('Could not export'));
};

// ---- Startup ----

const webPull = pull;
pull = async function (automatic = false) {
  const prevSessionDate = state.session?.date;
  const prevHistoryIds = new Set((state.history || []).map((h) => h.id));
  const wasNeedsPull = needsPull;
  pullingCloud++;
  let result;
  try {
    result = await webPull(automatic);
    const sessionDateChanged = state.session?.date !== prevSessionDate;
    const pulledNewHistory = (state.history || []).some((h) => !prevHistoryIds.has(h.id));
    const hasLoggedNow = Object.values(state.session?.sets || {}).some((rows) =>
      rows.some((r) => r.logged),
    );
    const sessionReplaced =
      (!wasNeedsPull && (sessionDateChanged || (pulledNewHistory && !hasLoggedNow))) ||
      (wasNeedsPull &&
        sessionDateChanged &&
        typeof native.sessionStartedAt === 'number' &&
        Number.isFinite(native.sessionStartedAt) &&
        (parseIsoMs(state.session?.date) ?? 0) > native.sessionStartedAt);
    if (sessionReplaced) {
      await resetNativeSessionForNewCloudSession();
    }
  } finally {
    pullingCloud = Math.max(0, pullingCloud - 1);
  }
  reconcileSessionTimer();
  return result;
};

nativePlugin?.addListener('state', (next) => nativeUpdate(next)); // watch-sync.js extends nativeUpdate
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) nativeCall('getState').then(nativeUpdate, () => {});
});
setInterval(tickRestBar, 250);
drawRestBar();
setTimeout(reconcileSessionTimer, 0);
