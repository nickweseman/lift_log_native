// Pure rules for rest targets, body parts and warm-ups. Everything here is stored ONLY on this phone
// (localStorage keys starting `liftlog-native:`), never in the workout data that syncs.

const REST_COMPOUND = 150,
  REST_ACCESSORY = 120,
  REST_STEP = 15,
  REST_MIN = 15,
  REST_MAX = 600;

const ALLOWANCE_SETUP_DEFAULT = 10,
  ALLOWANCE_SETUP_MIN = 0,
  ALLOWANCE_SETUP_MAX = 60,
  ALLOWANCE_PER_REP_DEFAULT = 4,
  ALLOWANCE_PER_REP_MIN = 0,
  ALLOWANCE_PER_REP_MAX = 15;

const BODY_PARTS = ['Chest', 'Back', 'Shoulders', 'Legs', 'Biceps', 'Triceps', 'Abs', 'Other'];

// Rest after each warm-up set. Reps and percentages repeat the app's own Training rules card.
const WARMUP_FIRST = [
  { seconds: 30, reps: 10, label: '10 reps @ 25%' },
  { seconds: 60, reps: 5, label: '5 reps @ 50%' },
  { seconds: 60, reps: 3, label: '3 reps @ 75%' },
];
const WARMUP_NEXT = [{ seconds: 60, reps: 5, label: '5 reps @ 50%' }];

const EX_PREFS_KEY = 'liftlog-native:exercise-prefs';
const WARMUP_KEY = 'liftlog-native:warmups';
const SIDE_KEY = 'liftlog-native:sides';
const OVERTIME_KEY = 'liftlog-native:last-overtime';

function readNative(key) {
  try {
    const value = JSON.parse(localStorage.getItem(key));
    return value && typeof value === 'object' && !Array.isArray(value) ? value : {};
  } catch {
    return {};
  }
}

function writeNative(key, value) {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {}
}

// The workout data only knows the workout group ("Back" also holds biceps), so the body part is guessed
// from the name. First match wins: "leg curl" is legs, "rear delt pec deck" is shoulders.
function guessBodyPart(e) {
  const n = (e?.name || '').toLowerCase();
  if (/\babs|abdom|\bab\b|crunch|sit-?up|plank|(knee|leg) raise/.test(n)) return 'Abs';
  if (/\bleg|calf|calves|squat|quad|hamstring|glute|lunge|\bhip\b|deadlift/.test(n)) return 'Legs';
  if (/tricep|push-?down|skull/.test(n)) return 'Triceps';
  if (/bicep|curl/.test(n)) return 'Biceps';
  if (/shoulder|delt|lateral raise|overhead|shrug|face pull/.test(n)) return 'Shoulders';
  if (/chest|bench|incline|decline|\bpec|\bfly|push-?up|\bdips?\b/.test(n)) return 'Chest';
  if (/\brow|pull-?up|chin-?up|pull-?down|\blats?\b|\bback\b/.test(n)) return 'Back';
  return e ? { 'Chest & Abs': 'Chest', Back: 'Back' }[groups(e)[0]] || 'Other' : 'Other';
}

function guessCompound(e) {
  if (['Abs', 'Biceps', 'Triceps'].includes(guessBodyPart(e))) return false;
  const n = (e?.name || '').toLowerCase();
  if (/extension|curl|raise|\bfly|pec deck|delt|calf|shrug|face pull/.test(n)) return false;
  return /press|bench|\brow|pull-?up|chin-?up|pull-?down|squat|deadlift|lunge|\bdips?\b|push-?up/.test(n);
}

const exercisePrefs = (id) => readNative(EX_PREFS_KEY)[id] || {};

function setExercisePref(id, change) {
  const all = readNative(EX_PREFS_KEY);
  all[id] = { ...all[id], ...change };
  writeNative(EX_PREFS_KEY, all);
}

function bodyPart(e) {
  const saved = exercisePrefs(e?.id).part;
  return BODY_PARTS.includes(saved) ? saved : guessBodyPart(e);
}

function restTarget(e) {
  const saved = Number(exercisePrefs(e?.id).rest);
  if (saved >= REST_MIN && saved <= REST_MAX) return saved;
  return guessCompound(e) ? REST_COMPOUND : REST_ACCESSORY;
}

// Rest between Right and Left sides for R/L split exercises (local-only).
// Defaults to the exercise's between-sets rest target until customized.
function restSidesTarget(e) {
  const saved = Number(exercisePrefs(e?.id).restSides);
  if (saved >= REST_MIN && saved <= REST_MAX) return saved;
  return restTarget(e);
}

// Local-only per-side completion for R/L split working sets (never synced into cloud sets).
// Only partial (single-side) rows need entries here; completed rows use `row.logged === true`.
// {session: ISO date, sets: {exerciseId: {rowIndex: {r: bool, l: bool}}}}
function sideProgress() {
  const sessionDate = typeof state !== 'undefined' ? state?.session?.date : null;
  const saved = readNative(SIDE_KEY);
  if (saved.session === sessionDate && saved.sets && typeof saved.sets === 'object') return saved;
  return { session: sessionDate, sets: {} };
}

function setSideState(e, i, row) {
  if (!row) return { r: false, l: false };
  if (!e || !repsRL(e)) {
    const done = !!row.logged;
    return { r: done, l: done };
  }
  if (row.logged) return { r: true, l: true };
  const entry = sideProgress().sets[e.id]?.[i];
  // Never report both sides done when row.logged is false: treat a stale {r: true, l: true} entry as cleared.
  if (entry?.r === true && entry?.l === true) return { r: false, l: false };
  return { r: entry?.r === true, l: entry?.l === true };
}

function writeSetSide(e, i, side, done, row) {
  const resolvedRow =
    row !== undefined
      ? row
      : typeof state !== 'undefined'
        ? state?.session?.sets?.[e?.id]?.[i]
        : null;
  const cur = setSideState(e, i, resolvedRow);
  const next = {
    r: side === 'R' ? !!done : !!cur.r,
    l: side === 'L' ? !!done : !!cur.l,
  };
  const prog = sideProgress();
  const byEx = (prog.sets[e.id] ||= {});
  // Store only partial (single-side) state; both-true lives on row.logged and both-false needs no entry.
  if (next.r === next.l) {
    delete byEx[i];
    if (!Object.keys(byEx).length) delete prog.sets[e.id];
  } else {
    byEx[i] = next;
  }
  writeNative(SIDE_KEY, prog);
  return next;
}

function pruneSideProgressForExercise(id, maxRows) {
  const prog = sideProgress();
  const byEx = prog.sets[id];
  if (!byEx) return;
  let changed = false;
  for (const key of Object.keys(byEx)) {
    const idx = Number(key);
    if (!Number.isInteger(idx) || idx < 0 || idx >= maxRows) {
      delete byEx[key];
      changed = true;
    }
  }
  if (!Object.keys(byEx).length) {
    delete prog.sets[id];
    changed = true;
  }
  if (changed) writeNative(SIDE_KEY, prog);
}

function clearSideProgress() {
  const sessionDate = typeof state !== 'undefined' ? state?.session?.date : null;
  writeNative(SIDE_KEY, { session: sessionDate, sets: {} });
}

function reconcileSideProgress() {
  if (typeof state === 'undefined' || !state?.session) return;
  const saved = readNative(SIDE_KEY);
  const sessionDate = state.session.date;
  if (!saved.sets || typeof saved.sets !== 'object') return;
  if (saved.session !== sessionDate) {
    if (Object.keys(saved.sets).length) clearSideProgress();
    return;
  }
  let changed = false;
  for (const [id, byIdx] of Object.entries(saved.sets)) {
    const e = typeof ex === 'function' ? ex(id) : null;
    if (!e || !repsRL(e) || !byIdx || typeof byIdx !== 'object') {
      delete saved.sets[id];
      changed = true;
      continue;
    }
    const rows = state.session.sets?.[id];
    for (const [key, entry] of Object.entries(byIdx)) {
      const idx = Number(key);
      const outOfBounds =
        !Number.isInteger(idx) || idx < 0 || (Array.isArray(rows) && idx >= rows.length);
      const row = Array.isArray(rows) ? rows[idx] : null;
      const r = entry?.r === true;
      const l = entry?.l === true;
      if (outOfBounds || row?.logged || r === l) {
        delete byIdx[key];
        changed = true;
      }
    }
    if (!Object.keys(byIdx).length) {
      delete saved.sets[id];
      changed = true;
    }
  }
  if (changed) writeNative(SIDE_KEY, saved);
}

function isRowComplete(e, i, row) {
  if (!e || !repsRL(e)) return !!row?.logged;
  const s = setSideState(e, i, row);
  return s.r && s.l;
}

function nextSideForRow(e, i, row) {
  if (!e || !repsRL(e)) return null;
  const s = setSideState(e, i, row);
  if (!s.r) return 'R';
  if (!s.l) return 'L';
  return null;
}

function hasAnyPartialSides() {
  if (typeof state === 'undefined' || !state?.session) return false;
  const setsByEx = sideProgress().sets || {};
  for (const [id, byIdx] of Object.entries(setsByEx)) {
    const e = typeof ex === 'function' ? ex(id) : null;
    if (!e || !repsRL(e)) continue;
    const rows = state.session.sets?.[id];
    for (const [key, entry] of Object.entries(byIdx || {})) {
      const idx = Number(key);
      if (!Number.isInteger(idx) || idx < 0) continue;
      if (Array.isArray(rows) && (idx >= rows.length || rows[idx]?.logged)) continue;
      const r = entry?.r === true;
      const l = entry?.l === true;
      if (r !== l) return true;
    }
  }
  return false;
}

const dayKey = (d = new Date()) => `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}`;

// {day, first: {bodyPart: exerciseId}, checked: {exerciseId: [bool]}}; starts over each day.
function warmupDay() {
  const saved = readNative(WARMUP_KEY);
  if (saved.day === dayKey() && saved.first && saved.checked) return saved;
  return { day: dayKey(), first: {}, checked: {} };
}

// Exercises with a logged set today: in the current session or a session saved today (either app).
function exercisesLoggedToday() {
  const ids = new Set();
  const add = (sets) => {
    for (const [id, rows] of Object.entries(sets || {})) if (rows.some((r) => r.logged)) ids.add(id);
  };
  add(state.session.sets);
  for (const h of state.history) if (dayKey(new Date(h.date)) === dayKey()) add(h.sets);
  return ids;
}

// Is this the first exercise for its body part today? Once an exercise is started it keeps its answer.
function isFirstForPart(e) {
  const part = bodyPart(e),
    claimed = warmupDay().first[part];
  if (claimed) return claimed === e.id;
  return ![...exercisesLoggedToday()].some((id) => id !== e.id && ex(id) && bodyPart(ex(id)) === part);
}

// Records the exercise as started, so opening a second one no longer counts as the first.
function claimFirst(e) {
  if (!isFirstForPart(e)) return;
  const day = warmupDay();
  day.first[bodyPart(e)] = e.id;
  writeNative(WARMUP_KEY, day);
}

function warmupPlan(e) {
  const checked = warmupDay().checked[e.id] || [];
  const sided = typeof repsRL === 'function' && repsRL(e);
  return (isFirstForPart(e) ? WARMUP_FIRST : WARMUP_NEXT).map((step, i) => {
    const raw = checked[i];
    if (sided) {
      const doneR = raw === true || raw?.r === true;
      const doneL = raw === true || raw?.l === true;
      return { ...step, done: doneR && doneL, doneR, doneL };
    }
    return { ...step, done: raw === true };
  });
}

function setWarmup(e, i, done) {
  if (done) claimFirst(e);
  const day = warmupDay();
  (day.checked[e.id] ||= [])[i] = done;
  writeNative(WARMUP_KEY, day);
}

function setWarmupSide(e, i, side, done) {
  if (done) claimFirst(e);
  const day = warmupDay();
  const list = (day.checked[e.id] ||= []);
  const raw = list[i];
  const curR = raw === true || raw?.r === true;
  const curL = raw === true || raw?.l === true;
  const nextR = side === 'R' ? !!done : curR;
  const nextL = side === 'L' ? !!done : curL;
  list[i] = { r: nextR, l: nextL };
  writeNative(WARMUP_KEY, day);
  return { doneR: nextR, doneL: nextL, done: nextR && nextL };
}

function warmupStepRestSeconds(e, step, side = null) {
  if (!step) return 0;
  if (typeof repsRL === 'function' && repsRL(e) && side === 'R') {
    return Math.min(step.seconds, restSidesTarget(e));
  }
  return step.seconds;
}

// ---- Set-time allowance formula (matches SetAllowance in Core/Sources/LiftLogCore/RestSession.swift) ----

function allowanceConfig(source = typeof native !== 'undefined' ? native : null) {
  const setup = Number(source?.allowanceSetup);
  const perRep = Number(source?.allowancePerRep);
  return {
    setup:
      Number.isFinite(setup) && setup >= ALLOWANCE_SETUP_MIN && setup <= ALLOWANCE_SETUP_MAX
        ? setup
        : ALLOWANCE_SETUP_DEFAULT,
    perRep:
      Number.isFinite(perRep) && perRep >= ALLOWANCE_PER_REP_MIN && perRep <= ALLOWANCE_PER_REP_MAX
        ? perRep
        : ALLOWANCE_PER_REP_DEFAULT,
  };
}

function setAllowanceSeconds(reps, repsL = null, config = allowanceConfig()) {
  const r = Math.max(0, Number(reps) || 0);
  const rl = repsL != null ? Math.max(0, Number(repsL) || 0) : 0;
  return config.setup + config.perRep * (r + rl);
}

function rowSideReps(e, row, side = null) {
  if (!row) return 0;
  if (repsRL(e) && side === 'L') return Math.max(0, Number(row.repsL ?? row.reps) || 0);
  return Math.max(0, Number(row.reps) || 0);
}

function rowReps(e, row, side = null) {
  if (!row) return 0;
  if (repsRL(e)) return rowSideReps(e, row, side || 'R');
  return Math.max(0, Number(row.reps) || 0);
}

function rowAllowance(e, row, config = allowanceConfig(), side = null) {
  if (!row) return 0;
  return setAllowanceSeconds(rowReps(e, row, side), null, config);
}

function warmupStepReps(step) {
  if (!step) return 0;
  if (step.reps != null && Number.isFinite(Number(step.reps))) return Math.max(0, Number(step.reps));
  const m = /^\s*(\d+)/.exec(step.label || '');
  return m ? Number(m[1]) : 0;
}

function warmupTotalReps(e, step) {
  return warmupStepReps(step);
}

function warmupAllowance(e, step, config = allowanceConfig()) {
  if (!step) return 0;
  return setAllowanceSeconds(warmupStepReps(step), null, config);
}

// Allowance after completing a warm-up step (or side).
// Earlier warm-up intervals keep using their own reps; the final warm-up (leading into working Set 1)
// uses Set 1's pre-populated default reps from the previous workout so Set 1 never gets a short warm-up allowance.
function warmupNextAllowance(e, plan, stepIndex, config = allowanceConfig()) {
  const allWarmupsDone = Array.isArray(plan) && plan.length > 0 && plan.every((s) => s.done);
  if (allWarmupsDone) {
    const rows = typeof peekSets === 'function' ? peekSets(e.id) : sets(e.id);
    const firstOpenIndex = rows.findIndex((r, idx) => !isRowComplete(e, idx, r));
    const idx = firstOpenIndex >= 0 ? firstOpenIndex : 0;
    const nextRow = rows[idx];
    const upcomingSide = nextRow ? nextSideForRow(e, idx, nextRow) : null;
    const reps = nextRow ? rowReps(e, nextRow, upcomingSide) : 8;
    return { seconds: setAllowanceSeconds(reps, null, config), reps };
  }
  const step = plan?.[stepIndex];
  const reps = warmupStepReps(step);
  return { seconds: setAllowanceSeconds(reps, null, config), reps };
}

// ---- Timer display. The timer itself lives in Swift (Core/Sources/LiftLogCore/RestSession.swift). ----

function clock(seconds) {
  const s = Math.max(0, Math.floor(seconds)),
    pad = (x) => String(x).padStart(2, '0'),
    h = Math.floor(s / 3600);
  return h
    ? `${h}:${pad(Math.floor((s % 3600) / 60))}:${pad(s % 60)}`
    : `${Math.floor(s / 60)}:${pad(s % 60)}`;
}

// timer: {endsAt, allowanceSeconds, pausedAt, kind, label} with times in ms (allowanceSeconds in s); banked in seconds.
function restDisplay(timer, banked, now = Date.now()) {
  const ref = timer.pausedAt ?? now,
    allowance = Math.max(0, Number(timer.allowanceSeconds) || 0),
    overtimeAt = timer.endsAt + allowance * 1000,
    leftToTarget = (timer.endsAt - ref) / 1000,
    leftInAllowance = (overtimeAt - ref) / 1000,
    overSeconds = Math.max(0, (ref - overtimeAt) / 1000),
    phase = leftToTarget > 0 ? 'resting' : allowance > 0 && leftInAllowance > 0 ? 'allowance' : 'overtime',
    over = phase === 'overtime',
    counts = timer.kind !== 'test';
  return {
    phase,
    over,
    paused: timer.pausedAt != null,
    text:
      phase === 'resting'
        ? clock(Math.ceil(leftToTarget))
        : phase === 'allowance'
          ? clock(Math.ceil(leftInAllowance))
          : '+' + clock(overSeconds),
    total: clock(banked + (over && counts ? overSeconds : 0)),
  };
}

// ---- Session timer stats (additive nullable `timer` on session & history entries, PWA-safe) ----

const SESSION_ABANDONED_MS = 12 * 3600 * 1000;

function isoSeconds(ms) {
  if (typeof ms !== 'number' || !Number.isFinite(ms)) return null;
  return new Date(Math.floor(ms / 1000) * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

function parseIsoMs(value) {
  if (typeof value !== 'string' || !value.trim()) return null;
  const ms = Date.parse(value);
  return Number.isFinite(ms) ? ms : null;
}

function nonNegativeInt(value) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) return null;
  return Math.floor(value);
}

function readAllowanceParams(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const setup = value.setupSeconds;
  const perRep = value.secondsPerRep;
  if (typeof setup !== 'number' || !Number.isFinite(setup) || setup < 0) return null;
  if (typeof perRep !== 'number' || !Number.isFinite(perRep) || perRep < 0) return null;
  return { setupSeconds: setup, secondsPerRep: perRep };
}

function hasNativeAllowanceParams(source) {
  const setup = source?.allowanceSetup ?? source?.allowance?.setupSeconds;
  const perRep = source?.allowancePerRep ?? source?.allowance?.secondsPerRep;
  return (
    typeof setup === 'number' &&
    Number.isFinite(setup) &&
    setup >= 0 &&
    typeof perRep === 'number' &&
    Number.isFinite(perRep) &&
    perRep >= 0
  );
}

// Reads the allowance parameters actually applied by the native rest timer.
// Reuses #15's `allowanceSetup` / `allowancePerRep` (default 10s setup, 4s/rep).
function allowanceParamsFromNative(source) {
  if (hasNativeAllowanceParams(source)) {
    const setup = source.allowanceSetup ?? source.allowance.setupSeconds;
    const perRep = source.allowancePerRep ?? source.allowance.secondsPerRep;
    return { setupSeconds: setup, secondsPerRep: perRep };
  }
  const cfg = allowanceConfig(source);
  return { setupSeconds: cfg.setup, secondsPerRep: cfg.perRep };
}

// Mirrors RestSession.totalOvertime(at:) / Watch total-overage display: banked + running overtime
// past `endsAt + allowanceSeconds` for working and warm-up rests (excludes set-time allowance and timer tests).
function sessionTotalOverage(timer, banked, now = Date.now()) {
  const hasBase = typeof banked === 'number' && Number.isFinite(banked) && banked >= 0;
  if (timer && timer.kind !== 'test') {
    const ref = timer.pausedAt ?? now;
    const allowance = Math.max(0, Number(timer.allowanceSeconds) || 0);
    const running = Math.max(0, (ref - (timer.endsAt + allowance * 1000)) / 1000);
    return Math.floor((hasBase ? banked : 0) + running);
  }
  return hasBase ? Math.floor(banked) : null;
}

// Mirrors RestSession.sessionAbandonedAfter (12h idle): prevents expired saved session timers from reviving.
function isSessionTimerAbandoned(saved, now = Date.now()) {
  if (!saved || saved.startedAtMs == null) return false;
  return now - saved.startedAtMs > SESSION_ABANDONED_MS;
}

// Null-safe reader for `entry.timer` on an in-progress session or history entry.
// Missing or invalid fields return null (unknown), never 0.
function readSessionTimer(entry) {
  const t = entry?.timer;
  if (!t || typeof t !== 'object' || Array.isArray(t)) return null;
  const startedAtMs = parseIsoMs(t.startedAt);
  const finishedAtMs = parseIsoMs(t.finishedAt);
  return {
    startedAt: startedAtMs != null ? t.startedAt : null,
    startedAtMs,
    finishedAt: finishedAtMs != null ? t.finishedAt : null,
    finishedAtMs,
    sessionSeconds: nonNegativeInt(t.sessionSeconds),
    overageSeconds: nonNegativeInt(t.overageSeconds),
    allowance: readAllowanceParams(t.allowance),
  };
}

function buildInProgressTimer({ startedAtMs, overageSeconds, allowance }) {
  const startedAt = isoSeconds(startedAtMs);
  const overage = nonNegativeInt(overageSeconds);
  const cleanAllowance = readAllowanceParams(allowance);
  if (!startedAt && (overage == null || overage === 0)) return null;
  return {
    ...(startedAt ? { startedAt } : {}),
    ...(overage != null ? { overageSeconds: overage } : {}),
    ...(cleanAllowance ? { allowance: cleanAllowance } : {}),
  };
}

function buildFinishedTimer({ startedAtMs, finishedAtMs, overageSeconds, allowance }) {
  const startedAt = isoSeconds(startedAtMs);
  const finishedAt = isoSeconds(finishedAtMs);
  const overage = nonNegativeInt(overageSeconds);
  const cleanAllowance = readAllowanceParams(allowance);
  if (!startedAt && (overage == null || overage === 0)) return null;
  const sessionSeconds =
    startedAt && finishedAt
      ? Math.max(0, Math.round((Date.parse(finishedAt) - Date.parse(startedAt)) / 1000))
      : null;
  return {
    ...(startedAt ? { startedAt } : {}),
    ...(finishedAt ? { finishedAt } : {}),
    ...(sessionSeconds != null ? { sessionSeconds } : {}),
    ...(overage != null ? { overageSeconds: overage } : {}),
    ...(cleanAllowance ? { allowance: cleanAllowance } : {}),
  };
}

// Efficiency definition: overtime as a percentage of total session time (lower is tighter).
// Returns null when either metric is absent or sessionSeconds is 0 (never fabricates 0%).
function overtimeEfficiencyPct(timer) {
  if (!timer || timer.sessionSeconds == null || timer.sessionSeconds <= 0 || timer.overageSeconds == null) {
    return null;
  }
  return Math.round((timer.overageSeconds / timer.sessionSeconds) * 1000) / 10;
}

function formatEfficiencyPct(pct) {
  if (pct == null || !Number.isFinite(pct)) return '';
  return (pct % 1 === 0 ? String(pct) : pct.toFixed(1)) + '%';
}

// Chronological series of sessions with stored timer data for the History chart.
// Sessions without sessionSeconds or overageSeconds are omitted (never plotted as zero).
function historyTimerSeries(history = typeof state !== 'undefined' ? state.history : []) {
  const points = [];
  for (const h of history || []) {
    const timer = readSessionTimer(h);
    if (!timer || (timer.sessionSeconds == null && timer.overageSeconds == null)) continue;
    const t = new Date(h.date).getTime();
    if (Number.isNaN(t)) continue;
    points.push({
      id: h.id,
      t,
      date: h.date,
      category: h.category || 'Workout',
      sessionSeconds: timer.sessionSeconds,
      overageSeconds: timer.overageSeconds,
      efficiencyPct: overtimeEfficiencyPct(timer),
    });
  }
  return points.sort((a, b) => a.t - b.t);
}

// Formats displayable timer stats for a history entry; omits unknown fields and returns '' when absent.
function formatTimerStats(entry) {
  const t = readSessionTimer(entry);
  if (!t) return '';
  const parts = [];
  if (t.sessionSeconds != null) parts.push('Session ' + clock(t.sessionSeconds));
  if (t.overageSeconds != null) parts.push('Overage ' + clock(t.overageSeconds));
  const pct = overtimeEfficiencyPct(t);
  if (pct != null) parts.push(formatEfficiencyPct(pct) + ' overtime');
  return parts.join(' · ');
}
