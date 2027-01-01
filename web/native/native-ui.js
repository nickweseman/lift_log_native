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
  pullingCloud = 0,
  activeProgressionAlert = null;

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
  if (typeof hasAnyPartialSides === 'function' && hasAnyPartialSides()) return true;
  if (typeof warmupPlan !== 'function' || !Array.isArray(state.exercises)) return false;
  return state.exercises.some((exercise) =>
    warmupPlan(exercise).some((step) => step.done || step.doneR || step.doneL),
  );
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

// Updates displayed allowance only when the user explicitly edits the upcoming unlogged set/side's reps.
function syncEditedAllowance(id, rowIndex, editedKey) {
  if (!native.timer || native.timer.kind === 'test') return;
  const match = /^(?:set|warmup):([^:]+):/.exec(native.timer.key || '');
  const currentId = typeof todayRecord === 'function' ? todayRecord().current : selected;
  const activeId = match ? match[1] : currentId;
  if (id && activeId && id !== activeId) return;
  const e = ex(activeId);
  if (!e) return;
  const rows = typeof peekSets === 'function' ? peekSets(e.id) : sets(e.id);
  const nextIdx = rows.findIndex((r, idx) => !isRowComplete(e, idx, r));
  if (nextIdx < 0 || (rowIndex != null && rowIndex !== nextIdx)) return;
  const nextRow = rows[nextIdx];
  const upcomingSide = nextSideForRow(e, nextIdx, nextRow);
  if (upcomingSide === 'R' && editedKey === 'repsL') return;
  if (upcomingSide === 'L' && editedKey === 'reps') return;
  const seconds = rowAllowance(e, nextRow, allowanceConfig(), upcomingSide);
  const reps = rowReps(e, nextRow, upcomingSide);
  if (seconds !== native.timer.allowanceSeconds || reps !== native.timer.allowanceReps) {
    nativeRun('setAllowance', { seconds, reps });
  }
}

const webToggle = toggle;
toggle = function (id, i) {
  const e = ex(id);
  if (e && repsRL(e)) {
    const rows = sets(id);
    const nextSide = nextSideForRow(e, i, rows[i]) || 'L';
    return toggleSide(id, i, nextSide);
  }
  const before = !!sets(id)[i]?.logged;
  webToggle(id, i);
  const rows = sets(id);
  const after = !!rows[i]?.logged;
  if (before === after) return;
  noteLogged(id, i);
  const key = `set:${id}:${i}`;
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

function toggleSide(id, i, side) {
  const e = ex(id);
  if (!e || !repsRL(e)) return toggle(id, i);
  const rows = sets(id);
  const row = rows[i];
  if (!row) return;
  const before = setSideState(e, i, row);
  const wasDone = side === 'R' ? before.r : before.l;
  const nextDone = !wasDone;
  const key = `set:${id}:${i}:${side}`;
  const after = writeSetSide(e, i, side, nextDone, row);
  const nowBoth = after.r && after.l;
  if (nowBoth !== !!row.logged) {
    webToggle(id, i);
  } else {
    render();
  }
  noteLogged(id, i, null, side, nextDone);
  if (nextDone) {
    claimFirst(e);
    const loggedReps = rowSideReps(e, row, side);
    const prevAllowance = setAllowanceSeconds(loggedReps, null);
    if (!nowBoth) {
      // Other side of this set is next -> R<->L rest with that side's reps allowance.
      const otherSide = after.r ? 'L' : 'R';
      const otherReps = rowSideReps(e, row, otherSide);
      nativeRun('startRest', {
        key,
        label: e.name,
        kind: 'working',
        seconds: restSidesTarget(e),
        allowance: setAllowanceSeconds(otherReps, null),
        allowanceReps: otherReps,
        previousAllowance: prevAllowance,
      });
    } else if (rows.some((r, idx) => idx !== i && !isRowComplete(e, idx, r))) {
      // Full set complete and more sets remain -> between-sets rest with logged side's reps proxy.
      nativeRun('startRest', {
        key,
        label: e.name,
        kind: 'working',
        seconds: restTarget(e),
        allowance: prevAllowance,
        allowanceReps: loggedReps,
        previousAllowance: prevAllowance,
      });
    } else {
      nativeRun('stopForFinalSet', { key, previousAllowance: prevAllowance });
    }
  } else {
    nativeRun('undoRest', { key });
  }
  publishWorkout();
}

const webChange = change;
change = function (id, i, k, delta) {
  webChange(id, i, k, delta);
  if (k === 'reps' || k === 'repsL') syncEditedAllowance(id, i, k);
};

const webRemoveSet = removeSet;
removeSet = function (id) {
  const before = sets(id).length;
  webRemoveSet(id);
  const after = sets(id).length;
  if (after < before) {
    pruneSideProgressForExercise(id, after);
    if (typeof publishWorkout === 'function') publishWorkout();
  }
};

const webSetOrder = setOrder;
setOrder = function (id, order) {
  const hadSets = state.session.sets[id] !== undefined;
  webSetOrder(id, order);
  if (hadSets && state.session.sets[id] === undefined) {
    pruneSideProgressForExercise(id, 0);
    render();
    if (typeof publishWorkout === 'function') publishWorkout();
  }
};

function toggleWarmup(id, i) {
  const e = ex(id);
  if (!e) return;
  if (repsRL(e)) {
    const step = warmupPlan(e)[i];
    if (!step) return;
    return toggleWarmupSide(id, i, !step.doneR ? 'R' : 'L');
  }
  const step = warmupPlan(e)[i],
    key = `warmup:${id}:${i}`;
  if (!step) return;
  setWarmup(e, i, !step.done);
  const updatedPlan = warmupPlan(e);
  publishWorkout();
  render();
  if (!step.done) {
    const nextAllow = warmupNextAllowance(e, updatedPlan, i);
    nativeRun('startRest', {
      key,
      label: e.name,
      kind: 'warmup',
      seconds: step.seconds,
      allowance: nextAllow.seconds,
      allowanceReps: nextAllow.reps,
    });
  } else nativeRun('undoRest', { key });
}

function toggleWarmupSide(id, i, side) {
  const e = ex(id);
  if (!e) return;
  if (!repsRL(e)) return toggleWarmup(id, i);
  const before = warmupPlan(e)[i];
  if (!before) return;
  const wasDone = side === 'R' ? before.doneR : before.doneL;
  const nextDone = !wasDone;
  const key = `warmup:${id}:${i}:${side}`;
  setWarmupSide(e, i, side, nextDone);
  const updatedPlan = warmupPlan(e);
  const updatedStep = updatedPlan[i];
  publishWorkout();
  render();
  if (nextDone) {
    const restSeconds = updatedStep.done
      ? updatedStep.seconds
      : warmupStepRestSeconds(e, updatedStep, side);
    const nextAllow = warmupNextAllowance(e, updatedPlan, i);
    nativeRun('startRest', {
      key,
      label: e.name,
      kind: 'warmup',
      seconds: restSeconds,
      allowance: nextAllow.seconds,
      allowanceReps: nextAllow.reps,
    });
  } else {
    nativeRun('undoRest', { key });
  }
}

// ---- Exercise screen ----

function warmupBlock(e) {
  const plan = warmupPlan(e),
    part = bodyPart(e),
    sided = repsRL(e);
  const items = sided
    ? plan
        .map((s, i) => {
          const restR = warmupStepRestSeconds(e, s, 'R');
          const restL = s.seconds;
          return `<button class="warmup ${s.doneR ? 'done' : ''}" onclick="toggleWarmupSide('${e.id}',${i},'R')" aria-label="${s.doneR ? 'Undo' : 'Complete'} warm-up ${i + 1} right" aria-pressed="${s.doneR}"><span class="logged ${s.doneR ? 'yes' : ''}">${icon('check')}</span><span class="grow">${s.label} · <b>Right</b></span><span class="tiny">${restR}s rest</span></button><button class="warmup ${s.doneL ? 'done' : ''}" onclick="toggleWarmupSide('${e.id}',${i},'L')" aria-label="${s.doneL ? 'Undo' : 'Complete'} warm-up ${i + 1} left" aria-pressed="${s.doneL}"><span class="logged ${s.doneL ? 'yes' : ''}">${icon('check')}</span><span class="grow">${s.label} · <b>Left</b></span><span class="tiny">${restL}s rest</span></button>`;
        })
        .join('')
    : plan
        .map(
          (s, i) =>
            `<button class="warmup ${s.done ? 'done' : ''}" onclick="toggleWarmup('${e.id}',${i})" aria-label="${s.done ? 'Undo' : 'Complete'} warm-up ${i + 1}" aria-pressed="${s.done}"><span class="logged ${s.done ? 'yes' : ''}">${icon('check')}</span><span class="grow">${s.label}</span><span class="tiny">${s.seconds}s rest</span></button>`,
        )
        .join('');
  return `<div class="section">Warm-up <span class="tiny">· ${isFirstForPart(e) ? 'first' : 'another'} ${esc(part)} exercise today</span></div><div class="warmups">${items}</div>`;
}

function restSettingsBlock(e) {
  const sided = repsRL(e);
  const sidesRow = sided
    ? `<div class="detailrow"><div class="grow"><div class="tiny">Rest between R and L (this phone only)</div><b>${clock(restSidesTarget(e))}</b></div><button class="btn subtle small" onclick="changeRestSides('${e.id}',-1)" aria-label="Shorter rest between sides">−15s</button><button class="btn subtle small" onclick="changeRestSides('${e.id}',1)" aria-label="Longer rest between sides">+15s</button></div>`
    : '';
  const setsLabel = sided ? 'Rest between sets (this phone only)' : 'Rest after each set (this phone only)';
  return `${sidesRow}<div class="detailrow"><div class="grow"><div class="tiny">${setsLabel}</div><b>${clock(restTarget(e))}</b></div><button class="btn subtle small" onclick="changeRest('${e.id}',-1)" aria-label="Shorter rest">−15s</button><button class="btn subtle small" onclick="changeRest('${e.id}',1)" aria-label="Longer rest">+15s</button></div><div class="detailrow"><label class="grow" for="bodyPart"><span class="tiny">Body part for warm-ups (this phone only)</span></label><select class="select partselect" id="bodyPart" onchange="changePart('${e.id}',this.value)">${BODY_PARTS.map((p) => `<option ${p === bodyPart(e) ? 'selected' : ''}>${p}</option>`).join('')}</select></div>`;
}

function changeRest(id, direction) {
  const next = restTarget(ex(id)) + direction * REST_STEP;
  setExercisePref(id, { rest: Math.min(REST_MAX, Math.max(REST_MIN, next)) });
  publishWorkout();
  render();
}

function changeRestSides(id, direction) {
  const next = restSidesTarget(ex(id)) + direction * REST_STEP;
  setExercisePref(id, { restSides: Math.min(REST_MAX, Math.max(REST_MIN, next)) });
  publishWorkout();
  render();
}

function changePart(id, part) {
  setExercisePref(id, { part });
  publishWorkout();
  render();
}

function splitRLCheckmarks(html, e) {
  const rows = sets(e.id);
  for (let i = 0; i < rows.length; i++) {
    const x = rows[i];
    const side = setSideState(e, i, x);
    const singleBtn = `<button aria-label="${x.logged ? 'Undo set' : 'Complete set'}" class="logged ${x.logged ? 'yes' : ''}" onclick="toggle('${e.id}',${i})">${icon('check')}</button>`;
    const splitBtns = `<div class="rl-checks"><button aria-label="${side.r ? 'Undo' : 'Complete'} set ${i + 1} right" aria-pressed="${side.r}" class="logged rl-check ${side.r ? 'yes' : ''}" onclick="toggleSide('${e.id}',${i},'R')"><span class="rl-tag">R</span>${icon('check')}</button><button aria-label="${side.l ? 'Undo' : 'Complete'} set ${i + 1} left" aria-pressed="${side.l}" class="logged rl-check ${side.l ? 'yes' : ''}" onclick="toggleSide('${e.id}',${i},'L')"><span class="rl-tag">L</span>${icon('check')}</button></div>`;
    if (html.includes(singleBtn)) {
      html = html.replace(singleBtn, () => splitBtns);
    } else {
      console.error(`Native R/L button marker missing for set ${i}`);
    }
  }
  return html;
}

const LOG_MARKER = '<div class="section">Log working sets',
  DETAILS_MARKER = '<div class="section">Exercise details</div><div class="list">';
const webDetail = detail;
detail = function () {
  const e = ex(selected);
  let html = addBefore(webDetail(), LOG_MARKER, warmupBlock(e));
  if (repsRL(e)) html = splitRLCheckmarks(html, e);
  return html.includes(DETAILS_MARKER)
    ? html.replace(DETAILS_MARKER, () => DETAILS_MARKER + restSettingsBlock(e))
    : addBefore(html, DETAILS_MARKER, '');
};

// ---- Progression messages mirrored to Watch (dismiss on either clears both) ----

const webCelebratePR = celebratePR;
celebratePR = function (type, detail, name) {
  webCelebratePR(type, detail, name);
  const title = type === 'weight' ? 'NEW WEIGHT PR!' : 'NEW REP PR!';
  const headline =
    type === 'weight'
      ? `${detail.weight} lb · ${detail.assisted ? '−' : '+'}${Math.round(Math.abs(detail.weight - detail.previous) * 10) / 10} lb${detail.assisted ? ' assistance' : ''}`
      : `+${detail.gained} rep${detail.gained === 1 ? '' : 's'} at ${detail.weight} lb`;
  const explanation =
    type === 'weight'
      ? 'You leveled up. Keep going!'
      : `${detail.currentReps} vs ${detail.previousReps} reps across ${detail.compared} matching set${detail.compared === 1 ? '' : 's'}.`;
  activeProgressionAlert = {
    id: crypto.randomUUID(),
    tone: 'positive',
    title,
    headline,
    exercise: name,
    detail: explanation,
  };
  if (typeof publishWorkout === 'function') publishWorkout();
};

const webShowRegression = showRegression;
showRegression = function (detail, name) {
  webShowRegression(detail, name);
  const weight = detail.type === 'weight';
  const title = weight
    ? detail.assisted
      ? 'ASSISTANCE WENT UP'
      : 'WEIGHT WENT DOWN'
    : 'REPS WENT DOWN';
  const headline = weight
    ? `${detail.newWeight} lb vs ${detail.oldWeight} lb last time`
    : `${detail.currentReps} vs ${detail.previousReps} reps at ${detail.weight} lb`;
  const explanation = weight
    ? `${detail.assisted ? 'Up' : 'Down'} ${Math.round(Math.abs(detail.oldWeight - detail.newWeight) * 10) / 10} lb${detail.assisted ? ' of assistance' : ''} over ${detail.compared} matching sets.`
    : `Down ${-detail.gained} rep${detail.gained === -1 ? '' : 's'} across ${detail.compared} matching sets.`;
  activeProgressionAlert = {
    id: crypto.randomUUID(),
    tone: 'warning',
    title,
    headline,
    exercise: name,
    detail: explanation,
  };
  if (typeof publishWorkout === 'function') publishWorkout();
};

const webDismissPR = dismissPR;
dismissPR = function () {
  webDismissPR();
  if (activeProgressionAlert) {
    activeProgressionAlert = null;
    if (typeof publishWorkout === 'function') publishWorkout();
  }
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
  clearSideProgress();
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

  if (activeProgressionAlert) {
    activeProgressionAlert = null;
    webDismissPR();
  }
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

let historyChartPoints = [];

function historyDurationTicks(maxMinutes) {
  const hi = Math.max(10, maxMinutes);
  const step = hi <= 20 ? 5 : hi <= 45 ? 10 : hi <= 90 ? 20 : 30;
  const end = Math.ceil(hi / step) * step;
  const ticks = [];
  for (let v = 0; v <= end; v += step) ticks.push(v);
  return ticks;
}

function historyTimerChart() {
  const points = historyTimerSeries(state.history);
  historyChartPoints = [];
  if (!points.length) return '';
  const valuesMin = [];
  for (const p of points) {
    if (p.sessionSeconds != null) valuesMin.push(p.sessionSeconds / 60);
    if (p.overageSeconds != null) valuesMin.push(p.overageSeconds / 60);
  }
  const ticks = historyDurationTicks(Math.max(...valuesMin, 10));
  const { w, h, left, right, top, bottom } = CHART;
  const t0 = points[0].t,
    t1 = points.at(-1).t,
    y0 = ticks[0],
    y1 = ticks.at(-1);
  const x = (t, i) =>
    points.length === 1
      ? left + (w - left - right) / 2
      : t1 === t0
        ? left + (i / (points.length - 1)) * (w - left - right)
        : left + ((t - t0) / (t1 - t0)) * (w - left - right);
  const y = (min) => top + (1 - (min - y0) / (y1 - y0)) * (h - top - bottom);

  historyChartPoints = points.map((p, i) => ({
    ...p,
    x: x(p.t, i),
    ySession: p.sessionSeconds != null ? y(p.sessionSeconds / 60) : null,
    yOver: p.overageSeconds != null ? y(p.overageSeconds / 60) : null,
  }));

  const buildSeries = (key, color) => {
    let path = '';
    let drawing = false;
    const dots = [];
    for (const p of historyChartPoints) {
      const py = p[key];
      if (py == null) {
        drawing = false; // gap for sessions missing this metric; never plot as zero
        continue;
      }
      path += `${drawing ? 'L' : 'M'}${p.x.toFixed(1)},${py.toFixed(1)}`;
      drawing = true;
      dots.push(`<circle cx="${p.x.toFixed(1)}" cy="${py.toFixed(1)}" r="4" fill="${color}"/>`);
    }
    return `${path && dots.length > 1 ? `<path d="${path}" stroke="${color}"/>` : ''}${dots.join('')}`;
  };

  const grid = ticks
    .map(
      (v) =>
        `<line x1="${left}" x2="${w - right}" y1="${y(v)}" y2="${y(v)}" class="grid"/><text x="${left - 6}" y="${y(v) + 3.5}" text-anchor="end">${v}m</text>`,
    )
    .join('');
  const fmtDay = (t) =>
    new Date(t).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
  const axis =
    points.length === 1
      ? `<text x="${historyChartPoints[0].x.toFixed(1)}" y="${h - 6}" text-anchor="middle">${esc(fmtDay(t0))}</text>`
      : `<text x="${left}" y="${h - 6}">${esc(fmtDay(t0))}</text><text x="${w - right}" y="${h - 6}" text-anchor="end">${esc(fmtDay(t1))}</text>`;

  const effPoints = points.filter((p) => p.efficiencyPct != null);
  const latestEff = effPoints.at(-1);
  const avgEff = effPoints.length
    ? Math.round((effPoints.reduce((sum, p) => sum + p.efficiencyPct, 0) / effPoints.length) * 10) / 10
    : null;
  const effSummary = effPoints.length
    ? `<div class="history-chart-meta"><span class="tiny">Overtime % = overtime ÷ session time</span><span class="eff-pill">Latest ${esc(formatEfficiencyPct(latestEff.efficiencyPct))}${effPoints.length > 1 ? ` · Avg ${esc(formatEfficiencyPct(avgEff))}` : ''}</span></div>`
    : `<div class="history-chart-meta"><span class="tiny">Overtime % = overtime ÷ session time (needs both totals)</span></div>`;

  return `<div class="section">Session time &amp; overtime <span class="tiny">· ${points.length} timed ${points.length === 1 ? 'session' : 'sessions'}</span></div><div class="card chartcard history-timer-chart"><div class="chartlegend"><span><i style="background:#338ced"></i>Session time</span><span><i style="background:#ff6b70"></i>Overtime</span></div><div class="chartwrap"><svg class="chart history-chart" viewBox="0 0 ${w} ${h}" role="img" aria-label="Session time and overtime across ${points.length} sessions" onpointermove="historyChartHover(event)" onpointerdown="historyChartHover(event)" onpointerleave="historyChartHover(null)">${grid}${axis}${buildSeries('ySession', '#338ced')}${buildSeries('yOver', '#ff6b70')}<line class="cursor" x1="0" x2="0" y1="${top}" y2="${h - bottom}" visibility="hidden"/></svg><div class="charttip" id="historyChartTip" hidden></div></div>${effSummary}</div>`;
}

function historyChartTipText(p) {
  const day = new Date(p.t).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
  const parts = [];
  if (p.sessionSeconds != null) parts.push('Session ' + clock(p.sessionSeconds));
  if (p.overageSeconds != null) parts.push('Over ' + clock(p.overageSeconds));
  if (p.efficiencyPct != null) parts.push(formatEfficiencyPct(p.efficiencyPct) + ' overtime');
  parts.push(day);
  return parts.join(' · ');
}

function historyChartHover(event) {
  const tip = $('historyChartTip'),
    svg = event?.currentTarget,
    cursor = document.querySelector('svg.history-chart .cursor');
  if (!tip || !cursor) return;
  if (!event || !svg?.getBoundingClientRect) {
    tip.hidden = true;
    cursor.setAttribute('visibility', 'hidden');
    return;
  }
  const box = svg.getBoundingClientRect();
  const targetX = ((event.clientX - box.left) / box.width) * CHART.w;
  let best = null;
  for (const p of historyChartPoints)
    if (!best || Math.abs(p.x - targetX) < Math.abs(best.x - targetX)) best = p;
  if (!best) return;
  cursor.setAttribute('x1', best.x);
  cursor.setAttribute('x2', best.x);
  cursor.setAttribute('visibility', 'visible');
  tip.textContent = historyChartTipText(best);
  tip.style.left = `${Math.min(Math.max((best.x / CHART.w) * 100, 18), 82)}%`;
  tip.hidden = false;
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
      : '') +
    historyTimerChart() +
    injectHistoryTimerStats(webHistoryView())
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
    `<div class="section">Rest timer</div><div class="card"><label class="checkopt"><input type="checkbox" id="hapticsOn" ${native.haptics ? 'checked' : ''} onchange="nativeRun('setHaptics',{on:this.checked})"> <span><b>Haptics</b><small>On logging, at target zero, overtime start, and every 30s in overtime</small></span></label>${allowanceSettingsHtml()}<div class="line"></div><div class="fieldlabel">Test the timer</div><div class="actions">${[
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
    reconcileSideProgress();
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
setTimeout(() => {
  reconcileSideProgress();
  reconcileSessionTimer();
}, 0);
