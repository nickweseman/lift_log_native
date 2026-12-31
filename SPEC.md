# Lift Log Native — Spec

Status: FINAL, approved by Nick 2026-12-29. For in-person build session; Muse is spec-only.
Not maker-checker. Nick is manual tester for all device criteria.

## Goal

Native iPhone + Apple Watch companion for Lift Log that:
1. Meters rest time live — countdown, then red overtime counting up — in the
   Dynamic Island / Lock Screen (Live Activity) and on the Watch, while Nick
   scrolls other apps. Meter, not blocker: no app shielding, no lockout.
2. Lets Nick log the next set from EITHER phone or Watch.
3. Keeps the existing Lift Log backend/API (at the custom domain, Pages + R2)
   as source of truth. The PWA stays fully functional as backup.

## Decisions (Nick, 2026-12-29)

- New repo for the native app. Public (free GitHub Actions macOS minutes).
- Phone app: Capacitor wrap of existing Lift Log web app.
- Watch app: native SwiftUI watchOS target in same project/bundle.
- Rest target: per exercise, stored LOCAL-ONLY in native app (never backend,
  PWA unchanged). Seed values: compounds 2m30s, accessories 2m; Nick tweaks
  per exercise in-app.
- Warm-up timers: first exercise for a body part that day gets warm-up
  checkboxes with timers 30s, 60s, 60s. Subsequent exercises for the same
  body part that day get a single 60s warm-up timer.
- Logging a set = tapping its checkbox; that tap auto-starts the rest timer.
  Warm-up checkboxes likewise auto-start their warm-up timer. Warm-up sets
  are not logged as working sets.
- Overtime display: current overtime big + cumulative session overtime small.
- Pause and +30s extend buttons exist. Extend DOES erase accrued overtime (Nick, 2026-12-29): tapping +30s is a
  deliberate declaration of a legit reason (e.g. fire drill); not extending
  means doomscrolling and the overtime penalty stands.
- Watch logging: reps only. Weight is set in the phone app. No notes/RPE.
- Next exercise is picked in the app (phone or watch list), not forced
  auto-advance.
- Watch input: tap +/- buttons primary; Digital Crown adjustment also
  supported but secondary.
- Watch: undo last set only. All other edits on phone.
- Watch never needs to log without phone nearby. No standalone watch mode,
  no offline queue beyond transient WatchConnectivity retry.
- Existing backend/API only. No new sync service. PWA remains backup.
- Conflicts: event log with idempotent event IDs; dedupe on ID.
- Live Activity content: exercise name + countdown/overtime only.
  (No next-set weight/reps.)
- Haptics in. HealthKit out. Timer-done sound out.
- Signing: main Apple ID, free Personal Team. WatchBridge is primary
  signer/renewer (laptop now, always-on PC later; cert revoke + re-sign on
  switch). SideStore not involved in this app.
- Hardware meets Dynamic Island + current OS requirements; set minimum
  targets at build time to Nick's actual iOS/watchOS versions.
- Bundle IDs fixed from day one, never churned:
  - com.nickweseman.liftlog (iPhone app)
  - com.nickweseman.liftlog.widget (Live Activity / widget extension)
  - com.nickweseman.liftlog.watchkitapp (Watch app)
  - com.nickweseman.liftlog.watchkitapp.widget (complication, if separate)

## Signing / slot budget (free Personal Team)

Apple limits: 10 App IDs / 7 days, 3 devices, 3 installed apps per device,
7-day provisioning profiles.

- Installed slots (phone): Lift Log = 1 of 3. Live Activity extension
  expected to consume an App ID only (extensions stopped counting toward
  the 3-app limit in iOS 13.5; some tool accounting may differ — verify in
  Phase 0). No SideStore slot used.
- App IDs: phone app, widget extension, watch app, complication = 4 of 10.
  Re-signing same bundle IDs weekly burns no new IDs.
- Devices: iPhone + Watch = 2 of 3.
- Renewal: WatchBridge tray auto-renewal over home Wi-Fi after one-time USB
  pairing; start-at-login on the always-on PC. Laptop is a dormant backup
  for travel >7 days; only one machine owns renewal at a time (certificate
  conflict otherwise).
- Known tooling risk: WatchBridge is young community software (Nov 2026).
  Watch App Group association may be skipped upstream — design phone/watch
  data flow over WatchConnectivity messages, not a shared App Group
  container, until proven otherwise.
- Escape hatch if free signing/tooling proves unreliable: paid Apple
  Developer Program ($99/yr) + TestFlight. Decision deferred until Phase 0/1
  evidence exists. P12 cert kits rejected for watch use (standard kits cover
  iPhone UDID only, no watch profiles).

## Phases

### Phase 0 — Proof slice (real project, minimal features)

Plain Swift shell (Capacitor comes in Phase 1 so native-surface failures are
not confounded with the web wrap). Final repo, final bundle IDs, final
signing path. All code retained.

- Phone: one screen, Start Rest button (10s / 60s / 2min), Stop button.
  Starts Live Activity: exercise label placeholder + countdown.
- At zero, app backgrounded: Live Activity flips to red overtime counting
  up, without opening the app. Preferred mechanism: pass countdown and
  overtime intervals in activity content state; widget extension SwiftUI
  switches by date (TimelineView), since the app cannot reliably wake at
  zero. If that fails, document exactly what happens at zero.
- Watch: one screen, Log Set button sending a dummy event via
  WatchConnectivity; phone displays receipt. Watch shows same
  countdown/overtime state.
- Install via WatchBridge on laptop: USB pairing, Developer Mode on phone
  and Watch, trust prompts.

Phase 0 acceptance (binary, Nick verifies on device):
- A1: Unsigned IPA builds in GitHub Actions macOS CI from clean checkout;
  workflow documented in README.
- A2: IPA installs via WatchBridge signed with free main Apple ID; watch
  companion installs and launches on Watch.
- A3: Live Activity countdown renders in Dynamic Island and Lock Screen.
- A4: Countdown stays correct after switching apps and locking phone.
- A5: At zero with app backgrounded, activity flips to overtime counting up
  within 2 seconds, no app open required.
- A6: Overtime counts accurately >=3 minutes while scrolling another app.
- A7: Watch Log Set event reaches phone; watch timer state matches phone.
- A8: Slot accounting recorded: installed-app slots and App IDs consumed,
  whether extension counts as a slot in WatchBridge/iOS accounting.
- A9: README records signing method, expiry/renewal behavior observed, any
  entitlement stripped or required (App Groups especially).

Gate: Phase 0 pass -> Phase 1. Fail on entitlements/tooling -> decide
$99/yr vs PWA push-nudge fallback with evidence, before more build.

### Phase 1 — Phone app with real data

- Capacitor wrap of Lift Log web app; PWA behavior unchanged.
- Per-exercise rest target: stored where? (Open: exercise metadata in
  existing backend vs local-only. Prefer backend so PWA could show it too;
  confirm API supports it or scope a minimal backend addition.)
- Set checkbox tap logs set (existing API) and auto-starts rest timer at
  that exercise's target. Live Activity shows exercise name +
  countdown/overtime. Pause / +30s controls in app and, if feasible, in
  Live Activity expanded view.
- Warm-up checkboxes: first exercise per body part per day shows three
  warm-up checkboxes (30s/60s/60s timers); later same-body-part exercises
  show one (60s). Checking a warm-up starts its timer; warm-ups never write
  working-set data. Body-part grouping source: existing exercise metadata
  (confirm field; if absent, minimal backend addition or local mapping).
- Session overtime total accumulates across sets; displayed in app and
  Live Activity small. Session summary shows total overtime.
- Haptics on log, on timer zero, on overtime minute marks (configurable
  off).

Phase 1 acceptance:
- B1: Log a real set via checkbox; set appears in Lift Log backend and PWA.
- B2: Rest timer auto-starts at per-exercise target; Live Activity correct
  while scrolling other apps; overtime flip works backgrounded.
- B3: Warm-up sequence correct for first vs subsequent same-body-part
  exercise; warm-ups write no working-set data.
- B4: Pause/+30s behave; extend erases accrued overtime by design.
- B5: Session overtime total matches sum of per-set overtime.
- B6: PWA still fully usable as backup during and after.

### Phase 2 — Watch logger

- Watch shows current exercise (picked in app), target weight (read-only,
  from phone/backend), reps adjustable via +/- tap buttons (crown also
  works), Log button.
- Log from watch writes through phone to existing backend as an idempotent
  event; phone UI and Live Activity update; rest timer auto-starts.
- Watch displays countdown/overtime + session overtime; haptic at zero.
- Undo last set from watch.
- Exercise picker list on watch.
- Complication: current exercise / timer state, tap opens logger.

Phase 2 acceptance:
- C1: Log set from watch; appears in backend/PWA with correct weight/reps.
- C2: Log set from phone; watch state updates to match.
- C3: Timer/overtime agree across phone Live Activity and watch within
  2 seconds throughout a full rest + overtime cycle.
- C4: Undo last set from watch removes exactly that set.
- C5: Full workout logged watch-only (phone in pocket) with no data loss.
- C6: Renewal cycle proven: WatchBridge auto-renewal keeps phone + watch
  apps alive past day 7 without manual reinstall.

### Phase 3 — Hardening / migration (as needed)

- Migrate renewal ownership laptop -> always-on PC (pair, accept cert
  revoke, re-sign, enable tray auto-renewal + start-at-login, laptop goes
  dormant).
- Overtime trend in session history/dashboard (measure whether meter
  changes behavior).
- Revisit $99/yr decision with Phase 0-2 evidence.

## Out of scope

- App Store / TestFlight distribution (unless $99 decision flips).
- HealthKit writes, sounds, notes/RPE on watch, standalone watch logging,
  app shielding/blocking, social/sharing, other users.
- Replacing the PWA. It remains the backup and desktop surface.

## Open questions for build session

1. Per-exercise rest target storage: existing API field, new backend field,
   or local-only?
2. Body-part grouping: existing exercise metadata field name/values?
3. Existing API auth from native app: same bearer/token pattern as MCP, or
   app login session? Token storage in Keychain.
4. Capacitor plugin approach for Live Activity + WatchConnectivity bridge:
   custom Swift plugin in-repo (preferred) vs community plugin.
5. Exact iOS/watchOS minimum targets from Nick's devices.
6. Warm-up checkbox UI placement in existing Lift Log screens (PWA parity:
   do warm-up checkboxes/timers also appear in PWA, or native only?)

## Human checklist (Nick)

Phase 0 session:
- [ ] Laptop, iPhone, Watch, USB cable present; Watch charged.
- [ ] Install WatchBridge on laptop; Apple Mobile Device Service present
      (iTunes or Apple Devices app).
- [ ] Developer Mode enabled on iPhone and Watch (restarts).
- [ ] Trust prompts confirmed on phone and Watch.
- [ ] Apple ID sign-in in WatchBridge (main ID), 2FA code handy.
- [ ] Run A3-A8 device tests; report pass/fail per criterion.

Ongoing:
- [ ] One renewal owner at a time (laptop until PC migration).
- [ ] Before >7-day travel: confirm renewal current or plan laptop re-sign.

---

## Revision 2 (2026-12-29): Nick is not the bottleneck

Problem statement (Nick): most elapsed time in these builds is spent waiting
on him to verify. This revision restructures work so agent progress never
blocks on Nick except at a small number of batched, unavoidable device
moments.

### Operating rules

1. **No gate waits on Nick.** Phase gates become evidence checkpoints, not
   stop points. If Nick verification is pending, agent continues building
   the next phase behind the same bundle IDs; only irreversible decisions
   ($99 purchase, backend schema change, deleting PWA behavior) wait.
2. **Agent verifies everything verifiable without hardware.** CI builds,
   unit tests for timer/overtime/warm-up logic, simulator runs with
   screenshots, API contract tests against Lift Log backend with test data,
   IPA inspection (bundle IDs, embedded Watch app, extensions, entitlements
   present/stripped). Nick never verifies what a script can.
3. **One batched device session per phase, scripted to minutes.** All
   on-device criteria for a phase are consolidated into a single checklist
   run in one sitting, ordered so one timer cycle tests multiple criteria.
   Target: <=10 minutes of Nick time per phase, <=3 sessions total.
4. **Pre-flight before Nick touches anything.** Agent prepares: repo, CI
   green, IPA built and inspected, WatchBridge download link + exact click
   path, Developer Mode steps for his exact OS versions, test script with
   expected result per step. Session starts at "plug in phone," not at
   research.
5. **Defaults decided in spec, not in session.** Every open question gets a
   default the agent implements without asking; Nick vetoes async if he
   cares. Open questions section below is reclassified accordingly.
6. **Parallelize human setup with agent build.** While CI builds / agent
   writes Phase 1, Nick does one-time setup (WatchBridge install, Developer
   Mode) whenever convenient — not sequenced inside the session.
7. **Evidence bundle, not questions.** Agent reports each criterion as
   PASS/FAIL/UNVERIFIED with evidence (CI log, screenshot, IPA dump). Nick
   only adjudicates UNVERIFIED device items. No "can you check if..."
   messages outside batched sessions.
8. **Failures are agent homework.** A failed device criterion goes back to
   agent with Nick's one-line observation/screenshot; agent diagnoses and
   returns with a fixed build + delta test (only the failed item), never a
   full re-test.

### Who verifies what

Agent-only (Nick never involved):
- A1 CI build, B3 warm-up logic (unit tests), B5 overtime math (unit
  tests), B6 PWA regression (existing tests + API checks), bundle/entitlement
  inspection, simulator UI screenshots, API write/read round-trip with test
  exercise, renewal tooling research/config.

Nick-only (batched, unavoidable):
- Apple ID sign-in + 2FA in WatchBridge; trust prompts; Developer Mode
  toggles/restarts (one-time).
- A2-A8 device observations (one Phase 0 session, single timer cycle covers
  A3-A6; watch tap covers A7; slot screen screenshot covers A8).
- B1/B2/B4 real-set log + Live Activity glance (one Phase 1 session, can be
  a real workout).
- C1-C5 watch logging (one Phase 2 session, can be a real workout).
- C6 renewal: passive — Nick reports only if app stops opening after day 7;
  silence = pass. Agent checks in once at day 8, one line.

### Session plan (total Nick time budget: ~30 minutes across project)

- Session 0 (setup + Phase 0 verify, ~15 min): pre-flight done by agent.
  Nick: install WatchBridge (or agent-guided), Developer Mode x2, sign in,
  plug in, install IPA, run scripted 10s timer test, tap watch Log, send
  screenshots. Done.
- Session 1 (Phase 1 verify, ~5 min or one real workout): log sets, glance
  at Dynamic Island, pause/+30 once.
- Session 2 (Phase 2 verify, one real workout): log from watch, undo once,
  pick exercise once.
- Async vetoes only otherwise. No standing meetings, no per-feature checks.

### Defaults for former open questions (agent implements, Nick may veto)

1. Rest target storage: LOCAL-ONLY, decided. No backend field, ever, unless
   Nick revisits. Seed compounds 150s / accessories 120s.
2. Body-part grouping: existing exercise metadata; agent inspects Lift Log
   data/code first and reports field found — not a Nick question.
3. Native auth: reuse existing Lift Log auth pattern; token in Keychain.
   Agent inspects current PWA auth and mirrors it.
4. Capacitor bridge: custom Swift plugin in-repo.
5. OS targets: Nick's current iOS/watchOS versions, confirmed from device
   settings screenshot in Session 0 pre-flight; default latest-1 major.
6. Warm-up checkboxes: native only v1; PWA unchanged (backup stays stable).

### Sequencing change

Agent builds Phase 0 + Phase 1 scaffolding (Capacitor wrap, timer logic,
warm-up logic, API client) before Session 0, so device verification tests
near-final code once, not a shell then again. Phase 0 criteria remain the
entitlement/tooling evidence; they are checked inside Session 0 against the
Phase 1 build. If entitlements fail, fallback decision ($99 vs push nudges)
is the only item that pauses work — and agent prepares both options'
costs/steps in advance so Nick's decision is one tap.


## Revision 3 (2026-12-29): Nick's final answers

- Rest seed values: compounds 2m30s (150s), accessories 2m (120s); per-exercise
  tweaks in-app; storage local-only, no database, PWA unchanged.
- Warm-up timers as specced (30/60/60 first body-part exercise, 60s after);
  warm-up checkboxes native-only, PWA unchanged.
- +30s extend ERASES accrued overtime: deliberate legit-reason declaration.
  No extend = doomscrolling penalty stands.
- OS versions: Nick confirms devices meet minimums; agent sets targets to
  current major versions without further verification asks.
- Repo name: lift_log_native.
- Remaining Nick input: go-ahead to build. Nothing else.

## Revision 4 (2026-12-29): no phase gates

- Nick's USB data connection is blocked, so nothing can be installed yet. Phases no longer wait for each other or
  for sign-off: the whole app is built now, including the Watch logger and complication.
- The acceptance criteria stay, as one device checklist for when USB works (`docs/device-session.md`).
- Everything that can be checked without hardware is checked first and reported PASS/FAIL/UNVERIFIED with evidence.

## Revision 5 (2026-12-29): phone-only fallback with Watch surfaces mirrored by iOS

Built next to the native Watch app, which does not change. Replaces "SideStore not involved" and "Live Activity
content: exercise name + countdown/overtime only".

- Live Activity: a layout for the Watch's Smart Stack, and buttons (Log set with the planned reps, Reps -/+,
  Pause, +30s) that work without opening the app. Log set is the same idempotent event as a Watch tap.
- A notification at zero with Log set and +30s. Overtime keeps counting regardless.
- Shortcuts actions "Log set" and "Start rest timer".
- A phone-only IPA (same code and bundle ID, no Watch app) for SideStore, which can refresh itself on the phone.

## Revision 6 (2026-12-31): Apple Health workout and heart rate (issue #24)

Replaces "HealthKit out" and "HealthKit writes" under Out of scope.

- The Watch app records each session as one Apple Health strength workout (time, heart rate, active energy), from the
  first logged warm-up until the workout is finished, and shows the live heart rate small and gray.
- Without permission or entitlement the app works as before, without heart rate.
