import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadApp, settle } from './helpers.mjs';
import { sampleState } from '../server/mock-server.mjs';

const watch = async (app, ...events) => {
  app.run(`Capacitor.Plugins.LiftLogNative.fromWatch(...${JSON.stringify(events)})`);
  await settle();
};
const log = (id, exercise, set, reps, extra) => ({ id, kind: 'log', exercise, set, reps, at: 1, ...extra });
const undo = (id, exercise, set, undoes) => ({ id, kind: 'undo', exercise, set, undoes, at: 2 });
const seen = (app) => app.json('Capacitor.Plugins.LiftLogNative.workout');
const loggedReps = (app, id) => (app.cloud().session.sets[id] || []).filter((r) => r.logged).map((r) => r.reps);

test('a set logged on the Watch reaches the backend with its weight and reps', async () => {
  const app = await loadApp();
  await watch(app, log('w1', 't1', 0, 11));
  const row = app.cloud().session.sets.t1[0];
  assert.deepEqual([row.logged, row.reps, row.weight], [true, 11, 50]);
  assert.equal(app.cloud().category, 'Back');
  assert.equal(app.calls('startRest').length, 0); // Swift started the rest already
  assert.deepEqual(app.json('native.pending'), []); // confirmed
});

test('the same Watch event delivered again, or after a restart, counts once', async () => {
  const app = await loadApp();
  await watch(app, log('w1', 't1', 0, 11));
  const again = await loadApp({
    data: app.cloud(),
    storage: Object.fromEntries(app.values),
    boot: { server: 'https://liftlog.test', code: 'test-only-sync-code-0001', state: { pending: [log('w1', 't1', 0, 11)] } },
  });
  await again.upload();
  assert.deepEqual(loggedReps(again, 't1'), [11]);
});

test('undo from the Watch removes exactly that set', async () => {
  const app = await loadApp();
  app.run("openEx('t1'); toggle('t1', 0)");
  await watch(app, log('w1', 't1', 0, 9), log('w2', 't1', 2, 7)); // row 0 is taken: w1 lands on row 1
  assert.deepEqual(app.json("sets('t1').map((r) => r.logged)"), [true, true, true]);
  await watch(app, undo('u1', 't1', 0, 'w1'));
  assert.deepEqual(app.json("sets('t1').map((r) => r.logged)"), [true, false, true]);
  await app.upload();
  assert.deepEqual(app.cloud().session.sets.t1.map((r) => r.logged), [true, false, true]);
  assert.deepEqual(seen(app).logged.map((l) => l.set), [0, 2]);
});

test('a whole workout from the Watch: every set, one past the planned rows, right and left reps', async () => {
  const data = sampleState();
  data.exercises[2].repsRL = true;
  const app = await loadApp({ data });
  for (let i = 0; i < 4; i++) await watch(app, log('a' + i, 't1', i, 10 - i));
  await watch(
    app,
    { id: 'p', kind: 'pick', exercise: 't3', at: 1 },
    log('b0r', 't3', 0, 12, { side: 'R' }),
    log('b0l', 't3', 0, undefined, { side: 'L', repsL: 11 }),
  );
  await app.upload();
  assert.deepEqual(loggedReps(app, 't1'), [10, 9, 8, 7]);
  assert.deepEqual([app.cloud().session.sets.t3[0].reps, app.cloud().session.sets.t3[0].repsL], [12, 11]);
  assert.equal(app.cloud().session.sets.t3[0].logged, true);
  assert.equal(seen(app).current, 't3');
  app.run('finish()');
  await app.upload();
  assert.equal(app.cloud().history[0].sets.t1.length, 4);
  assert.equal(seen(app).current, undefined);
  assert.deepEqual(seen(app).logged, []);
});

test('what the Watch is told: order, weights, rest targets; and none of it is uploaded', async () => {
  const data = sampleState();
  data.exercises.push(
    { id: 't5', name: 'Assisted pull-up', group: 'Back', groups: ['Back'], machine: '', weight: '30', notes: 'private note' },
    { id: 't6', name: 'Test squat', group: 'Legs', groups: ['Shoulders & Legs'], machine: 'M', weight: '70', plateLoaded: true, notes: '' },
    { id: 't7', name: 'Plank', group: 'Abs', groups: ['Chest & Abs'], machine: '', weight: '', notes: '' },
    { id: 't8', name: 'Old', group: 'Back', groups: ['Back'], machine: '', weight: '', notes: '', archived: true },
  );
  const app = await loadApp({ data });
  const sent = seen(app), by = (id) => sent.exercises.find((e) => e.id === id);
  assert.equal(by('t1').sets[0].weight, '50 lb');
  assert.equal(by('t5').sets[0].weight, '30 lb assist');
  assert.equal(by('t6').sets[0].weight, '45 + 25 / side');
  assert.equal(by('t6').name, 'Test squat · M');
  assert.equal(by('t7').sets[0].weight, '');
  assert.equal(by('t8'), undefined);
  assert.deepEqual([by('t1').restSeconds, by('t3').restSeconds], [150, 120]);
  assert.ok(!JSON.stringify(sent).includes('private note'));
  assert.deepEqual(app.json('state.session.sets'), {}); // looking added no rows
});

test('phone changes reach the Watch: set logged, weight, rest target, exercise opened', async () => {
  const app = await loadApp();
  app.run("openEx('t2')");
  await settle();
  assert.equal(seen(app).current, 't2');
  app.run("change('t2', 1, 'weight', 5); toggle('t2', 0); changeRest('t2', 1)");
  await settle();
  const e = seen(app).exercises.find((x) => x.id === 't2');
  assert.deepEqual(e.sets.map((s) => [s.weight, s.logged]), [['50 lb', true], ['55 lb', false], ['50 lb', false]]);
  assert.equal(e.restSeconds, 165);
  assert.deepEqual(seen(app).logged, [{ exercise: 't2', set: 0 }]);
  app.run("toggle('t2', 0)");
  await settle();
  assert.deepEqual(seen(app).logged, []);
});

// The page may have slept for days with the web app used meanwhile.
const olderPage = async (hidden) => {
  const app = await loadApp({ now: '2026-03-04T12:00:00.000Z' });
  await app.upload(); // a new device adds the built-in exercises to the cloud copy first
  const newer = app.cloud();
  newer.history = [{ id: 'web-1', date: '2026-03-05T12:00:00.000Z', category: 'Back', sets: { t2: [{ weight: 5, reps: 5, logged: true }] }, notes: {}, orders: {} }];
  app.store.map.set('shared-workout-database', JSON.stringify(newer));
  app.run(`setNow('2026-03-06T12:00:00.000Z'); document.hidden = ${hidden}`);
  return app;
};

test('a Watch set never overwrites a workout saved in the web app meanwhile', async () => {
  const app = await olderPage(true);
  await watch(app, log('w1', 't1', 0, 8));
  assert.equal(app.cloud().history[0]?.id, 'web-1');
  assert.deepEqual(loggedReps(app, 't1'), [8]);
});

test('offline in the background: the set waits with Swift, then is saved', async () => {
  const app = await olderPage(true);
  app.run("var online = Capacitor.Plugins.LiftLogNative.realFetch; Capacitor.Plugins.LiftLogNative.realFetch = async () => { throw Error('offline'); }");
  await watch(app, log('w1', 't1', 0, 8));
  assert.equal(app.json('native.pending').length, 1);
  assert.equal(app.run('dirty'), false);
  app.run('Capacitor.Plugins.LiftLogNative.realFetch = online; drainWatch()');
  await settle();
  assert.equal(app.json('native.pending').length, 0);
  assert.equal(app.cloud().history[0]?.id, 'web-1');
  assert.deepEqual(loggedReps(app, 't1'), [8]);
});

test('a set for a deleted exercise is reported and does not block the next one', async () => {
  const app = await loadApp();
  await watch(app, log('w1', 'gone', 0, 8), log('w2', 't1', 0, 8));
  assert.match(app.html('toast'), /was not saved/);
  assert.deepEqual(loggedReps(app, 't1'), [8]);
  assert.deepEqual(app.json('native.pending'), []);
});

test('Watch receives warm-up plans and warm-up ticks sync to phone without writing working-set data', async () => {
  const app = await loadApp();
  const by = (id) => seen(app).exercises.find((e) => e.id === id);
  assert.equal(by('t1').bodyPart, 'Back');
  assert.deepEqual(by('t1').warmups.map((w) => [w.seconds, w.done]), [[30, false], [60, false], [60, false]]);
  assert.deepEqual(by('t2').warmups.map((w) => [w.seconds, w.done]), [[30, false], [60, false], [60, false]]);

  // Watch ticks warm-ups 1, 2, 3 in sequence on t1
  await watch(app, { id: 'wu1', kind: 'warmup', exercise: 't1', set: 0, at: 1 });
  assert.deepEqual(by('t1').warmups.map((w) => w.done), [true, false, false]);
  assert.deepEqual(by('t2').warmups.map((w) => w.seconds), [60]); // second Back exercise now has 1x 60s
  assert.deepEqual(by('t3').warmups.map((w) => w.seconds), [30, 60, 60]); // Biceps still has 3
  assert.deepEqual(app.json('native.pending'), []);

  await watch(app, { id: 'wu2', kind: 'warmup', exercise: 't1', set: 1, at: 2 }, { id: 'wu3', kind: 'warmup', exercise: 't1', set: 2, at: 3 });
  assert.deepEqual(by('t1').warmups.map((w) => w.done), [true, true, true]);
  assert.deepEqual(app.json("warmupPlan(ex('t1')).map((s) => s.done)"), [true, true, true]);

  // Undo warm-up 3 from Watch unchecks it on phone
  await watch(app, { id: 'wu-undo', kind: 'undoWarmup', exercise: 't1', set: 2, at: 4 });
  assert.deepEqual(by('t1').warmups.map((w) => w.done), [true, true, false]);

  // Re-tick warm-up 3 on phone: publishes updated warm-ups back to Watch
  app.run("toggleWarmup('t1', 2)");
  await settle();
  assert.deepEqual(by('t1').warmups.map((w) => w.done), [true, true, true]);

  // Zero working-set data was written to the cloud during warm-ups
  assert.deepEqual(loggedReps(app, 't1'), []);
  assert.ok(!JSON.stringify(app.cloud()).includes('warmup'));

  // Now Watch logs Set 1 -> reaches backend
  await watch(app, log('s1', 't1', 0, 10));
  assert.deepEqual(loggedReps(app, 't1'), [10]);
});

test('togglePause Watch events are safely ignored by web workout sync without mutating sets', async () => {
  const app = await loadApp();
  await watch(app, { id: 'p1', kind: 'togglePause', exercise: 't1', restKey: 'set:t1:0', paused: true, at: 1 });
  assert.deepEqual(loggedReps(app, 't1'), []);
  assert.deepEqual(app.json('native.pending'), []);
});

test('the Watch hears that the session finished before it sees the next, empty one', async () => {
  const app = await loadApp();
  app.run("openEx('t1'); toggle('t1', 0)");
  await settle();
  const before = seen(app).session;
  assert.equal(before, app.json('state.session.date'));
  app.run('finish(); finish()'); // the second finds nothing to finish
  await settle();
  assert.equal(app.calls('finishSession').length, 1);
  assert.equal(seen(app).exercises.find((e) => e.id === 't1').sets.some((r) => r.logged), false);
  const names = app.json('Capacitor.Plugins.LiftLogNative.calls.map((c) => c[0])');
  assert.ok(names.indexOf('finishSession') < names.lastIndexOf('setWorkout'));
});

test('Watch first warm-up sets session timer startedAt and carries into finished history entry', async () => {
  const wuAt = Date.parse('2026-12-31T15:42:00Z');
  const setAt = Date.parse('2026-12-31T15:45:00Z');
  const app = await loadApp({ now: '2026-12-31T15:42:00.000Z' });
  await watch(app, { id: 'wu-start', kind: 'warmup', exercise: 't1', set: 0, at: wuAt });
  assert.equal(app.json('state.session.timer.startedAt'), '2026-12-31T15:42:00Z');

  await watch(app, log('set-1', 't1', 0, 8, { at: setAt }));
  assert.equal(app.cloud().session.timer.startedAt, '2026-12-31T15:42:00Z');

  app.run("setNow('2026-12-31T16:12:00.000Z'); finish()");
  await settle();
  await app.upload();
  const saved = app.cloud().history[0];
  assert.equal(saved.timer.startedAt, '2026-12-31T15:42:00Z');
  assert.equal(saved.timer.finishedAt, '2026-12-31T16:12:00Z');
  assert.equal(saved.timer.sessionSeconds, 1800);
});

test('after a PWA finish, a Watch set before pull clears old start and overage while keeping the new start and rest', async () => {
  // 15:00Z: Workout 1 starts in native, banks 40s overtime at 15:03:52Z, and leaves a running rest.
  const app = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  app.run("setNow('2026-12-31T15:03:52.000Z'); toggle('t1', 1)");
  await settle();
  await app.upload();
  assert.equal(app.cloud().session.timer.startedAt, '2026-12-31T15:00:00Z');
  assert.equal(app.cloud().session.timer.overageSeconds, 40);

  // 16:00Z: Workout 1 is finished in the PWA (moves sets to history without timer, starts fresh empty session).
  const pwaFinished = structuredClone(app.cloud());
  pwaFinished.history.unshift({
    id: 'pwa-finished-p4',
    date: '2026-12-31T16:00:00.000Z',
    category: 'Back',
    sets: pwaFinished.session.sets,
    orders: {},
    notes: {},
  });
  pwaFinished.session = { date: '2026-12-31T16:00:00.000Z', sets: {}, notes: {}, orders: {} };
  pwaFinished.category = null;
  app.store.map.set('shared-workout-database', JSON.stringify(pwaFinished));

  // 18:00Z: User logs Set 1 of Workout 2 on the Watch before the phone has pulled.
  const watchSetAt = Date.parse('2026-12-31T18:00:00.000Z');
  app.run("setNow('2026-12-31T18:00:00.000Z')");
  await watch(app, log('w-next-1', 't1', 0, 8, { at: watchSetAt, restSeconds: 150, allowanceSeconds: 42 }));
  await app.upload();

  // Old 15:00Z start and old/stale banked overage are cleared; 18:00Z start and its new rest are preserved.
  assert.deepEqual(app.calls('resetSession'), [{ keepStartedAt: watchSetAt }]);
  assert.equal(app.json('native.sessionStartedAt'), watchSetAt);
  assert.equal(app.json('native.banked'), 0);
  assert.equal(app.json('native.timer.key'), 'set:t1:0');
  assert.equal(app.json('native.timer.startedAt'), watchSetAt);
  assert.equal(app.json('native.timer.endsAt'), watchSetAt + 150000);
  assert.equal(app.cloud().session.timer.startedAt, '2026-12-31T18:00:00Z');
  assert.equal(app.cloud().session.timer.overageSeconds, 0);

  // Stop rest before overtime (18:02Z) and finish Workout 2 at 18:30Z -> 1800s session, 0s overage.
  app.run("setNow('2026-12-31T18:02:00.000Z'); nativeRun('stop')");
  await settle();
  app.run("setNow('2026-12-31T18:30:00.000Z'); finish()");
  await settle();
  await app.upload();
  const saved = app.cloud().history[0];
  assert.equal(saved.timer.startedAt, '2026-12-31T18:00:00Z');
  assert.equal(saved.timer.finishedAt, '2026-12-31T18:30:00Z');
  assert.equal(saved.timer.sessionSeconds, 1800);
  assert.equal(saved.timer.overageSeconds, 0);

  // Variant without Watch-started rest and with an earlier warm-up + working set pending together:
  // keeps earliest pending start (17:55Z), drops stale Workout 1 timer, and clears old overage.
  const app2 = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  app2.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  app2.run("setNow('2026-12-31T15:03:52.000Z'); toggle('t1', 1)");
  await settle();
  await app2.upload();
  const pwa2 = structuredClone(app2.cloud());
  pwa2.history.unshift({
    id: 'pwa-finished-p4b',
    date: '2026-12-31T16:00:00.000Z',
    category: 'Back',
    sets: pwa2.session.sets,
    orders: {},
    notes: {},
  });
  pwa2.session = { date: '2026-12-31T16:00:00.000Z', sets: {}, notes: {}, orders: {} };
  pwa2.category = null;
  app2.store.map.set('shared-workout-database', JSON.stringify(pwa2));

  const wuAt = Date.parse('2026-12-31T17:55:00.000Z');
  const setAt = Date.parse('2026-12-31T18:00:00.000Z');
  app2.run("setNow('2026-12-31T18:00:00.000Z')");
  await watch(
    app2,
    { id: 'w-next-wu', kind: 'warmup', exercise: 't1', set: 0, at: wuAt },
    log('w-next-set', 't1', 0, 8, { at: setAt }),
  );
  await app2.upload();
  assert.deepEqual(app2.calls('resetSession'), [{ keepStartedAt: wuAt }]);
  assert.equal(app2.json('native.timer'), null);
  assert.equal(app2.json('native.banked'), 0);
  assert.equal(app2.cloud().session.timer.startedAt, '2026-12-31T17:55:00Z');

  app2.run("setNow('2026-12-31T18:30:00.000Z'); finish()");
  await settle();
  await app2.upload();
  const saved2 = app2.cloud().history[0];
  assert.equal(saved2.timer.startedAt, '2026-12-31T17:55:00Z');
  assert.equal(saved2.timer.finishedAt, '2026-12-31T18:30:00Z');
  assert.equal(saved2.timer.sessionSeconds, 2100);
  assert.equal(saved2.timer.overageSeconds, 0);
});

async function pwaFinishWithoutPull(app, historyId) {
  const pwaFinished = structuredClone(app.cloud());
  pwaFinished.history.unshift({
    id: historyId,
    date: '2026-12-31T16:00:00.000Z',
    category: pwaFinished.category || 'Back',
    sets: pwaFinished.session.sets,
    orders: {},
    notes: {},
  });
  pwaFinished.session = { date: '2026-12-31T16:00:00.000Z', sets: {}, notes: {}, orders: {} };
  pwaFinished.category = null;
  app.store.map.set('shared-workout-database', JSON.stringify(pwaFinished));
}

test('after a PWA finish, Watch warm-ups applied before the first set keep the first warm-up start', async () => {
  // Probe A: PWA finish 16:00Z, native page has not pulled. Warm-ups apply without a pull, then the
  // first Watch set pulls the new session. startedAt must stay at the first warm-up, not the set.
  const app = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  await app.upload();
  await pwaFinishWithoutPull(app, 'pwa-finished-probe-a');

  const wu1 = Date.parse('2026-12-31T17:55:00.000Z');
  const wu2 = Date.parse('2026-12-31T17:57:00.000Z');
  const setAt = Date.parse('2026-12-31T18:00:00.000Z');
  app.run("setNow('2026-12-31T17:55:00.000Z')");
  await watch(app, { id: 'wu-a-1', kind: 'warmup', exercise: 't1', set: 0, at: wu1 });
  app.run("setNow('2026-12-31T17:57:00.000Z')");
  await watch(app, { id: 'wu-a-2', kind: 'warmup', exercise: 't1', set: 1, at: wu2 });
  assert.equal(app.json('native.sessionStartedAt'), wu1);

  app.run("setNow('2026-12-31T18:00:00.000Z')");
  await watch(app, log('set-a-1', 't1', 0, 8, { at: setAt, restSeconds: 150, allowanceSeconds: 42 }));
  await app.upload();
  assert.equal(app.json('native.sessionStartedAt'), wu1);
  assert.equal(app.cloud().session.timer.startedAt, '2026-12-31T17:55:00Z');

  app.run("setNow('2026-12-31T18:02:00.000Z'); nativeRun('stop')");
  await settle();
  app.run("setNow('2026-12-31T18:30:00.000Z'); finish()");
  await settle();
  await app.upload();
  const saved = app.cloud().history[0];
  assert.equal(saved.timer.startedAt, '2026-12-31T17:55:00Z');
  assert.equal(saved.timer.finishedAt, '2026-12-31T18:30:00Z');
  assert.equal(saved.timer.sessionSeconds, 2100);

  // Same warm-up-then-set sequence when the native start still belongs to the old workout.
  const app2 = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  app2.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  app2.run("setNow('2026-12-31T15:03:52.000Z'); toggle('t1', 1)");
  await settle();
  await app2.upload();
  assert.equal(app2.cloud().session.timer.startedAt, '2026-12-31T15:00:00Z');
  assert.equal(app2.cloud().session.timer.overageSeconds, 40);
  await pwaFinishWithoutPull(app2, 'pwa-finished-probe-a-old-start');

  app2.run("setNow('2026-12-31T17:55:00.000Z')");
  await watch(app2, { id: 'wu-a2-1', kind: 'warmup', exercise: 't1', set: 0, at: wu1 });
  app2.run("setNow('2026-12-31T17:57:00.000Z')");
  await watch(app2, { id: 'wu-a2-2', kind: 'warmup', exercise: 't1', set: 1, at: wu2 });
  assert.equal(app2.json('native.sessionStartedAt'), Date.parse('2026-12-31T15:00:00.000Z'));

  app2.run("setNow('2026-12-31T18:00:00.000Z')");
  await watch(app2, log('set-a2-1', 't1', 0, 8, { at: setAt, restSeconds: 150, allowanceSeconds: 42 }));
  await app2.upload();
  assert.deepEqual(app2.calls('resetSession').at(-1), { keepStartedAt: wu1 });
  assert.equal(app2.json('native.sessionStartedAt'), wu1);
  assert.equal(app2.json('native.banked'), 0);
  assert.equal(app2.cloud().session.timer.startedAt, '2026-12-31T17:55:00Z');
  assert.equal(app2.cloud().session.timer.overageSeconds, 0);

  app2.run("setNow('2026-12-31T18:02:00.000Z'); nativeRun('stop')");
  await settle();
  app2.run("setNow('2026-12-31T18:30:00.000Z'); finish()");
  await settle();
  await app2.upload();
  const saved2 = app2.cloud().history[0];
  assert.equal(saved2.timer.startedAt, '2026-12-31T17:55:00Z');
  assert.equal(saved2.timer.finishedAt, '2026-12-31T18:30:00Z');
  assert.equal(saved2.timer.sessionSeconds, 2100);
  assert.equal(saved2.timer.overageSeconds, 0);
});

test('A6: R/L side logging syncs bidirectionally between Watch and phone without diverging', async () => {
  const data = sampleState();
  data.exercises[2].repsRL = true; // t3 unilateral
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });
  app.run("openEx('t3'); changeRestSides('t3', -4)"); // 60s R<->L, 120s between sets
  await settle();
  const t3Watch = () => seen(app).exercises.find((e) => e.id === 't3');
  assert.equal(t3Watch().restSidesSeconds, 60);
  assert.equal(t3Watch().restSeconds, 120);

  // 1. Watch logs Warm-up 1 R -> phone sees doneR=true, doneL=false and publishes back to Watch
  await watch(app, { id: 'wu-r', kind: 'warmup', exercise: 't3', set: 0, side: 'R', at: Date.parse('2027-01-01T15:00:00Z'), restSeconds: 30, allowanceSeconds: 50 });
  assert.equal(t3Watch().warmups[0].doneR, true);
  assert.equal(t3Watch().warmups[0].doneL, false);

  // 2. Phone logs Warm-up 1 L -> Watch receives doneR=true, doneL=true, done=true
  app.run("toggleWarmupSide('t3', 0, 'L')");
  await settle();
  assert.equal(t3Watch().warmups[0].doneR, true);
  assert.equal(t3Watch().warmups[0].doneL, true);
  assert.equal(t3Watch().warmups[0].done, true);

  // 3. Watch logs Set 1 R (9 reps) -> phone marks loggedR=true, loggedL=false, row.logged=false, timer advances to set:t3:0:R
  const tSet1R = Date.parse('2027-01-01T15:02:00Z');
  await watch(app, log('s1-r', 't3', 0, 9, { side: 'R', at: tSet1R, restSeconds: 60, allowanceSeconds: 42 }));
  assert.equal(t3Watch().sets[0].loggedR, true);
  assert.equal(t3Watch().sets[0].loggedL, false);
  assert.equal(t3Watch().sets[0].logged, false);
  assert.equal(t3Watch().sets[0].reps, 9);
  assert.equal(app.json('native.timer.key'), 'set:t3:0:R');

  // 4. Phone logs Set 1 L -> completes Set 1 (logged=true), starts between-sets 120s rest, and publishes to Watch!
  app.run("setNow('2027-01-01T15:03:00.000Z'); toggleSide('t3', 0, 'L')");
  await settle();
  await app.upload();
  assert.equal(t3Watch().sets[0].loggedR, true);
  assert.equal(t3Watch().sets[0].loggedL, true);
  assert.equal(t3Watch().sets[0].logged, true);
  assert.equal(app.cloud().session.sets.t3[0].logged, true);
  assert.equal(app.json('native.timer.key'), 'set:t3:0:L');

  // 5. Phone logs Set 2 R -> Watch receives loggedR=true, loggedL=false; Watch logs Set 2 L -> both advance cleanly!
  app.run("toggleSide('t3', 1, 'R')");
  await settle();
  assert.equal(t3Watch().sets[1].loggedR, true);
  assert.equal(t3Watch().sets[1].loggedL, false);
  assert.equal(app.json('native.timer.key'), 'set:t3:1:R');

  const tSet2L = Date.parse('2027-01-01T15:05:00Z');
  await watch(app, log('s2-l', 't3', 1, undefined, { side: 'L', repsL: 10, at: tSet2L, restSeconds: 120, allowanceSeconds: 50 }));
  await app.upload();
  assert.equal(t3Watch().sets[1].loggedR, true);
  assert.equal(t3Watch().sets[1].loggedL, true);
  assert.equal(t3Watch().sets[1].logged, true);
  assert.equal(app.cloud().session.sets.t3[1].repsL, 10);
  assert.equal(app.json('native.timer.key'), 'set:t3:1:L');
});

test('A6 regression: Watch undo of one side on an R/L set logged without a local side record preserves the other side', async () => {
  const data = sampleState();
  data.exercises[2].repsRL = true;
  // Set 1 already logged in the PWA (no liftlog-native:sides entry on this phone)
  data.session.sets.t3 = [
    { weight: 50, reps: 10, repsL: 10, logged: true },
    { weight: 50, reps: 10, repsL: 10, logged: false },
    { weight: 50, reps: 10, repsL: 10, logged: false },
  ];
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });
  const t3Watch = () => seen(app).exercises.find((e) => e.id === 't3');
  assert.deepEqual(
    [t3Watch().sets[0].loggedR, t3Watch().sets[0].loggedL, t3Watch().sets[0].logged],
    [true, true, true],
  );

  // Watch undoes R on set 1 -> matches Swift Workout.apply(.undo): R becomes false, L stays true, logged becomes false
  await watch(app, { id: 'u-r-pwa', kind: 'undo', exercise: 't3', set: 0, side: 'R', at: 2 });
  await app.upload();
  assert.equal(app.cloud().session.sets.t3[0].logged, false);
  assert.deepEqual(app.json("setSideState(ex('t3'), 0, sets('t3')[0])"), { r: false, l: true });
  assert.deepEqual(
    [t3Watch().sets[0].loggedR, t3Watch().sets[0].loggedL, t3Watch().sets[0].logged],
    [false, true, false],
  );

  // Re-logging R from Watch completes set 1 again cleanly
  await watch(app, log('relog-r', 't3', 0, 10, { side: 'R', at: 3 }));
  await app.upload();
  assert.equal(app.cloud().session.sets.t3[0].logged, true);
  assert.deepEqual(
    [t3Watch().sets[0].loggedR, t3Watch().sets[0].loggedL, t3Watch().sets[0].logged],
    [true, true, true],
  );
});

test('A8: Progression messages (weight/reps up and down) mirror to Watch and dismiss bidirectionally', async () => {
  const data = sampleState();
  data.history = [
    {
      id: 'bench-1',
      date: '2026-12-28T15:00:00Z',
      category: 'Back',
      sets: {
        t1: [
          { weight: 50, reps: 8, logged: true },
          { weight: 50, reps: 8, logged: true },
          { weight: 50, reps: 8, logged: true },
        ],
        t2: [
          { weight: 50, reps: 8, logged: true },
          { weight: 50, reps: 8, logged: true },
          { weight: 50, reps: 8, logged: true },
        ],
      },
      notes: {},
      orders: {},
    },
  ];
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });

  // 1. Weight PR on phone -> appears in #celebration AND publishes workout.alert to Watch; dismiss on Watch clears phone!
  app.run("openEx('t1'); change('t1', 0, 'weight', 5); toggle('t1', 0)");
  await settle();
  assert.match(app.html('celebration'), /NEW WEIGHT PR!/);
  const weightAlert = seen(app).alert;
  assert.equal(weightAlert?.tone, 'positive');
  assert.equal(weightAlert?.title, 'NEW WEIGHT PR!');
  assert.match(weightAlert?.headline || '', /55 lb/);

  // Stale dismissAlert for another id does NOT clear current alert
  await watch(app, { id: 'd-stale', kind: 'dismissAlert', alertId: 'wrong-id', at: 1 });
  assert.match(app.html('celebration'), /NEW WEIGHT PR!/);
  assert.equal(seen(app).alert?.id, weightAlert.id);

  // Matching dismissAlert from Watch clears BOTH phone overlay and Watch workout.alert!
  await watch(app, { id: 'd-1', kind: 'dismissAlert', alertId: weightAlert.id, at: 2 });
  assert.equal(app.html('celebration'), '');
  assert.equal(seen(app).alert, undefined);

  // 2. Rep PR logged from Watch -> triggers on phone AND publishes alert back to Watch; dismiss on phone clears Watch!
  await watch(app, log('rep-pr', 't2', 0, 10, { at: 3 }));
  assert.match(app.html('celebration'), /NEW REP PR!/);
  const repAlert = seen(app).alert;
  assert.equal(repAlert?.tone, 'positive');
  assert.equal(repAlert?.title, 'NEW REP PR!');
  app.run('dismissPR()');
  await settle();
  assert.equal(app.html('celebration'), '');
  assert.equal(seen(app).alert, undefined);

  // 3. Reps went down regression -> publishes warning alert to Watch and clears on Watch dismiss!
  const appDown = await loadApp({ data, now: '2027-01-01T16:00:00.000Z' });
  await watch(
    appDown,
    log('r1', 't2', 0, 7, { at: 1 }),
    log('r2', 't2', 1, 7, { at: 2 }),
    log('r3', 't2', 2, 7, { at: 3 }),
  );
  assert.match(appDown.html('celebration'), /REPS WENT DOWN/);
  const downAlert = seen(appDown).alert;
  assert.equal(downAlert?.tone, 'warning');
  assert.equal(downAlert?.title, 'REPS WENT DOWN');
  await watch(appDown, { id: 'd-down', kind: 'dismissAlert', alertId: downAlert.id, at: 4 });
  assert.equal(appDown.html('celebration'), '');
  assert.equal(seen(appDown).alert, undefined);

  // 4. Weight went down regression -> publishes warning alert to Watch and clears on phone dismiss!
  appDown.run("openEx('t1'); change('t1', 0, 'weight', -5); change('t1', 1, 'weight', -5); change('t1', 2, 'weight', -5); toggle('t1', 0); toggle('t1', 1); toggle('t1', 2)");
  await settle();
  assert.match(appDown.html('celebration'), /WEIGHT WENT DOWN/);
  assert.equal(seen(appDown).alert?.tone, 'warning');
  assert.equal(seen(appDown).alert?.title, 'WEIGHT WENT DOWN');
  appDown.run('dismissPR()');
  await settle();
  assert.equal(appDown.html('celebration'), '');
  assert.equal(seen(appDown).alert, undefined);
});
