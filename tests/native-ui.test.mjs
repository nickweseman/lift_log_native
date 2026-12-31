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
  // Default logged reps = 8 -> 10 + 4*8 = 42s previous-set proxy allowance
  assert.deepEqual({ ...app.calls('startRest')[0] }, {
    key: 'set:t1:0',
    label: 'Test row',
    kind: 'working',
    seconds: 150,
    allowance: 42,
    allowanceReps: 8,
    previousAllowance: 42,
  });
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
  assert.deepEqual(
    app.calls('startRest').map((c) => [c.kind, c.seconds, c.allowance, c.allowanceReps]),
    [
      ['warmup', 30, 50, 10],
      ['warmup', 60, 30, 5],
      ['warmup', 60, 22, 3],
    ],
  );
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

test('Rest timer 10s test flips to red overtime at zero; working set transitions resting -> allowance -> overtime', async () => {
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

  // Working set check starts at exercise target (150s = 2:30) with 42s allowance (8 prefilled reps)
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  assert.match(app.html('restbar'), /class="restbox "/);
  assert.match(app.html('restbar'), /Test row/);
  assert.match(app.html('restbar'), />2:30</);

  // At +150s (exact target, 18:02:45): enters amber allowance phase with 0:42 remaining and 0:00 overtime
  app.run("setNow('2026-12-30T18:02:45.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox allowance"/);
  assert.match(app.html('restbar'), /Test row · set time/);
  assert.match(app.html('restbar'), />0:42</);
  assert.match(app.html('restbar'), /Session overtime 0:00/);

  // At +170s (20s into allowance, 18:03:05): still amber allowance with 0:22 remaining and 0:00 overtime
  app.run("setNow('2026-12-30T18:03:05.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox allowance"/);
  assert.equal(app.el('restTime').textContent, '0:22');
  assert.equal(app.el('restTotal').textContent, 'Session overtime 0:00');

  // At +192s (exact target + allowance, 18:03:27): enters red overtime at +0:00
  app.run("setNow('2026-12-30T18:03:27.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:00/);
  assert.match(app.html('restbar'), /Session overtime 0:00/);

  // At +212s (target + allowance + 20s, 18:03:47): +0:20 overtime
  app.run("setNow('2026-12-30T18:03:47.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.equal(app.el('restTime').textContent, '+0:20');
  assert.equal(app.el('restTotal').textContent, 'Session overtime 0:20');
});

test('timer text: countdown, allowance, overtime, pause, session total', async () => {
  const app = await loadApp();
  const show = (t, banked = 0) => app.json(`restDisplay(${JSON.stringify(t)}, ${banked}, 100000)`);
  const t = { kind: 'working', endsAt: 190000, allowanceSeconds: 0 };
  assert.deepEqual(show(t), { phase: 'resting', over: false, paused: false, text: '1:30', total: '0:00' });
  assert.deepEqual(show({ ...t, endsAt: 35000 }, 60), { phase: 'overtime', over: true, paused: false, text: '+1:05', total: '2:05' });
  assert.deepEqual(show({ ...t, endsAt: 35000, kind: 'warmup' }, 60).total, '1:00');
  assert.deepEqual(show({ ...t, pausedAt: 150000 }).text, '0:40');
  // Allowance window (endsAt = 80s, allowance = 38s -> overtimeAt = 118s; at now=100s -> 18s left in allowance)
  assert.deepEqual(show({ kind: 'working', endsAt: 80000, allowanceSeconds: 38 }, 60), {
    phase: 'allowance',
    over: false,
    paused: false,
    text: '0:18',
    total: '1:00',
  });
  // Past allowance (endsAt = 42s, allowance = 38s -> overtimeAt = 80s; at now=100s -> +0:20 overtime)
  assert.deepEqual(show({ kind: 'working', endsAt: 42000, allowanceSeconds: 38 }, 60), {
    phase: 'overtime',
    over: true,
    paused: false,
    text: '+0:20',
    total: '1:20',
  });
  assert.equal(app.run('clock(3725)'), '1:02:05');
});

test('set-time allowance formula, Settings adjustment, and live rep-count updates before checkmark', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  // Defaults: 10s setup + 4s/rep
  assert.equal(app.run('setAllowanceSeconds(7)'), 38);
  assert.equal(app.run('setAllowanceSeconds(5)'), 30);
  assert.equal(app.run('setAllowanceSeconds(10)'), 50);

  // Settings shows Set-time allowance controls and adjusts both constants (never synced to cloud)
  app.run("go('settings')");
  assert.match(app.html('view'), /Set-time allowance[\s\S]*10s[\s\S]*4s[\s\S]*7 reps → 38s/);
  await app.run("changeAllowance('setup', 5); changeAllowance('perRep', -1)");
  assert.equal(app.run('native.allowanceSetup'), 15);
  assert.equal(app.run('native.allowancePerRep'), 3);
  assert.match(app.html('view'), /15s[\s\S]*3s[\s\S]*7 reps → 36s/);
  // Reset back to defaults 10 + 4
  await app.run("changeAllowance('setup', -5); changeAllowance('perRep', 1)");

  // Start rest after Set 1 (Set 2 has 8 prefilled reps -> 42s allowance)
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  assert.equal(app.run('native.timer.allowanceSeconds'), 42);

  // Adjust Set 2 reps from 8 -> 5 before checkmark: allowance recomputes immediately to 30s!
  app.run("change('t1', 1, 'reps', -3)");
  await settle();
  assert.equal(app.run('native.timer.allowanceSeconds'), 30);

  // At t = 185s (150 target + 30 allowance + 5s): in overtime (+0:05)
  app.run("setNow('2026-12-30T18:03:05.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:05/);

  // Raise Set 2 reps from 5 -> 10 before checkmark (50s allowance -> overtime at 200s): flips back to allowance (0:15 left)!
  app.run("change('t1', 1, 'reps', 5)");
  await settle();
  assert.equal(app.run('native.timer.allowanceSeconds'), 50);
  assert.match(app.html('restbar'), /class="restbox allowance"/);
  assert.match(app.html('restbar'), />0:15</);

  // Log Set 2 at exactly target + allowance (t = 200s) -> 0s banked overtime
  app.run("setNow('2026-12-30T18:03:20.000Z'); toggle('t1', 1)");
  await settle();
  assert.equal(app.json('native.banked'), 0);

  // Cloud payload stays clean (no allowance keys leaked into synced workout JSON)
  await app.upload();
  assert.ok(!JSON.stringify(app.cloud()).includes('allowance'));
});

test('previous-set proxy defaults displayed allowance when logged reps differ from next row; Settings preserves proxy', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  // Edit Set 1 from 8 -> 5 reps while Set 2 stays prefilled at 8, then log Set 1
  app.run("setCat('Back'); openEx('t1'); change('t1', 0, 'reps', -3); toggle('t1', 0)");
  await settle();
  assert.deepEqual({ ...app.calls('startRest')[0] }, {
    key: 'set:t1:0',
    label: 'Test row',
    kind: 'working',
    seconds: 150,
    allowance: 30,
    allowanceReps: 5,
    previousAllowance: 30,
  });
  assert.equal(app.run('native.timer.allowanceSeconds'), 30);

  // Changing Settings while Set 2 is unedited recomputes from the 5-rep proxy (15 + 4*5 = 35s), NOT Set 2's 8 reps
  app.run("go('settings')");
  await app.run("changeAllowance('setup', 5)");
  assert.equal(app.run('native.timer.allowanceSeconds'), 35);
  await app.run("changeAllowance('setup', -5)");
  assert.equal(app.run('native.timer.allowanceSeconds'), 30);

  // Editing Set 3 (not the upcoming Set 2) does not change the running allowance
  app.run("openEx('t1'); change('t1', 2, 'reps', 2)");
  await settle();
  assert.equal(app.run('native.timer.allowanceSeconds'), 30);

  // Explicitly editing upcoming Set 2 from 8 -> 6 switches displayed allowance to 10 + 4*6 = 34s
  app.run("change('t1', 1, 'reps', -2)");
  await settle();
  assert.equal(app.run('native.timer.allowanceSeconds'), 34);
  assert.equal(app.run('native.timer.allowanceReps'), 6);

  // Logging Set 2 (6 reps) at 150s + 34s + 20s = 204s banks 20s and starts Set 2's rest with 34s proxy
  app.run("setNow('2026-12-30T18:03:24.000Z'); toggle('t1', 1)");
  await settle();
  assert.equal(app.json('native.banked'), 20);
  assert.equal(app.run('native.timer.allowanceSeconds'), 34);
});

test('warm-up sets transition resting -> amber allowance -> red overtime without adding to session overtime', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggleWarmup('t1', 0)");
  await settle();
  // Warm-up 1: 30s rest + 50s allowance (10 reps @ 25%)
  assert.equal(app.run('native.timer.kind'), 'warmup');
  assert.equal(app.run('native.timer.allowanceSeconds'), 50);
  assert.match(app.html('restbar'), /class="restbox "/);
  assert.match(app.html('restbar'), /Test row · warm-up/);
  assert.match(app.html('restbar'), />0:30</);

  // At +35s (5s past 30s target): amber allowance with 0:45 remaining, 0:00 session overtime
  app.run("setNow('2026-12-30T18:00:35.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox allowance"/);
  assert.match(app.html('restbar'), /Test row · warm-up · set time/);
  assert.match(app.html('restbar'), />0:45</);
  assert.match(app.html('restbar'), /Session overtime 0:00/);

  // At +85s (5s past 30s + 50s allowance): red overtime +0:05, still 0:00 session overtime
  app.run("setNow('2026-12-30T18:01:25.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:05/);
  assert.match(app.html('restbar'), /Session overtime 0:00/);

  // Logging Set 1 afterwards banks 0 overtime from the warm-up
  app.run("toggle('t1', 0)");
  await settle();
  assert.equal(app.json('native.banked'), 0);
});

test('-30s button appears beside +30s, subtracts 30s, clamps at target, and +30s exits allowance/overtime', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)"); // 150s (2:30) + 42s allowance
  await settle();
  const bar = app.html('restbar');
  assert.match(bar, />-30s<\/button><button[^>]*>\+30s<\/button>/);

  await app.run("nativeRun('shorten')"); // 2:00
  assert.match(app.html('restbar'), />2:00</);

  // Move to 15s left, tap -30s -> clamps target at now (enters amber allowance 0:42, 0:00 overtime)
  app.run("setNow('2026-12-30T18:01:45.000Z')");
  await app.run("nativeRun('shorten')");
  assert.match(app.html('restbar'), /class="restbox allowance"/);
  assert.match(app.html('restbar'), />0:42</);
  assert.match(app.html('restbar'), /Session overtime 0:00/);

  // Advance 62s (past 42s allowance -> +0:20 overtime): -30s is a no-op, +30s erases overtime back to 0:30 resting
  app.run("setNow('2026-12-30T18:02:47.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:20/);
  await app.run("nativeRun('shorten')");
  assert.match(app.html('restbar'), /\+0:20/);
  await app.run("nativeRun('extend')");
  assert.match(app.html('restbar'), /class="restbox "/);
  assert.match(app.html('restbar'), />0:30</);
  assert.match(app.html('restbar'), /Session overtime 0:00/);
});

test('checking off the final working set stops the rest timer and freezes session overtime between exercises', async () => {
  const app = await loadApp({ now: '2026-12-30T18:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1')");
  // Set 1 (0 of 3): starts 2:30 rest + 42s allowance (8 reps -> overtime at 192s = 18:03:12)
  app.run("toggle('t1', 0)");
  await settle();
  assert.equal(app.calls('startRest').length, 1);
  assert.equal(app.classes.has('resting'), true);

  // Set 2 (1 of 3) at 18:03:32 (+20s past 150s target + 42s allowance): starts 2:30 rest, banks 20s
  app.run("setNow('2026-12-30T18:03:32.000Z'); toggle('t1', 1)");
  await settle();
  assert.equal(app.calls('startRest').length, 2);
  assert.equal(app.json('native.banked'), 20);

  // Final set (2 of 3) at 18:06:59 (+15s past 150s target + 42s allowance = 207s): stops timer, banks 15s (total 35s)
  app.run("setNow('2026-12-30T18:06:59.000Z'); toggle('t1', 2)");
  await settle();
  assert.equal(app.calls('startRest').length, 2);
  assert.deepEqual(app.calls('stopForFinalSet'), [{ key: 'set:t1:2', previousAllowance: 42 }]);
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

test('equipment label renders with boxed style (cherry-picked from lift_log#5 / 64468cf) without withdrawn emoji changes', async () => {
  const upstreamCommit = readFileSync(path.join(ROOT, 'web/UPSTREAM_COMMIT'), 'utf8').trim();
  assert.equal(upstreamCommit, '67c806f48d64ad495285ec2a32b1084f574532e0');

  const appCss = readFileSync(path.join(ROOT, 'web/upstream/css/app.css'), 'utf8');
  const machineRule = appCss.match(/\.machine\s*\{([^}]+)\}/)?.[1] || '';
  assert.ok(machineRule, 'expected .machine rule in web/upstream/css/app.css');
  assert.match(machineRule, /display:\s*inline-block/);
  assert.match(machineRule, /border:\s*1px solid #454b5e/);
  assert.match(machineRule, /background:\s*#2e3445/);
  assert.match(machineRule, /padding:\s*1px 7px/);
  assert.match(machineRule, /font-weight:\s*700/);
  assert.match(machineRule, /border-radius:\s*6px/);
  assert.doesNotMatch(machineRule, /var\(--muted\)/);

  const nativeCss = readFileSync(path.join(ROOT, 'web/native/native.css'), 'utf8');
  assert.ok(!/\.machine\b/.test(nativeCss), 'native.css must not override upstream .machine box style');

  const rawIndex = readFileSync(path.join(ROOT, 'web/upstream/index.html'), 'utf8');
  assert.doesNotMatch(rawIndex, /🏋️/);

  const data = sampleState();
  data.exercises[0].machine = 'Test Machine';
  const app = await loadApp({ data });
  assert.doesNotMatch(app.el('title').textContent, /🏋️/);
  assert.doesNotMatch(app.html('view'), /💪/);

  app.run("setCat('Back')");
  assert.match(app.html('view'), /<span class="machine">Test Machine<\/span>/);
  app.run("openEx('t1')");
  assert.match(app.html('view'), /<span class="machine">Test Machine<\/span>/);
});
