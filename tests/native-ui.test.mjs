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
      // Last warm-up (3 of 3) leads into Set 1 -> uses Set 1's prefilled 8 reps (42s), not 3 reps (22s) (A1)
      ['warmup', 60, 42, 8],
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
  await settle();
  assert.equal(app.calls('undoRest')[0].key, 'warmup:t1:0');
  assert.equal(app.json("warmupPlan(ex('t1'))[0].done"), false);
  assert.equal(app.run('state.session.timer'), undefined);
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
  // Warm-up overtime counts toward session total (A2); timer tests never count.
  assert.deepEqual(show({ ...t, endsAt: 35000, kind: 'warmup' }, 60).total, '2:05');
  assert.deepEqual(show({ ...t, endsAt: 35000, kind: 'test' }, 60).total, '1:00');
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

  // Cloud payload keeps allowance settings local (only the additive session.timer.allowance snapshot from #21 is stored)
  await app.upload();
  const cloudWithoutTimer = structuredClone(app.cloud());
  delete cloudWithoutTimer.session.timer;
  assert.ok(!JSON.stringify(cloudWithoutTimer).includes('allowance'));
  assert.deepEqual(app.cloud().session.timer.allowance, { setupSeconds: 10, secondsPerRep: 4 });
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

test('warm-up sets transition resting -> amber allowance -> red overtime and add to session overtime', async () => {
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

  // At +85s (5s past 30s + 50s allowance): red overtime +0:05, session overtime 0:05 (A2)
  app.run("setNow('2026-12-30T18:01:25.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /class="restbox over"/);
  assert.match(app.html('restbar'), /\+0:05/);
  assert.match(app.html('restbar'), /Session overtime 0:05/);

  // Logging Set 1 (8 reps -> 42s actual allowance) at +85s banks 85 - (30 + 42) = 13s overtime from warm-up -> Set 1
  app.run("toggle('t1', 0)");
  await settle();
  assert.equal(app.json('native.banked'), 13);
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

test('finished native session stores timer with startedAt, finishedAt, sessionSeconds, overageSeconds, and allowance', async () => {
  const app = await loadApp({ now: '2026-12-31T15:42:00.000Z' });
  app.run("setCat('Back'); openEx('t1')");
  // First warm-up sets session startedAt = 15:42:00Z
  app.run("toggleWarmup('t1', 0)");
  await settle();
  assert.deepEqual(app.json('state.session.timer'), {
    startedAt: '2026-12-31T15:42:00Z',
    overageSeconds: 0,
    allowance: { setupSeconds: 10, secondsPerRep: 4 },
  });

  // Set 1 at 15:43:00Z (within 30s rest + 42s Set 1 allowance -> 0s warm-up overtime; Set 1 starts 150s + 42s -> overtime 15:46:12Z)
  app.run("setNow('2026-12-31T15:43:00.000Z'); toggle('t1', 0)");
  await settle();
  // Set 2 at 15:46:52Z (+40s allowance-adjusted overtime banked; next overtime starts at 15:50:04Z)
  app.run("setNow('2026-12-31T15:46:52.000Z'); toggle('t1', 1)");
  await settle();
  assert.equal(app.json('state.session.timer.overageSeconds'), 40);

  // Final set (set 3) at 15:50:29Z (+25s allowance-adjusted overtime banked -> 65s total, timer stops)
  app.run("setNow('2026-12-31T15:50:29.000Z'); toggle('t1', 2)");
  await settle();
  assert.equal(app.json('state.session.timer.overageSeconds'), 65);
  assert.equal(app.json('native.banked'), 65);

  // Finish workout at 16:37:00Z (55 min = 3300s after first warm-up at 15:42:00Z)
  app.run("setNow('2026-12-31T16:37:00.000Z'); finish()");
  await settle();
  await app.upload();

  const saved = app.cloud().history[0];
  assert.deepEqual(saved.timer, {
    startedAt: '2026-12-31T15:42:00Z',
    finishedAt: '2026-12-31T16:37:00Z',
    sessionSeconds: 3300,
    overageSeconds: 65,
    allowance: { setupSeconds: 10, secondsPerRep: 4 },
  });
  assert.equal(
    (Date.parse(saved.timer.finishedAt) - Date.parse(saved.timer.startedAt)) / 1000,
    saved.timer.sessionSeconds,
  );
  assert.equal(app.run('state.session.timer'), undefined);
  assert.match(app.html('view'), /Session 55:00 · Overage 1:05/);
  assert.match(app.html('view'), /Rest overtime in your latest workout<\/div><strong>1:05/);

  // Editing saved session date later must keep snapshotted sessionSeconds intact
  app.run(`openEditSession('${saved.id}')`);
  app.el('editSessionDate').value = '2026-12-30';
  app.el('editSessionCategory').value = 'Back';
  app.el('editSessionNote').value = 'Felt strong';
  app.run('saveSessionEdit()');
  await app.upload();
  assert.equal(app.cloud().history[0].timer.sessionSeconds, 3300);
  assert.equal(app.cloud().history[0].timer.overageSeconds, 65);
});

test('startedAt falls back to first logged working set when no warm-up is logged, and records custom #15 allowance params', async () => {
  const app = await loadApp({
    now: '2026-12-31T16:00:00.000Z',
    boot: {
      server: 'https://liftlog.test',
      code: 'test-only-sync-code-0001',
      build: 'abc1234',
      state: { allowanceSetup: 12, allowancePerRep: 5, banked: 1070, sessionStartedAt: Date.parse('2026-12-31T15:42:00Z') },
    },
  });
  // Log all 3 sets so the final set stops the rest timer (banked stays 1070s)
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0); toggle('t1', 1); toggle('t1', 2)");
  await settle();
  app.run("setNow('2026-12-31T16:37:00.000Z'); finish()");
  await settle();
  await app.upload();

  const saved = app.cloud().history[0];
  assert.deepEqual(saved.timer, {
    startedAt: '2026-12-31T15:42:00Z',
    finishedAt: '2026-12-31T16:37:00Z',
    sessionSeconds: 3300,
    overageSeconds: 1070,
    allowance: { setupSeconds: 12, secondsPerRep: 5 },
  });
  assert.match(app.html('view'), /Session 55:00 · Overage 17:50/);

  // Fallback with no warm-up and no pre-existing startedAt: uses first working set timestamp
  const fallbackApp = await loadApp({ now: '2026-12-31T17:00:00.000Z' });
  fallbackApp.run("setCat('Back'); openEx('t1'); toggle('t1', 0); toggle('t1', 1); toggle('t1', 2)");
  await settle();
  fallbackApp.run("setNow('2026-12-31T17:30:00.000Z'); finish()");
  await settle();
  await fallbackApp.upload();
  const h = fallbackApp.cloud().history[0];
  assert.equal(h.timer.startedAt, '2026-12-31T17:00:00Z');
  assert.equal(h.timer.finishedAt, '2026-12-31T17:30:00Z');
  assert.equal(h.timer.sessionSeconds, 1800);
  assert.equal(h.timer.overageSeconds, 0);
  assert.deepEqual(h.timer.allowance, { setupSeconds: 10, secondsPerRep: 4 });
});

test('PWA round-trip: state with timer passes through upstream cleanState, JSON save/load, export/import, and /api/sync intact', async () => {
  const timer = {
    startedAt: '2026-12-31T15:42:00Z',
    finishedAt: '2026-12-31T16:37:00Z',
    sessionSeconds: 3300,
    overageSeconds: 1070,
    allowance: { setupSeconds: 10, secondsPerRep: 4 },
  };
  const inProgressTimer = {
    startedAt: '2026-12-31T18:00:00Z',
    overageSeconds: 95,
    allowance: { setupSeconds: 10, secondsPerRep: 4 },
  };
  const data = sampleState();
  data.session.timer = structuredClone(inProgressTimer);
  data.session.sets = { t1: [{ weight: 50, reps: 8, logged: true }] };
  data.history = [
    {
      id: 'hist-with-timer',
      date: '2026-12-31T16:37:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: structuredClone(timer),
    },
  ];

  // 1. Upstream cleanState + JSON stringify/parse round-trip
  const app = await loadApp({ data, now: '2026-12-31T19:00:00.000Z' });
  const cleaned = app.json(`cleanState(JSON.parse(JSON.stringify(${JSON.stringify(data)})))`);
  assert.deepEqual(cleaned.history[0].timer, timer);
  assert.deepEqual(cleaned.session.timer, inProgressTimer);

  // 2. localStorage JSON save/load preserves timer
  const stored = JSON.parse(app.values.get('pf-liftlog-v2'));
  assert.deepEqual(stored.history[0].timer, timer);
  assert.deepEqual(stored.session.timer, inProgressTimer);

  // 3. Export JSON and re-import through upstream importJSON preserves timer
  app.run('exportJSON()');
  const exportedText = app.calls('shareFile')[0].text;
  const parsedExport = JSON.parse(exportedText);
  assert.deepEqual(parsedExport.history[0].timer, timer);
  assert.deepEqual(parsedExport.session.timer, inProgressTimer);

  await app.run(`importJSON({ text: async () => ${JSON.stringify(exportedText)} })`);
  await app.upload();
  assert.deepEqual(app.cloud().history[0].timer, timer);
  assert.deepEqual(app.cloud().session.timer, inProgressTimer);
});

test('nullable and partial timer safety: absent, null, and partial timer entries load, render, export, and sync without error or fake zeros', async () => {
  const data = sampleState();
  data.session.timer = null; // explicitly null in-progress timer (e.g. PWA session)
  data.session.sets = { t1: [{ weight: 50, reps: 8, logged: true }] };
  data.history = [
    {
      id: 'pwa-no-timer',
      date: '2026-12-30T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
    },
    {
      id: 'pwa-null-timer',
      date: '2026-12-29T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: null,
    },
    {
      id: 'partial-started-only',
      date: '2026-12-28T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: { startedAt: '2026-12-28T15:00:00Z' },
    },
    {
      id: 'partial-session-only',
      date: '2026-12-27T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: { startedAt: '2026-12-27T15:00:00Z', finishedAt: '2026-12-27T15:40:00Z', sessionSeconds: 2400 },
    },
    {
      id: 'partial-overage-only',
      date: '2026-12-26T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: { overageSeconds: 185 },
    },
    {
      id: 'partial-empty-obj',
      date: '2026-12-25T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: {},
    },
  ];

  const app = await loadApp({ data });
  app.run("go('history')");
  const html = app.html('view');
  // Latest session is PWA-only (no timer) -> no overtimecard banner, no fabricated 0:00
  assert.ok(!html.includes('overtimecard'));
  assert.ok(!/\b0:00\b/.test(html));
  // Partial entries display only the known fields, never 0 for missing fields
  assert.match(html, /class="tiny timerstats">Session 40:00<\/div>/);
  assert.match(html, /class="tiny timerstats">Overage 3:05<\/div>/);
  assert.equal((html.match(/class="tiny timerstats"/g) || []).length, 2);

  // Opening each entry in session editor and returning to today works without error
  for (const h of data.history) {
    app.run(`openEditSession('${h.id}')`);
    assert.match(app.html('view'), /Edit saved session/);
  }
  app.run("go('today')");

  // Finishing a PWA-only in-progress session (with timer: null and no native timer events) omits timer on history entry
  app.run('finish()');
  await settle();
  await app.upload();
  const finished = app.cloud().history[0];
  assert.equal(finished.timer, undefined);
  assert.ok(!app.html('view').includes('overtimecard'));

  // History containing only legacy (no timer) and timer: null entries renders byte-for-byte identically to upstream PWA
  const legacyData = sampleState();
  legacyData.history = [data.history[0], data.history[1]];
  const legacyApp = await loadApp({ data: legacyData });
  assert.equal(legacyApp.run('historyView()'), legacyApp.run('webHistoryView()'));
});

test('in-progress session relaunch preserves startedAt and accumulated overage across fresh plugin and boot state', async () => {
  // Start a session: warm-up at 15:42:00Z, set 1 at 15:43:00Z (within 30s+42s warm-up allowance -> 0s;
  // 150s rest + 42s allowance -> overtime at 15:46:12Z), set 2 at 15:47:02Z (+50s -> next overtime at 15:50:14Z),
  // final set at 15:50:34Z (+20s -> 70s total)
  const first = await loadApp({ now: '2026-12-31T15:42:00.000Z' });
  first.run("setCat('Back'); openEx('t1'); toggleWarmup('t1', 0)");
  await settle();
  first.run("setNow('2026-12-31T15:43:00.000Z'); toggle('t1', 0)");
  await settle();
  first.run("setNow('2026-12-31T15:47:02.000Z'); toggle('t1', 1)");
  await settle();
  first.run("setNow('2026-12-31T15:50:34.000Z'); toggle('t1', 2)");
  await settle();
  await first.upload();

  assert.equal(first.cloud().session.timer.startedAt, '2026-12-31T15:42:00Z');
  assert.equal(first.cloud().session.timer.overageSeconds, 70);

  // Path A: relaunch with persisted Swift boot state (UserDefaults intact) + localStorage
  const withBoot = await loadApp({
    data: first.cloud(),
    storage: Object.fromEntries(first.values),
    now: '2026-12-31T16:00:00.000Z',
    boot: {
      server: 'https://liftlog.test',
      code: 'test-only-sync-code-0001',
      build: 'abc1234',
      state: { sessionStartedAt: Date.parse('2026-12-31T15:42:00Z'), banked: 70 },
    },
  });
  await withBoot.upload();
  assert.equal(withBoot.calls('restoreSessionTimer').length, 0);
  assert.equal(withBoot.json('state.session.timer.startedAt'), '2026-12-31T15:42:00Z');
  assert.equal(withBoot.json('state.session.timer.overageSeconds'), 70);

  // Path B: simulate relaunch with fresh native plugin (empty UserDefaults) but persisted localStorage + cloud
  const relaunched = await loadApp({
    data: first.cloud(),
    storage: Object.fromEntries(first.values),
    now: '2026-12-31T16:12:00.000Z',
  });
  await relaunched.upload();
  // reconcileSessionTimer restored startedAt and overageSeconds into native plugin
  assert.equal(relaunched.calls('restoreSessionTimer').length, 1);
  assert.deepEqual(relaunched.calls('restoreSessionTimer')[0], {
    startedAt: Date.parse('2026-12-31T15:42:00Z'),
    overageSeconds: 70,
  });
  assert.equal(relaunched.json('native.sessionStartedAt'), Date.parse('2026-12-31T15:42:00Z'));
  assert.equal(relaunched.json('native.banked'), 70);
  assert.equal(relaunched.json('state.session.timer.startedAt'), '2026-12-31T15:42:00Z');
  assert.equal(relaunched.json('state.session.timer.overageSeconds'), 70);

  // Finish after relaunch: startedAt and accumulated 70s overage carry into history entry
  relaunched.run('finish()');
  await settle();
  await relaunched.upload();
  const entry = relaunched.cloud().history[0];
  assert.equal(entry.timer.startedAt, '2026-12-31T15:42:00Z');
  assert.equal(entry.timer.finishedAt, '2026-12-31T16:12:00Z');
  assert.equal(entry.timer.sessionSeconds, 1800);
  assert.equal(entry.timer.overageSeconds, 70);
});

test('abandoned session timer from prior day (or Swift drop) is discarded on relaunch and never leaks into next workout', async () => {
  // Day 1 (Dec 30 15:00Z): user logs only a warm-up, never finishes
  const day1 = await loadApp({ now: '2026-12-30T15:00:00.000Z' });
  day1.run("setCat('Back'); openEx('t1'); toggleWarmup('t1', 0)");
  await settle();
  assert.equal(day1.json('state.session.timer.startedAt'), '2026-12-30T15:00:00Z');

  // Day 2 (Dec 31 15:00Z, 24h later): relaunch with empty native state (what Swift dropIfAbandoned leaves)
  const day2 = await loadApp({
    data: day1.cloud(),
    storage: Object.fromEntries(day1.values),
    now: '2026-12-31T15:00:00.000Z',
  });
  await settle();
  // Expired timer (>12h old) must be discarded and NEVER restored into Swift
  assert.equal(day2.calls('restoreSessionTimer').length, 0);
  assert.equal(day2.json('native.sessionStartedAt'), null);
  assert.equal(day2.run('state.session.timer'), undefined);

  // New workout on Day 2 from 15:00Z to 16:00Z records 3600s (not 90000s from Dec 30)
  day2.run("setCat('Back'); openEx('t1'); toggle('t1', 0); toggle('t1', 1); toggle('t1', 2)");
  await settle();
  day2.run("setNow('2026-12-31T16:00:00.000Z'); finish()");
  await settle();
  await day2.upload();
  const saved = day2.cloud().history[0];
  assert.equal(saved.timer.startedAt, '2026-12-31T15:00:00Z');
  assert.equal(saved.timer.finishedAt, '2026-12-31T16:00:00Z');
  assert.equal(saved.timer.sessionSeconds, 3600);

  // Same-day 5h-later relaunch after Swift dropped a 4h-abandoned running rest (`sessionAbandoned: true`)
  const sameDayData = sampleState();
  sameDayData.session.timer = {
    startedAt: '2026-12-31T15:00:00Z',
    overageSeconds: 45,
    allowance: { setupSeconds: 10, secondsPerRep: 4 },
  };
  const afterSwiftDrop = await loadApp({
    data: sameDayData,
    now: '2026-12-31T20:00:00.000Z',
    boot: {
      server: 'https://liftlog.test',
      code: 'test-only-sync-code-0001',
      build: 'abc1234',
      state: { timer: null, banked: 0, sessionStartedAt: null, sessionAbandoned: true },
    },
  });
  await settle();
  assert.equal(afterSwiftDrop.calls('restoreSessionTimer').length, 0);
  assert.equal(afterSwiftDrop.json('native.sessionStartedAt'), null);
  assert.equal(afterSwiftDrop.run('state.session.timer'), undefined);
});

test('finishing during running overtime stores totalOvertime matching Watch and restbar display (allowance-adjusted)', async () => {
  // Set 1 logged at 15:00:00Z (8 reps -> 150s rest + 42s allowance = 192s -> overtime starts 15:03:12Z)
  const app = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();

  // Advance to 120s into overtime (15:05:12Z): restbar shows "Session overtime 2:00"
  app.run("setNow('2026-12-31T15:05:12.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /Session overtime 2:00/);

  // Finish while rest timer is still running in overtime: overageSeconds must be 120 (matching Watch/restbar)
  app.run('finish()');
  await settle();
  await app.upload();
  const saved = app.cloud().history[0];
  assert.deepEqual(saved.timer, {
    startedAt: '2026-12-31T15:00:00Z',
    finishedAt: '2026-12-31T15:05:12Z',
    sessionSeconds: 312,
    overageSeconds: 120,
    allowance: { setupSeconds: 10, secondsPerRep: 4 },
  });
  assert.match(app.html('view'), /Session 5:12 · Overage 2:00/);

  // Finishing while inside the allowance window (15:02:50Z: 20s past target, still 22s left in 42s allowance) stores 0 overage
  const allowApp = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  allowApp.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  allowApp.run("setNow('2026-12-31T15:02:50.000Z'); tickRestBar()");
  assert.match(allowApp.html('restbar'), /Session overtime 0:00/);
  allowApp.run('finish()');
  await settle();
  await allowApp.upload();
  assert.equal(allowApp.cloud().history[0].timer.overageSeconds, 0);

  // Finishing with BOTH banked overtime (30s) and running overtime (120s) stores 150s (2:30)
  const bothApp = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  bothApp.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  // Set 2 at 15:03:42Z -> 30s banked; next overtime starts at 15:06:54Z
  bothApp.run("setNow('2026-12-31T15:03:42.000Z'); toggle('t1', 1)");
  await settle();
  // Finish at 15:08:54Z (+120s running -> 150s total)
  bothApp.run("setNow('2026-12-31T15:08:54.000Z'); tickRestBar()");
  assert.match(bothApp.html('restbar'), /Session overtime 2:30/);
  bothApp.run('finish()');
  await settle();
  await bothApp.upload();
  assert.equal(bothApp.cloud().history[0].timer.overageSeconds, 150);
});

test('pulling a new session after a PWA finish clears native session start and overage without polluting cloud', async () => {
  // 15:00Z: user logs set 1 in native, then set 2 with 40s overtime banked, and syncs to cloud
  const app = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
  await settle();
  app.run("setNow('2026-12-31T15:03:52.000Z'); toggle('t1', 1)");
  await settle();
  await app.upload();
  assert.equal(app.cloud().session.timer.startedAt, '2026-12-31T15:00:00Z');
  assert.equal(app.cloud().session.timer.overageSeconds, 40);

  // 16:00Z: workout is finished in the PWA (moves sets to history without timer, creates a fresh empty session)
  const pwaFinished = structuredClone(app.cloud());
  pwaFinished.history.unshift({
    id: 'pwa-finished-1',
    date: '2026-12-31T16:00:00.000Z',
    category: 'Back',
    sets: pwaFinished.session.sets,
    orders: {},
    notes: {},
  });
  pwaFinished.session = { date: '2026-12-31T16:00:00.000Z', sets: {}, notes: {}, orders: {} };
  pwaFinished.category = null;
  app.store.map.set('shared-workout-database', JSON.stringify(pwaFinished));

  // 16:05Z: native pulls the new session from cloud
  app.run("setNow('2026-12-31T16:05:00.000Z')");
  await app.run('pull(true)');
  await settle();

  // Native session timer must be cleared, new session must have no timer, and nothing is marked dirty/uploaded
  assert.equal(app.calls('resetSession').length, 1);
  assert.equal(app.json('native.sessionStartedAt'), null);
  assert.equal(app.json('native.banked'), 0);
  assert.equal(app.json('native.timer'), null);
  assert.equal(app.run('state.session.timer'), undefined);
  assert.equal(app.run('dirty'), false);
  await app.upload();
  assert.equal(app.cloud().session.timer, undefined);

  // 16:10Z -> 16:40Z: next workout starts fresh (does not inherit 15:00Z start or 40s overage)
  app.run("setNow('2026-12-31T16:10:00.000Z'); setCat('Back'); openEx('t1'); toggle('t1', 0); toggle('t1', 1); toggle('t1', 2)");
  await settle();
  app.run("setNow('2026-12-31T16:40:00.000Z'); finish()");
  await settle();
  await app.upload();
  const nextSaved = app.cloud().history[0];
  assert.equal(nextSaved.timer.startedAt, '2026-12-31T16:10:00Z');
  assert.equal(nextSaved.timer.finishedAt, '2026-12-31T16:40:00Z');
  assert.equal(nextSaved.timer.sessionSeconds, 1800);
  assert.equal(nextSaved.timer.overageSeconds, 0);
});

async function closeEmptyNativeSession(app) {
  // Preview does not run #16 reconcileWorkout. Empty the native session the way Swift does after
  // Stop + unchecking the only set, then publish that closed state to the page without clearWhenEmpty.
  await app.run('Capacitor.Plugins.LiftLogNative.resetSession()');
  await settle();
}

test('empty closed session drops leftover timer and does not restore it on pull or the next workout', async () => {
  // Probe B: set logged by mistake, Stop, uncheck. Native session closes with nothing logged.
  const runProbe = async ({ pullBeforeNext }) => {
    const app = await loadApp({ now: '2026-12-31T15:00:00.000Z' });
    app.run("setCat('Back'); openEx('t1'); toggle('t1', 0)");
    await settle();
    await app.upload();
    assert.equal(app.json('state.session.timer.startedAt'), '2026-12-31T15:00:00Z');

    app.run("nativeRun('stop')");
    await settle();
    app.run("toggle('t1', 0)");
    await settle();
    await closeEmptyNativeSession(app);

    assert.equal(app.json('native.sessionStartedAt'), null);
    assert.equal(app.run('state.session.timer'), undefined);
    assert.equal(
      Object.values(app.json('state.session.sets') || {}).some((rows) => rows.some((r) => r.logged)),
      false,
    );

    if (pullBeforeNext) {
      const restoresBefore = app.calls('restoreSessionTimer').length;
      await app.run('pull(true)');
      await settle();
      assert.equal(app.calls('restoreSessionTimer').length, restoresBefore);
      assert.equal(app.json('native.sessionStartedAt'), null);
      assert.equal(app.run('state.session.timer'), undefined);
    }

    app.run("setNow('2026-12-31T15:40:00.000Z'); setCat('Back'); openEx('t1'); toggle('t1', 0)");
    await settle();
    app.run("setNow('2026-12-31T16:10:00.000Z'); finish()");
    await settle();
    await app.upload();
    const saved = app.cloud().history[0];
    assert.equal(saved.timer.startedAt, '2026-12-31T15:40:00Z');
    assert.equal(saved.timer.finishedAt, '2026-12-31T16:10:00Z');
    assert.equal(saved.timer.sessionSeconds, 1800);
    return app;
  };

  await runProbe({ pullBeforeNext: true });
  await runProbe({ pullBeforeNext: false });
});

function pwaFinishedCloud(previous, historyId) {
  const pwaFinished = structuredClone(previous);
  pwaFinished.history.unshift({
    id: historyId,
    date: '2026-12-31T16:10:00.000Z',
    category: 'Back',
    sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
    orders: {},
    notes: {},
  });
  pwaFinished.session = { date: '2026-12-31T16:10:00.000Z', sets: {}, notes: {}, orders: {} };
  pwaFinished.category = null;
  return pwaFinished;
}

test('discarding a leftover timer at launch never overwrites a PWA workout saved while offline', async () => {
  // Probe C: 12-30 warm-up only, fully synced. 12-31 a workout is finished in the PWA. Native
  // relaunches after Swift dropped the old session. Warm-ups reset each day, so the leftover
  // timer is discarded; that discard must not mark the stale local copy dirty.
  const emptiedNative = {
    server: 'https://liftlog.test',
    code: 'test-only-sync-code-0001',
    build: 'abc1234',
    state: { timer: null, banked: 0, sessionStartedAt: null, sessionAbandoned: true },
  };

  const launchAfterPwaFinish = async ({ logWarmup, failFirstPull }) => {
    const day1 = await loadApp({ now: '2026-12-30T15:00:00.000Z' });
    if (logWarmup) {
      day1.run("setCat('Back'); openEx('t1'); toggleWarmup('t1', 0)");
      await settle();
      await day1.upload();
      assert.equal(day1.cloud().session.timer.startedAt, '2026-12-30T15:00:00Z');
    } else {
      await day1.upload();
    }

    const historyId = logWarmup ? 'pwa-workout-c' : 'pwa-workout-c-control';
    const cloud = pwaFinishedCloud(day1.cloud(), historyId);
    const relaunched = await loadApp({
      data: cloud,
      storage: Object.fromEntries(day1.values),
      now: '2026-12-31T17:00:00.000Z',
      boot: emptiedNative,
      failFetch: failFirstPull,
    });
    await relaunched.upload();

    if (failFirstPull) {
      assert.equal(relaunched.run('dirty'), false);
      assert.equal(relaunched.cloud().history[0].id, historyId);
      relaunched.setOffline(false);
      await relaunched.run('pull(true)');
      await settle();
    }

    assert.equal(relaunched.cloud().history[0].id, historyId);
    assert.equal(relaunched.json('state.history[0].id'), historyId);
    assert.equal(
      Object.values(relaunched.json('state.session.sets') || {}).some((rows) => rows.some((r) => r.logged)),
      false,
    );
    return relaunched;
  };

  await launchAfterPwaFinish({ logWarmup: true, failFirstPull: false });
  await launchAfterPwaFinish({ logWarmup: true, failFirstPull: true });
  await launchAfterPwaFinish({ logWarmup: false, failFirstPull: true });
});

test('A1: Set 1 allowance uses pre-populated default reps from previous workout after 3-rep or 5-rep last warm-up', async () => {
  const data = sampleState();
  // Previous workout had 8 reps on t1 and t2 so Set 1 pre-populates at 8 reps (10 + 4*8 = 42s)
  data.history = [
    {
      id: 'prev-1',
      date: '2026-12-28T15:00:00Z',
      category: 'Back',
      sets: {
        t1: [
          { weight: 90, reps: 8, logged: true },
          { weight: 90, reps: 8, logged: true },
          { weight: 90, reps: 8, logged: true },
        ],
        t2: [
          { weight: 70, reps: 8, logged: true },
          { weight: 70, reps: 8, logged: true },
          { weight: 70, reps: 8, logged: true },
        ],
      },
      notes: {},
      orders: {},
    },
  ];
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1')");
  // First exercise for Back: 3 warm-ups (10, 5, 3 reps)
  app.run("toggleWarmup('t1', 0)"); // warm-up 1 -> warm-up 2: uses 10 reps (50s)
  app.run("toggleWarmup('t1', 1)"); // warm-up 2 -> warm-up 3: uses 5 reps (30s)
  app.run("toggleWarmup('t1', 2)"); // last warm-up (3 reps) -> Set 1: uses default 8 reps (42s)!
  await settle();
  assert.deepEqual(
    app.calls('startRest').map((c) => [c.key, c.seconds, c.allowance, c.allowanceReps]),
    [
      ['warmup:t1:0', 30, 50, 10],
      ['warmup:t1:1', 60, 30, 5],
      ['warmup:t1:2', 60, 42, 8],
    ],
  );

  // Subsequent exercise for same body part (t2): 1 warm-up (5 reps) -> Set 1: uses default 8 reps (42s), not 5 (30s)!
  app.run("openEx('t2'); toggleWarmup('t2', 0)");
  await settle();
  const t2Call = app.calls('startRest').at(-1);
  assert.deepEqual([t2Call.key, t2Call.seconds, t2Call.allowance, t2Call.allowanceReps], ['warmup:t2:0', 60, 42, 8]);
});

test('A2: Session overtime total includes warm-up -> Set 1 overage (Jan 1 Shoulder Press sequence)', async () => {
  const app = await loadApp({ now: '2027-01-01T15:00:00.000Z' });
  app.run("setCat('Back'); openEx('t1')");
  // Complete warm-ups 1, 2, 3 (last warm-up at 15:02:00Z -> 60s rest + 42s Set 1 allowance = overtime at 15:03:42Z)
  app.run("toggleWarmup('t1', 0)");
  app.run("setNow('2027-01-01T15:00:40.000Z'); toggleWarmup('t1', 1)");
  app.run("setNow('2027-01-01T15:02:00.000Z'); toggleWarmup('t1', 2)");
  await settle();

  // Set 1 logged at 15:04:42Z -> exactly 60s over warm-up -> Set 1 allowance!
  app.run("setNow('2027-01-01T15:04:42.000Z'); toggle('t1', 0)");
  await settle();
  assert.equal(app.json('native.banked'), 60);
  // During Set 2 rest (15:05:30Z): total shows 1:00, NOT 0:00!
  app.run("setNow('2027-01-01T15:05:30.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /Session overtime 1:00/);

  // Set 2 overtime starts at 15:04:42 + 150s + 42s = 15:07:54Z.
  // At 15:09:47Z (+113s = +1:53 current overtime): total shows 2:53 (60 + 113), NOT 1:53!
  app.run("setNow('2027-01-01T15:09:47.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /\+1:53/);
  assert.match(app.html('restbar'), /Session overtime 2:53/);

  // Log Set 2 at +113s -> before Set 3 while resting, total is 173s (2:53), NOT 113s!
  app.run("toggle('t1', 1)");
  await settle();
  assert.equal(app.json('native.banked'), 173);
  app.run("setNow('2027-01-01T15:10:20.000Z'); tickRestBar()");
  assert.match(app.html('restbar'), /Session overtime 2:53/);
});

test('A3: R/L split exercises have per-side checkmarks, separate R<->L and between-sets rest settings, and timers between every step', async () => {
  const data = sampleState();
  data.exercises[2].repsRL = true; // t3 is unilateral R/L
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });
  app.run("openEx('t3')");
  const html = app.html('view');

  // No single checkmark covering both R and L on working sets; per-side R and L checkmarks on warm-ups & working sets
  assert.ok(!html.includes(`onclick="toggle('t3',0)"`), 'R/L set must not have a single combined checkmark');
  assert.ok(html.includes(`onclick="toggleSide('t3',0,'R')"`));
  assert.ok(html.includes(`onclick="toggleSide('t3',0,'L')"`));
  assert.ok(html.includes(`onclick="toggleWarmupSide('t3',0,'R')"`));
  assert.ok(html.includes(`onclick="toggleWarmupSide('t3',0,'L')"`));

  // Two editable local per-exercise rest settings: R<->L and between sets (default both 120s)
  assert.match(html, /Rest between R and L \(this phone only\)[\s\S]*2:00/);
  assert.match(html, /Rest between sets \(this phone only\)[\s\S]*2:00/);
  app.run("changeRestSides('t3', -4); changeRest('t3', 2)"); // 120 - 60 = 60s R<->L; 120 + 30 = 150s between sets
  assert.equal(app.run("restSidesTarget(ex('t3'))"), 60);
  assert.equal(app.run("restTarget(ex('t3'))"), 150);

  // Full sequence: warm-up R -> warm-up L -> ... -> set 1 R -> set 1 L -> ... -> final set L
  app.run("toggleWarmupSide('t3', 0, 'R')");
  app.run("toggleWarmupSide('t3', 0, 'L')");
  app.run("toggleWarmupSide('t3', 1, 'R')");
  app.run("toggleWarmupSide('t3', 1, 'L')");
  app.run("toggleWarmupSide('t3', 2, 'R')");
  app.run("toggleWarmupSide('t3', 2, 'L')");
  await settle();
  const wuCalls = app.calls('startRest');
  assert.deepEqual(
    wuCalls.map((c) => [c.key, c.seconds, c.allowanceReps]),
    [
      ['warmup:t3:0:R', 30, 10], // min(30, 60) = 30
      ['warmup:t3:0:L', 30, 10],
      ['warmup:t3:1:R', 60, 5],
      ['warmup:t3:1:L', 60, 5],
      ['warmup:t3:2:R', 60, 3],
      ['warmup:t3:2:L', 60, 8], // last warm-up L leads into Set 1 R (default 8 reps)
    ],
  );

  // Set 1 R -> R<->L rest (60s); row not yet marked logged=true in cloud!
  app.run("toggleSide('t3', 0, 'R')");
  await settle();
  assert.equal(app.json("sets('t3')[0].logged"), false);
  const set1R = app.calls('startRest').at(-1);
  assert.deepEqual([set1R.key, set1R.seconds, set1R.allowanceReps], ['set:t3:0:R', 60, 8]);

  // Set 1 L -> completes Set 1 (logged=true) and starts between-sets rest (150s)!
  app.run("toggleSide('t3', 0, 'L')");
  await settle();
  assert.equal(app.json("sets('t3')[0].logged"), true);
  const set1L = app.calls('startRest').at(-1);
  assert.deepEqual([set1L.key, set1L.seconds, set1L.allowanceReps], ['set:t3:0:L', 150, 8]);

  // Complete Set 2 R/L and Set 3 R/L -> final Set 3 L stops timer!
  app.run("toggleSide('t3', 1, 'R'); toggleSide('t3', 1, 'L'); toggleSide('t3', 2, 'R')");
  await settle();
  assert.equal(app.calls('startRest').at(-1).key, 'set:t3:2:R');
  assert.equal(app.calls('startRest').at(-1).seconds, 60);
  app.run("toggleSide('t3', 2, 'L')");
  await settle();
  assert.equal(app.calls('stopForFinalSet').at(-1).key, 'set:t3:2:L');

  // Local-only restSides / partial side keys never leak into cloud workout data
  await app.upload();
  const cloudText = JSON.stringify(app.cloud());
  assert.ok(!cloudText.includes('restSides'));
  assert.ok(!cloudText.includes('loggedR'));
});

test('A3 regression: removeSet + addSet clears full and partial R/L side state so re-added rows start unchecked', async () => {
  // Case 1: full R+L on set 3 -> removeSet -> addSet -> new set 3 is unchecked on phone & Watch, finish saves 2 sets
  const dataFull = sampleState();
  dataFull.exercises[2].repsRL = true;
  const appFull = await loadApp({ data: dataFull, now: '2027-01-01T15:00:00.000Z' });
  appFull.run("openEx('t3')");
  appFull.run(
    "toggleSide('t3', 0, 'R'); toggleSide('t3', 0, 'L'); toggleSide('t3', 1, 'R'); toggleSide('t3', 1, 'L'); toggleSide('t3', 2, 'R'); toggleSide('t3', 2, 'L')",
  );
  await settle();
  appFull.run("removeSet('t3'); addSet('t3')");
  await settle();
  assert.deepEqual(appFull.json("setSideState(ex('t3'), 2, sets('t3')[2])"), { r: false, l: false });
  assert.equal(appFull.json("sets('t3')[2].logged"), false);
  const htmlFull = appFull.html('view');
  assert.ok(htmlFull.includes('aria-label="Complete set 3 right"'));
  assert.ok(htmlFull.includes('aria-label="Complete set 3 left"'));
  assert.ok(!htmlFull.includes('aria-label="Undo set 3 right"'));
  assert.ok(!htmlFull.includes('aria-label="Undo set 3 left"'));
  const watchRowFull = appFull
    .json('Capacitor.Plugins.LiftLogNative.workout')
    .exercises.find((e) => e.id === 't3').sets[2];
  assert.deepEqual([watchRowFull.loggedR, watchRowFull.loggedL, watchRowFull.logged], [false, false, false]);
  appFull.run('finish()');
  await settle();
  await appFull.upload();
  assert.equal(appFull.cloud().history[0].sets.t3.length, 2);

  // Case 2: partial R only on set 3 -> removeSet -> addSet -> new set 3 starts unchecked on phone & Watch
  const dataPartial = sampleState();
  dataPartial.exercises[2].repsRL = true;
  const appPartial = await loadApp({ data: dataPartial, now: '2027-01-01T15:00:00.000Z' });
  appPartial.run("openEx('t3'); toggleSide('t3', 2, 'R')");
  await settle();
  assert.deepEqual(appPartial.json("setSideState(ex('t3'), 2, sets('t3')[2])"), { r: true, l: false });
  appPartial.run("removeSet('t3'); addSet('t3')");
  await settle();
  assert.deepEqual(appPartial.json("setSideState(ex('t3'), 2, sets('t3')[2])"), { r: false, l: false });
  assert.equal(appPartial.run('hasAnyPartialSides()'), false);
  const htmlPartial = appPartial.html('view');
  assert.ok(htmlPartial.includes('aria-label="Complete set 3 right"'));
  assert.ok(htmlPartial.includes('aria-label="Complete set 3 left"'));
  const watchRowPartial = appPartial
    .json('Capacitor.Plugins.LiftLogNative.workout')
    .exercises.find((e) => e.id === 't3').sets[2];
  assert.deepEqual([watchRowPartial.loggedR, watchRowPartial.loggedL, watchRowPartial.logged], [false, false, false]);
});

test('A3/A6 regression: undoing one side of a set logged without a local side record preserves the other side', async () => {
  const data = sampleState();
  data.exercises[2].repsRL = true;
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });
  app.run("openEx('t3')");
  // Set 1 completed via webToggle (or pulled from PWA) with no liftlog-native:sides entry
  app.run("webToggle('t3', 0)");
  await settle();
  assert.deepEqual(app.json("setSideState(ex('t3'), 0, sets('t3')[0])"), { r: true, l: true });

  // Undo R -> L must stay done (not wiped!)
  app.run("toggleSide('t3', 0, 'R')");
  await settle();
  assert.equal(app.json("sets('t3')[0].logged"), false);
  assert.deepEqual(app.json("setSideState(ex('t3'), 0, sets('t3')[0])"), { r: false, l: true });
  const html = app.html('view');
  assert.ok(html.includes('aria-label="Complete set 1 right"'));
  assert.ok(html.includes('aria-label="Undo set 1 left"'));
  const watchRow = app
    .json('Capacitor.Plugins.LiftLogNative.workout')
    .exercises.find((e) => e.id === 't3').sets[0];
  assert.deepEqual([watchRow.loggedR, watchRow.loggedL, watchRow.logged], [false, true, false]);

  // Same for undoing L on a set logged without a local side record -> R stays done
  app.run("webToggle('t3', 1); toggleSide('t3', 1, 'L')");
  await settle();
  assert.equal(app.json("sets('t3')[1].logged"), false);
  assert.deepEqual(app.json("setSideState(ex('t3'), 1, sets('t3')[1])"), { r: true, l: false });
});

test('A3 regression: a row unlogged in the PWA (or with a stale {r:true,l:true} entry) never shows both sides done', async () => {
  const data = sampleState();
  data.exercises[2].repsRL = true;
  const app = await loadApp({ data, now: '2027-01-01T15:00:00.000Z' });
  app.run("openEx('t3'); toggleSide('t3', 0, 'R'); toggleSide('t3', 0, 'L')");
  await settle();
  await app.upload();
  assert.equal(app.cloud().session.sets.t3[0].logged, true);

  // Inject a legacy {r: true, l: true} entry too so both current and upgraded storage are covered
  app.run(
    "localStorage.setItem(SIDE_KEY, JSON.stringify({ session: state.session.date, sets: { t3: { 0: { r: true, l: true } } } }))",
  );

  // Simulate the set being unchecked in the PWA and pulled back into native
  const pwaUnchecked = structuredClone(app.cloud());
  pwaUnchecked.session.sets.t3[0].logged = false;
  app.store.map.set('shared-workout-database', JSON.stringify(pwaUnchecked));
  await app.run('pull(true)');
  await settle();

  assert.equal(app.json("sets('t3')[0].logged"), false);
  assert.deepEqual(app.json("setSideState(ex('t3'), 0, sets('t3')[0])"), { r: false, l: false });
  assert.equal(app.run('hasAnyPartialSides()'), false);
  const html = app.html('view');
  assert.ok(html.includes('aria-label="Complete set 1 right"'));
  assert.ok(html.includes('aria-label="Complete set 1 left"'));
  const watchRow = app
    .json('Capacitor.Plugins.LiftLogNative.workout')
    .exercises.find((e) => e.id === 't3').sets[0];
  assert.deepEqual([watchRow.loggedR, watchRow.loggedL, watchRow.logged], [false, false, false]);

  // Even without a pull (row unlogged outside toggleSide while a stale {r:true,l:true} entry exists),
  // setSideState treats the entry as stale and tapping R checks only R (does not falsely complete L).
  app.run(
    "localStorage.setItem(SIDE_KEY, JSON.stringify({ session: state.session.date, sets: { t3: { 0: { r: true, l: true } } } }))",
  );
  assert.deepEqual(app.json("setSideState(ex('t3'), 0, sets('t3')[0])"), { r: false, l: false });
  app.run("toggleSide('t3', 0, 'R')");
  await settle();
  assert.equal(app.json("sets('t3')[0].logged"), false);
  assert.deepEqual(app.json("setSideState(ex('t3'), 0, sets('t3')[0])"), { r: true, l: false });
});

test('A5: History chart plots session time + overtime over time, omits missing-timer sessions, and labels efficiency', async () => {
  const data = sampleState();
  data.history = [
    {
      id: 'h-newest',
      date: '2027-01-01T16:00:00Z',
      category: 'Shoulders & Legs',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: {
        startedAt: '2027-01-01T15:00:00Z',
        finishedAt: '2027-01-01T16:00:00Z',
        sessionSeconds: 3600,
        overageSeconds: 360, // 10% overtime
        allowance: { setupSeconds: 10, secondsPerRep: 4 },
      },
    },
    {
      id: 'h-pwa-no-timer',
      date: '2026-12-31T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
    },
    {
      id: 'h-partial-session-only',
      date: '2026-12-30T16:00:00Z',
      category: 'Chest & Abs',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: { sessionSeconds: 2400 },
    },
    {
      id: 'h-oldest',
      date: '2026-12-28T16:00:00Z',
      category: 'Back',
      sets: { t1: [{ weight: 50, reps: 8, logged: true }] },
      notes: {},
      orders: {},
      timer: {
        startedAt: '2026-12-28T15:00:00Z',
        finishedAt: '2026-12-28T15:50:00Z',
        sessionSeconds: 3000,
        overageSeconds: 600, // 20% overtime
        allowance: { setupSeconds: 10, secondsPerRep: 4 },
      },
    },
  ];
  const app = await loadApp({ data, now: '2027-01-01T17:00:00.000Z' });
  app.run("go('history')");
  const html = app.html('view');

  // Series omits h-pwa-no-timer (3 timed sessions, never 4 with a fake zero!)
  const series = app.json('historyTimerSeries()');
  assert.equal(series.length, 3);
  assert.deepEqual(series.map((p) => p.id), ['h-oldest', 'h-partial-session-only', 'h-newest']);
  assert.equal(series[0].efficiencyPct, 20);
  assert.equal(series[1].overageSeconds, null); // missing metric stays null, never 0
  assert.equal(series[1].efficiencyPct, null);
  assert.equal(series[2].efficiencyPct, 10);

  // Chart renders SVG with both series legends, efficiency definition label, and latest/avg efficiency
  assert.match(html, /Session time &amp; overtime[\s\S]*3 timed sessions/);
  assert.match(html, /<svg class="chart history-chart"/);
  assert.match(html, /Session time<\/span><span><i[^>]*><\/i>Overtime/);
  assert.match(html, /Overtime % = overtime ÷ session time/);
  assert.match(html, /Latest 10% · Avg 15%/);

  // Overtime series has 2 dots (h-oldest and h-newest), NOT 3 (h-partial-session-only is a gap, never plotted as 0)
  const redDots = html.match(/<circle[^>]*fill="#ff6b70"\/>/g) || [];
  const blueDots = html.match(/<circle[^>]*fill="#338ced"\/>/g) || [];
  assert.equal(blueDots.length, 3);
  assert.equal(redDots.length, 2);

  // Per-session cards display efficiency when both totals exist, and omit it when partial
  assert.match(html, /Session 1:00:00 · Overage 6:00 · 10% overtime/);
  assert.match(html, /Session 50:00 · Overage 10:00 · 20% overtime/);
  assert.match(html, /class="tiny timerstats">Session 40:00<\/div>/);
});
