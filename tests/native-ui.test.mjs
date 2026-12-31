import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { nativeIndex, ROOT } from '../scripts/build-web.mjs';
import { loadApp, settle } from './helpers.mjs';
import { sampleState } from '../server/mock-server.mjs';

test('loads workouts through the native bridge with the sync code', async () => {
  const app = await loadApp();
  assert.equal(app.run('cloudStatus').startsWith('Synced'), true);
  assert.equal(app.run('ex("t1").name'), 'Test row');
  assert.match(app.calls('sync')[0].code, /^test-only/);
});

test('sync code never reaches localStorage; saving and removing go to the Keychain', async () => {
  const app = await loadApp({ boot: { server: 'https://liftlog.test', code: '' } });
  assert.match(app.run('cloudStatus'), /enter the sync code/);
  app.run("go('settings')");
  app.el('syncCode').value = 'test-only-sync-code-0001';
  await app.run('saveSyncCode()');
  await settle();
  assert.equal(app.run('cloudStatus').startsWith('Synced'), true);
  app.run('removeSyncCode()');
  assert.deepEqual(app.calls('setCode').map((c) => c.code), ['test-only-sync-code-0001', '']);
  assert.ok(![...app.values.keys()].some((k) => k.includes('sync-code')));
  assert.ok(![...app.values.values()].some((v) => v.includes('test-only-sync-code')));
});

test('a wrong code is rejected and not stored', async () => {
  const app = await loadApp({ boot: { server: 'https://liftlog.test', code: '' } });
  app.run("go('settings')");
  app.el('syncCode').value = 'wrong-wrong-wrong-wrong';
  await app.run('saveSyncCode()');
  assert.deepEqual(app.calls('setCode'), []);
});

test('with no server address: asks for one, uploads nothing', async () => {
  const before = JSON.stringify(sampleState());
  const app = await loadApp({ boot: {} });
  assert.match(app.html('view'), /Connect to your Lift Log/);
  app.run("setCat('Back')");
  await app.upload();
  assert.equal(app.calls('sync').length, 0);
  assert.equal(JSON.stringify(app.cloud()), before);
});

test('checking a set saves it to the backend and starts that exercise’s rest', async () => {
  const app = await loadApp();
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await app.upload();
  assert.equal(app.cloud().session.sets.t1[0].logged, true);
  assert.deepEqual({ ...app.calls('startRest')[0] }, { key: 'set:t1:0', label: 'Test row', kind: 'working', seconds: 150 });
  assert.match(app.html('restbar'), /Test row/);
  app.run("openEx('t3'); toggle('t3', 0)");
  assert.equal(app.calls('startRest')[1].seconds, 120);
  app.run("toggle('t3', 0)");
  assert.equal(app.calls('undoRest')[0].key, 'set:t3:0');
});

test('warm-ups: 30/60/60 for the first exercise of a body part, one 60 after; nothing logged', async () => {
  const app = await loadApp();
  const plan = (id) => app.json(`warmupPlan(ex('${id}')).map((s) => s.seconds)`);
  assert.deepEqual(plan('t1'), [30, 60, 60]);
  assert.deepEqual(plan('t2'), [30, 60, 60]); // nothing started yet
  app.run("setCat('Back'); openEx('t1'); toggleWarmup('t1', 0); toggleWarmup('t1', 1); toggleWarmup('t1', 2)");
  await app.upload();
  assert.deepEqual(app.calls('startRest').map((c) => [c.kind, c.seconds]), [['warmup', 30], ['warmup', 60], ['warmup', 60]]);
  assert.deepEqual(plan('t1'), [30, 60, 60]); // keeps its three
  assert.deepEqual(plan('t2'), [60]); // same body part
  assert.deepEqual(plan('t3'), [30, 60, 60]); // biceps, although its workout group is also Back
  const cloud = app.cloud();
  assert.ok(!Object.values(cloud.session.sets).flat().some((r) => r.logged));
  assert.ok(!JSON.stringify(cloud).includes('warmup'));
});

test('warm-ups: a set logged in the PWA today also counts as started', async () => {
  const data = sampleState();
  data.history = [{ id: 'h1', date: '2026-03-04T15:00:00.000Z', category: 'Back', sets: { t1: [{ weight: 5, reps: 5, logged: true }] }, notes: {}, orders: {} }];
  const app = await loadApp({ data, now: '2026-03-04T18:00:00.000Z' });
  assert.equal(app.json("warmupPlan(ex('t2')).length"), 1);
  app.run("setNow('2026-03-06T18:00:00.000Z')");
  assert.equal(app.json("warmupPlan(ex('t2')).length"), 3); // new day
});

test('unchecking a warm-up cancels its timer', async () => {
  const app = await loadApp();
  app.run("openEx('t1'); toggleWarmup('t1', 0); toggleWarmup('t1', 0)");
  assert.equal(app.calls('undoRest')[0].key, 'warmup:t1:0');
  assert.equal(app.json("warmupPlan(ex('t1'))[0].done"), false);
});

test('rest target and body part are changed per exercise and stay on this phone', async () => {
  const app = await loadApp();
  app.run("openEx('t1'); changeRest('t1', 1); changePart('t1', 'Legs')");
  await app.upload();
  assert.equal(app.run("restTarget(ex('t1'))"), 165);
  assert.equal(app.run("bodyPart(ex('t1'))"), 'Legs');
  assert.equal(app.run("restTarget(ex('t2'))"), 150);
  app.run("for (let i = 0; i < 99; i++) changeRest('t1', -1)");
  assert.equal(app.run("restTarget(ex('t1'))"), 15);
  const cloud = app.cloud();
  assert.deepEqual(cloud.exercises.find((e) => e.id === 't1'), sampleState().exercises[0]);
  assert.deepEqual(Object.keys(cloud).sort(), ['category', 'exercises', 'history', 'session']);
});

test('body part and compound guesses', async () => {
  const app = await loadApp();
  const guess = (name, groups = ['Other']) =>
    app.json(`[guessBodyPart(${JSON.stringify({ name, groups })}), guessCompound(${JSON.stringify({ name, groups })})]`);
  for (const [name, part, compound] of [
    ['Chest press', 'Chest', true], ['Incline press', 'Chest', true], ['Pec fly', 'Chest', false],
    ['Chest dips', 'Chest', true], ['Tricep dips', 'Triceps', false], ['Triceps press', 'Triceps', false],
    ['Shoulder press', 'Shoulders', true], ['Cable side deltoids', 'Shoulders', false],
    ['Rear delt · Pec deck', 'Shoulders', false], ['Seated leg curl', 'Legs', false],
    ['Calf extension on leg press', 'Legs', false], ['Leg press', 'Legs', true], ['Hack squat', 'Legs', true],
    ['Leg extension', 'Legs', false], ['Bicep curl', 'Biceps', false], ['Pull-up', 'Back', true],
    ['Assisted pull-up', 'Back', true], ['Lat pulldown', 'Back', true], ['Seated row', 'Back', true],
    ['Back extension', 'Back', false], ['Ab crunch', 'Abs', false], ['Knee raises', 'Abs', false],
    ['Abdominal machine', 'Abs', false], ['Mystery', 'Other', false],
  ]) assert.deepEqual(guess(name), [part, compound], name);
  assert.equal(guess('Mystery', ['Back'])[0], 'Back');
});

test('finishing shows total overtime; an empty session is not finished', async () => {
  const app = await loadApp();
  app.run('finish()');
  assert.equal(app.calls('finishSession').length, 0);
  app.run("setCat('Back'); toggle('t1', 0); finish()");
  await settle();
  assert.equal(app.calls('finishSession').length, 1);
  assert.match(app.html('view'), /Rest overtime in your latest workout<\/div><strong>0:00/);
  assert.equal(app.classes.has('resting'), false);
});

test('every native addition finds its place in the upstream screens', async () => {
  const app = await loadApp();
  app.run("openEx('t1')");
  const html = app.html('view');
  assert.ok(html.indexOf('class="warmups"') > 0 && html.indexOf('class="warmups"') < html.indexOf('Log working sets'));
  assert.ok(html.indexOf('Rest after each set') > html.indexOf('Exercise details'));
  app.run("go('settings')");
  assert.match(app.html('view'), /Server[\s\S]*Lift Log address[\s\S]*Save address[\s\S]*Automatic cloud sync[\s\S]*Rest timer[\s\S]*10s[\s\S]*60s[\s\S]*2 min[\s\S]*Lift Log Native · Build abc1234/);
});

test('Settings still renders Server and Rest timer even if native bridge is absent, and surfaces a warning', async () => {
  const app = await loadApp({ boot: {}, withPlugin: false });
  app.run("go('settings')");
  const html = app.html('view');
  assert.match(html, /Lift Log address[\s\S]*Save address[\s\S]*Rest timer[\s\S]*10s/);
  assert.match(html, /Native bridge unavailable/);
  assert.equal(app.run('cloudStatus').startsWith('Offline'), true);
});

test('Rest timer 10s test and working-set timer flip in-app rest bar to red overtime at zero', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("go('settings'); testRest(10)");
  await settle();
  assert.deepEqual({ ...app.calls('startRest')[0] }, { key: 'test', label: 'Timer test', kind: 'test', seconds: 10 });
  assert.match(app.html('restbar'), /class="restbox "/);
  assert.match(app.html('restbar'), /Timer test/);
  assert.match(app.html('restbar'), />0:10</);

  app.run("setNow('2026-12-30T18:00:15.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:05/);

  // Working set check starts at exercise target (150s = 2:30) and flips to red overtime with session overtime
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  assert.match(app.html('restbar'), /class="restbox "/);
  assert.match(app.html('restbar'), /Test row/);
  assert.match(app.html('restbar'), />2:30</);

  app.run("setNow('2026-12-30T18:03:05.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:20/);
  assert.match(app.html('restbar'), /Session overtime 0:20/);
});

test('timer text: countdown, overtime, pause, session total', async () => {
  const app = await loadApp();
  const show = (t, banked = 0) => app.json(`restDisplay(${JSON.stringify(t)}, ${banked}, 100000)`);
  const t = { kind: 'working', endsAt: 190000 };
  assert.deepEqual(show(t), { over: false, paused: false, text: '1:30', total: '0:00' });
  assert.deepEqual(show({ ...t, endsAt: 35000 }, 60), { over: true, paused: false, text: '+1:05', total: '2:05' });
  assert.deepEqual(show({ ...t, endsAt: 35000, kind: 'warmup' }, 60).total, '1:00');
  assert.deepEqual(show({ ...t, pausedAt: 150000 }).text, '0:40');
  assert.equal(app.run('clock(3725)'), '1:02:05');
});

test('-30s button appears beside +30s, subtracts 30s, clamps at zero, and is a no-op in overtime', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)"); // 150s (2:30)
  await settle();
  const bar = app.html('restbar');
  assert.match(bar, />-30s<\/button><button[^>]*>\+30s<\/button>/);

  await app.run("nativeRun('shorten')"); // 2:00
  assert.match(app.html('restbar'), />2:00</);

  // Move to 15s left, tap -30s -> clamps to 0:00 (not +0:15 fake overtime)
  app.run("setNow('2026-12-30T18:01:45.000Z')");
  await app.run("nativeRun('shorten')");
  assert.match(app.html('restbar'), /\+0:00/);
  assert.match(app.html('restbar'), /Session overtime 0:00/);

  // Advance 20s into overtime -> -30s is a no-op (keeps +0:20), +30s erases overtime back to 0:30
  app.run("setNow('2026-12-30T18:02:05.000Z'); tickRestBar()");
  assert.equal(app.el('restTime').textContent, '+0:20');
  await app.run("nativeRun('shorten')");
  assert.match(app.html('restbar'), /\+0:20/);
  await app.run("nativeRun('extend')");
  assert.match(app.html('restbar'), />0:30</);
  assert.match(app.html('restbar'), /Session overtime 0:00/);
});

test('checking off the final working set stops the rest timer and freezes session overtime between exercises', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1')");
  // Set 1 (0 of 3): starts 2:30 rest
  app.run("toggle('t1', 0)");
  await settle();
  assert.equal(app.calls('startRest').length, 1);
  assert.equal(app.classes.has('resting'), true);

  // Set 2 (1 of 3) at +20s overtime: starts 2:30 rest, banks 20s
  app.run("setNow('2026-12-30T18:02:50.000Z'); toggle('t1', 1)");
  await settle();
  assert.equal(app.calls('startRest').length, 2);
  assert.equal(app.json('native.banked'), 20);

  // Final set (2 of 3) at +15s overtime on set 2's rest: stops timer (no 3rd startRest), banks 15s (total 35s)
  app.run("setNow('2026-12-30T18:05:35.000Z'); toggle('t1', 2)");
  await settle();
  assert.equal(app.calls('startRest').length, 2);
  assert.deepEqual(app.calls('stopForFinalSet'), [{ key: 'set:t1:2' }]);
  assert.equal(app.json('native.timer'), null);
  assert.equal(app.json('native.banked'), 35);
  assert.equal(app.html('restbar'), '');
  assert.equal(app.classes.has('resting'), false);

  // Time spent moving to the next exercise does not add overtime; next exercise warm-up starts fresh
  app.run("setNow('2026-12-30T18:10:00.000Z'); openEx('t2'); toggleWarmup('t2', 0)");
  await settle();
  assert.equal(app.calls('startRest').length, 3);
  assert.equal(app.json('native.timer.kind'), 'warmup');
  assert.equal(app.json('native.banked'), 35);
});

test('unchecking the final working set restores the previous rest timer', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0); toggle('t1', 1)");
  await settle();
  app.run("setNow('2026-12-30T18:03:00.000Z'); toggle('t1', 2)");
  await settle();
  assert.equal(app.json('native.timer'), null);
  app.run("toggle('t1', 2)");
  await settle();
  assert.equal(app.json('native.timer.key'), 'set:t1:1');
  assert.equal(app.json('native.banked'), 0);
});

test('build stamps version query params on bundled assets and native-pre neutralizes service workers and caches', async () => {
  const built = nativeIndex(readFileSync(path.join(ROOT, 'web/upstream/index.html'), 'utf8'), { buildSha: 'deadbee' });
  assert.ok(!built.includes('manifest.webmanifest'));
  for (const asset of [
    'css/app.css?v=deadbee',
    'native/native.css?v=deadbee',
    'native/native-pre.js?v=deadbee',
    'native/rest-rules.js?v=deadbee',
    'native/native-ui.js?v=deadbee',
    'native/watch-sync.js?v=deadbee',
    'js/main.js?v=deadbee',
  ]) {
    assert.ok(built.includes(asset), `expected versioned asset ${asset} in index.html`);
  }

  // Verify native-pre.js neutralizes navigator.serviceWorker.register and cleans stale SW + CacheStorage
  let unregistered = 0;
  const deletedCaches = [];
  let realRegisterCalled = false;
  const fakeSW = {
    register: () => {
      realRegisterCalled = true;
      return Promise.resolve();
    },
    getRegistrations: () => Promise.resolve([{ unregister: () => ((unregistered += 1), Promise.resolve(true)) }]),
  };
  const fakeCaches = {
    keys: () => Promise.resolve(['pf-lift-log-old']),
    delete: (k) => (deletedCaches.push(k), Promise.resolve(true)),
  };
  const preSrc = readFileSync(path.join(ROOT, 'web/native/native-pre.js'), 'utf8');
  const fakeStorage = { getItem: () => null, setItem() {}, removeItem() {} };
  const fn = new Function('window', 'navigator', 'caches', 'localStorage', preSrc);
  const win = { fetch: async () => new Response('{}'), __liftlogBoot: {} };
  fn(win, { serviceWorker: fakeSW }, fakeCaches, fakeStorage);
  await fakeSW.register('./sw.js');
  await settle();
  assert.equal(realRegisterCalled, false, 'upstream sw.js registration must be neutralized');
  assert.equal(unregistered, 1, 'existing service worker registration must be unregistered');
  assert.deepEqual(deletedCaches, ['pf-lift-log-old'], 'stale CacheStorage entries must be deleted');
});
