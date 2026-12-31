// Native-only screens, added on top of the unchanged web app by wrapping its global functions.
// Loaded after the web app's screens and before main.js (which draws the first screen).
// A marker missing after `npm run web:sync` fails tests/native-ui.test.mjs.

let native = { timer: null, banked: 0, haptics: true, watch: {}, pending: [], ...nativeBoot.state };

function addBefore(html, marker, addition) {
  const at = html.indexOf(marker);
  if (at < 0) {
    console.error('Native screen marker missing: ' + marker);
    return html + addition;
  }
  return html.slice(0, at) + addition + html.slice(at);
}

function nativeUpdate(next) {
  if (next) native = { ...native, ...next };
  drawRestBar();
  const status = $('nativeStatus');
  if (status) status.innerHTML = nativeStatusHtml();
}

// Runs a native command and shows its new state. Failures are visible, never silent.
async function nativeRun(method, options) {
  try {
    const next = await nativeCall(method, options);
    nativeUpdate(next);
    return next;
  } catch (e) {
    toast(e?.message || 'The timer did not respond');
    return null;
  }
}

// ---- Rest bar ----

let restWasOver = null;

function drawRestBar() {
  const bar = $('restbar');
  if (!bar) return;
  document.body.classList[native.timer ? 'add' : 'remove']('resting');
  if (!native.timer) {
    restWasOver = null;
    bar.innerHTML = '';
    return;
  }
  const t = native.timer,
    d = restDisplay(t, native.banked);
  restWasOver = d.over;
  bar.innerHTML = `<div class="restbox ${d.over ? 'over' : ''}"><div class="restcopy"><span class="restlabel">${esc(t.label)}${t.kind === 'warmup' ? ' · warm-up' : ''}</span><strong class="resttime" id="restTime" role="timer">${d.text}</strong><span class="resttotal" id="restTotal">Session overtime ${d.total}</span></div><div class="restbtns"><button class="btn subtle small" onclick="nativeRun('togglePause')">${d.paused ? 'Resume' : 'Pause'}</button><button class="btn subtle small" onclick="nativeRun('shorten')">-30s</button><button class="btn subtle small" onclick="nativeRun('extend')">+30s</button><button class="btn subtle small" onclick="nativeRun('stop')">Stop</button></div></div>`;
}

function tickRestBar() {
  if (!native.timer || document.hidden) return;
  const d = restDisplay(native.timer, native.banked);
  if (d.over !== restWasOver) {
    restWasOver = d.over;
    drawRestBar();
    return;
  }
  const time = $('restTime'),
    total = $('restTotal');
  if (time) time.textContent = d.text;
  if (total) total.textContent = 'Session overtime ' + d.total;
}

// ---- Logging a set starts its rest ----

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
    if (rows.some((r) => !r.logged)) {
      nativeRun('startRest', { key, label: e.name, kind: 'working', seconds: restTarget(e) });
    } else {
      nativeRun('stopForFinalSet', { key });
    }
  } else nativeRun('undoRest', { key });
};

function toggleWarmup(id, i) {
  const e = ex(id),
    step = warmupPlan(e)[i],
    key = `warmup:${id}:${i}`;
  if (!step) return;
  setWarmup(e, i, !step.done);
  publishWorkout();
  render();
  if (!step.done) nativeRun('startRest', { key, label: e.name, kind: 'warmup', seconds: step.seconds });
  else nativeRun('undoRest', { key });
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
  webFinish();
  if (state.history.length === before) return; // nothing logged: not finished
  const id = state.history[0].id;
  nativeRun('finishSession').then((result) => {
    if (!result) return;
    writeNative(OVERTIME_KEY, { id, seconds: result.overtime });
    if (page === 'history') render();
  });
};

const webHistoryView = historyView;
historyView = function () {
  const last = readNative(OVERTIME_KEY);
  const show = last.id && last.id === state.history[0]?.id;
  return (
    (show
      ? `<div class="card overtimecard"><div class="tiny">Rest overtime in your latest workout</div><strong>${clock(last.seconds)}</strong></div>`
      : '') + webHistoryView()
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

const webSettings = settings;
settings = function () {
  return (
    `<div class="section">Server</div><div class="card"><label class="fieldlabel" for="serverUrl">Lift Log address</label><input class="field" id="serverUrl" type="url" inputmode="url" autocomplete="off" autocapitalize="off" spellcheck="false" placeholder="https://" value="${esc(nativeServer)}"><button class="btn subtle full savebtn" onclick="saveServer()">Save address</button><p class="tiny">The same address you open the web app at. Kept in this phone’s Keychain.</p></div>` +
    webSettings() +
    `<div class="section">Rest timer</div><div class="card"><label class="checkopt"><input type="checkbox" id="hapticsOn" ${native.haptics ? 'checked' : ''} onchange="nativeRun('setHaptics',{on:this.checked})"> <span><b>Haptics</b><small>On logging, at zero, and each overtime minute while the app is open</small></span></label><div class="line"></div><div class="fieldlabel">Test the timer</div><div class="actions">${[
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

nativePlugin?.addListener('state', (next) => nativeUpdate(next)); // watch-sync.js extends nativeUpdate
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) nativeCall('getState').then(nativeUpdate, () => {});
});
setInterval(tickRestBar, 250);
drawRestBar();
