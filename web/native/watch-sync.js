// The Watch side of the page. Loaded after native-ui.js.
// - publishWorkout(): sends today's workout to Swift, which passes it to the Watch.
// - drainWatch(): saves sets logged on the Watch into the workout data. Swift keeps each event until this
//   page confirms it, so nothing is lost while the page is asleep. Each event is applied once, by id.
// Rules match Workout.apply() in Core/Sources/LiftLogCore/Workout.swift, which shows the change on the Watch
// and starts the rest at once, before this page runs.

const TODAY_KEY = 'liftlog-native:today';
const APPLIED_KEY = 'liftlog-native:watch-applied';
const APPLIED_KEPT = 200;
const FRESH_MS = 60000;

function isLoggedEntryActive(l) {
  const e = ex(l.exercise);
  const hasRows = Array.isArray(state.session.sets[l.exercise]);
  const row = hasRows ? state.session.sets[l.exercise][l.set] : e ? peekSets(l.exercise)[l.set] : null;
  if (e && repsRL(e) && (l.side === 'R' || l.side === 'L')) {
    const s = setSideState(e, l.set, row);
    return l.side === 'R' ? s.r : s.l;
  }
  return !!row?.logged;
}

// {session, current, logged: [{exercise, set, side?, event?}]}: starts over when the workout is finished.
function todayRecord() {
  const saved = readNative(TODAY_KEY);
  const record =
    saved.session === state.session.date && Array.isArray(saved.logged)
      ? saved
      : { session: state.session.date, current: null, logged: [] };
  record.logged = record.logged.filter(isLoggedEntryActive);
  return record;
}

function setCurrentExercise(id) {
  writeNative(TODAY_KEY, { ...todayRecord(), current: id });
}

// Call after the row/side changed. Remembers the order sets/sides were logged in, for the Watch's Undo.
function noteLogged(id, i, event, side = null, isDone = null) {
  const record = todayRecord();
  record.logged = record.logged.filter(
    (l) => l.exercise !== id || l.set !== i || (l.side || null) !== (side || null),
  );
  const active =
    isDone != null ? !!isDone : !!state.session.sets[id]?.[i]?.logged;
  if (active) {
    record.logged.push({
      exercise: id,
      set: i,
      ...(side ? { side } : {}),
      ...(event ? { event } : {}),
    });
  }
  writeNative(TODAY_KEY, { ...record, current: id });
}

// sets() adds default rows to the session. Take them out again, or looking at them here would upload them.
function peekSets(id) {
  const had = state.session.sets[id] !== undefined;
  const rows = sets(id);
  if (!had) delete state.session.sets[id];
  return rows;
}

function weightText(e, row) {
  if (plateLoaded(e)) return plateLabel(row) + ' / side';
  const w = Number(row.weight) || 0;
  if (assisted(e)) return `${w} lb assist`;
  return w ? `${w} lb` : '';
}

function workoutForWatch() {
  const record = todayRecord();
  return {
    session: state.session.date,
    category: state.category || undefined,
    current: ex(record.current) && !ex(record.current).archived ? record.current : undefined,
    logged: record.logged,
    ...(activeProgressionAlert ? { alert: activeProgressionAlert } : {}),
    exercises: sortExercises(state.exercises.filter((e) => !e.archived)).map((e) => {
      const sided = repsRL(e);
      return {
        id: e.id,
        name: fullName(e),
        groups: groups(e),
        restSeconds: restTarget(e),
        ...(sided ? { restSidesSeconds: restSidesTarget(e) } : {}),
        bodyPart: bodyPart(e),
        warmups: warmupPlan(e).map((s) => ({
          label: s.label,
          seconds: s.seconds,
          reps: s.reps,
          done: s.done === true,
          ...(sided ? { doneR: s.doneR === true, doneL: s.doneL === true } : {}),
        })),
        sets: peekSets(e.id).map((r, i) => {
          const sideState = sided ? setSideState(e, i, r) : null;
          return {
            weight: weightText(e, r),
            reps: Math.round(Number(r.reps) || 0),
            ...(sided
              ? {
                  repsL: Math.round(Number(r.repsL ?? r.reps) || 0),
                  loggedR: sideState.r,
                  loggedL: sideState.l,
                }
              : {}),
            logged: r.logged === true,
          };
        }),
      };
    }),
  };
}

let publishQueued = false,
  published = '';
function publishWorkout() {
  if (publishQueued || !nativePlugin) return;
  publishQueued = true;
  Promise.resolve().then(() => {
    publishQueued = false;
    const message = { workout: workoutForWatch(), applied: Object.keys(readNative(APPLIED_KEY)) };
    const text = JSON.stringify(message);
    if (text === published) return;
    published = text;
    nativeCall('setWorkout', message).then(nativeUpdate, (e) => {
      published = '';
      console.error(e);
    });
  });
}

// Returns the applied target (index or {set, side}), or null when there was nothing to change.
function applyWatchEvent(event, applied) {
  if (event.kind === 'togglePause') return null;
  if (event.kind === 'dismissAlert') {
    if (activeProgressionAlert && (!event.alertId || activeProgressionAlert.id === event.alertId)) {
      activeProgressionAlert = null;
      webDismissPR();
    }
    return null;
  }
  const e = ex(event.exercise);
  if (!e) {
    if (event.kind === 'log') toast('A set from the Watch was not saved: its exercise was deleted');
    return null;
  }
  const sided = repsRL(e);
  if (event.kind === 'pick') {
    setCurrentExercise(e.id);
    return null;
  }
  if (event.kind === 'warmup') {
    const plan = warmupPlan(e);
    if (sided) {
      let idx = event.set;
      let side = event.side;
      if (idx == null || !plan[idx]) {
        idx = plan.findIndex((s) => !s.doneR || !s.doneL);
      }
      if (idx < 0 || !plan[idx]) return null;
      if (!side) side = !plan[idx].doneR ? 'R' : !plan[idx].doneL ? 'L' : null;
      if (!side) return null;
      if ((side === 'R' && plan[idx].doneR) || (side === 'L' && plan[idx].doneL)) return null;
      setWarmupSide(e, idx, side, true);
      setCurrentExercise(e.id);
      render();
      return { set: idx, side };
    }
    const idx = event.set != null ? event.set : plan.findIndex((s) => !s.done);
    if (idx < 0 || !plan[idx] || plan[idx].done) return null;
    setWarmup(e, idx, true);
    setCurrentExercise(e.id);
    render();
    return idx;
  }
  if (event.kind === 'undoWarmup') {
    const plan = warmupPlan(e);
    const idx = event.set;
    if (idx == null || !plan[idx]) return null;
    if (sided) {
      const side = event.side || (plan[idx].doneL ? 'L' : plan[idx].doneR ? 'R' : null);
      if (!side) return null;
      if ((side === 'R' && !plan[idx].doneR) || (side === 'L' && !plan[idx].doneL)) return null;
      setWarmupSide(e, idx, side, false);
      render();
      return { set: idx, side };
    }
    if (!plan[idx].done) return null;
    setWarmup(e, idx, false);
    render();
    return idx;
  }
  const rows = sets(e.id);
  if (sided) {
    if (event.kind === 'undo') {
      const prev = applied[event.undoes];
      const i = typeof prev === 'object' && prev !== null ? prev.set : (prev ?? event.set);
      if (i == null || !rows[i]) return null;
      const curState = setSideState(e, i, rows[i]);
      const side =
        (typeof prev === 'object' && prev !== null ? prev.side : null) ||
        event.side ||
        (curState.l ? 'L' : curState.r ? 'R' : null);
      if (!side) return null;
      if ((side === 'R' && !curState.r) || (side === 'L' && !curState.l)) return null;
      const after = writeSetSide(e, i, side, false, rows[i]);
      if (rows[i].logged && !(after.r && after.l)) {
        webToggle(e.id, i);
      } else {
        render();
      }
      noteLogged(e.id, i, null, side, false);
      return { set: i, side };
    }
    let i;
    let side = event.side || null;
    if (event.set != null && rows[event.set]) {
      const st = setSideState(e, event.set, rows[event.set]);
      if (side && !(side === 'R' ? st.r : st.l)) {
        i = event.set;
      } else if (!side && (!st.r || !st.l)) {
        i = event.set;
        side = !st.r ? 'R' : 'L';
      }
    }
    if (i == null) {
      i = rows.findIndex((r, idx) => !isRowComplete(e, idx, r));
      if (i < 0) {
        addSet(e.id);
        i = rows.length - 1;
      }
      side ||= nextSideForRow(e, i, rows[i]) || 'R';
    }
    if (side === 'R') {
      if (event.reps != null) rows[i].reps = event.reps;
    } else {
      const leftVal = event.repsL ?? event.reps;
      if (leftVal != null) rows[i].repsL = leftVal;
    }
    const after = writeSetSide(e, i, side, true, rows[i]);
    state.category ||= groups(e).find((c) => CATS.includes(c)) || null;
    claimFirst(e);
    if (after.r && after.l && !rows[i].logged) {
      webToggle(e.id, i);
    } else {
      save();
      render();
    }
    noteLogged(e.id, i, event.id, side, true);
    return { set: i, side };
  }
  let i;
  if (event.kind === 'undo') {
    i = applied[event.undoes] ?? event.set;
    if (!rows[i]?.logged) return null;
  } else {
    i = rows[event.set] && !rows[event.set].logged ? event.set : rows.findIndex((r) => !r.logged);
    if (i < 0) {
      addSet(e.id);
      i = rows.length - 1;
    }
    rows[i].reps = event.reps ?? rows[i].reps;
    state.category ||= groups(e).find((c) => CATS.includes(c)) || null;
    claimFirst(e);
  }
  webToggle(e.id, i); // the web app's own code: saves, uploads, checks for records
  noteLogged(e.id, i, event.kind === 'log' ? event.id : null);
  return i;
}

let draining = false;
async function drainWatch() {
  const waiting = () => {
    const applied = readNative(APPLIED_KEY);
    return (native.pending || []).filter((event) => !(event.id in applied));
  };
  if (draining || !waiting().length) return;
  draining = true;
  try {
    // Saving working sets uploads the whole database. Get the newest copy first, or a workout saved in the
    // web app since this page last ran would be overwritten. Local-only events (warmups/picks) need no pull.
    const needsCloud = waiting().some((event) => event.kind === 'log' || event.kind === 'undo');
    if (needsCloud && (!dirty || needsPull) && !(lastSyncAt && Date.now() - lastSyncAt < FRESH_MS)) {
      const before = lastSyncAt;
      await pull(true);
      // Offline in the background: leave the events with Swift until there is a connection or the app opens.
      if (lastSyncAt === before && document.hidden) return;
    }
    const applied = readNative(APPLIED_KEY);
    const events = waiting();
    for (const event of events) applied[event.id] = applyWatchEvent(event, applied) ?? -1;
    writeNative(APPLIED_KEY, Object.fromEntries(Object.entries(applied).slice(-APPLIED_KEPT)));
    const appliedIds = new Set(Object.keys(applied));
    native.pending = (native.pending || []).filter((event) => !appliedIds.has(event.id));
    rememberAppliedWatchStarts(events);
    syncSessionTimerFromNative({
      markDirty: needsCloud,
      clearWhenEmpty: events.some((event) => event.kind === 'undo' || event.kind === 'undoWarmup'),
    });
    if (dirty) push(); // now, not after the usual delay: iOS may suspend the page
    publishWorkout();
  } finally {
    draining = false;
  }
}

const watchUpdate = nativeUpdate;
nativeUpdate = function (next, options) {
  watchUpdate(next, options);
  drainWatch();
};

// Every change to the workout data goes through one of these.
const webSave = save;
save = function () {
  webSave();
  publishWorkout();
};

const webRenderStatus = renderStatus;
renderStatus = function () {
  webRenderStatus();
  publishWorkout();
};

const webOpenEx = openEx;
openEx = function (id) {
  webOpenEx(id);
  setCurrentExercise(id);
  publishWorkout();
};

window.addEventListener('online', () => drainWatch());
setTimeout(drainWatch, 0); // after main.js has loaded
