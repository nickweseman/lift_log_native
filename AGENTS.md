# AGENTS.md

Native iPhone and Apple Watch companion for Lift Log (a phone-first workout PWA in its own repo, `lift_log`).
It adds a rest timer that counts down and then up in red, on the Dynamic Island, Lock Screen and Watch.
For one user. The PWA is unchanged and stays the backup; both use the same workout data.

Read `SPEC.md` first; its Revisions 2 to 5 override earlier text (no phase gates since Revision 4). `README.md` explains the layout and builds.

## Status (as of 2026-12-31)

- Everything in the spec is written and on `master`: phone app, Live Activity, Watch logger with complication, and the
  phone-only fallback (Revision 5).
- Issue #9 fixes shipped to `master` in commit `b2e30b6` (2026-12-31): reinstall-over cache purge & asset versioning,
  explicit `ContentState.isOvertime` + `zeroTimer` / bounded `beginBackgroundTask` red overtime flip, in-app `-30s`,
  final-working-set timer stop, Watch warm-up checkboxes/sync, and build-only `IPA Build` split from manual simulator
  tests. (Initial `f381010` Settings/timer root cause was not established and accepted by owner.)
- Issue #13 fix shipped to `master` in commit `ca6fa17` (2026-12-31): Watch Smart Stack and complication switched from
  legacy `Text(date, style: .timer)` to `Text(timerInterval:...)` for exact `m:ss` / `+m:ss` and suspended continuity
  (on-wrist verification still pending).
- Issue #19 shipped to `master` in commit `5cd8c7d` (2026-12-31): Watch workout screen (`RestLine`) shows total session
  elapsed time (`session <m:ss>`, anchored to first warm-up or fallback first working set) alongside `over <m:ss>`,
  including between exercises (`No rest`), persisted in `RestSession.sessionStartedAt` (on-wrist verification pending).
- Issue #15 shipped to `master` in commit `9118f2f` (2026-12-31): Set-time allowance (`setupSeconds + perRepSeconds × reps`,
  defaults `10s + 4s/rep`, local-only in `Settings`, previous-set proxy + live rep edits + actual logged reps at
  checkmark) and 3-state timer display (resting green → allowance amber → overtime red) across phone, Live Activity,
  Watch Smart Stack, Watch complication, and Watch `SetLogger` (on-wrist verification pending).
- Issue #22 shipped to `master` in commit `f9c9d7a` (2026-12-31): pause/play button in the Watch `RestLine`. It sends a
  `togglePause` event with `restKey` and the wanted state, which is timer-only: `WatchJournal` never queues it for the
  page. `over` freezes while `session` keeps ticking; logging while paused banks only overtime from before the pause and
  starts the next rest unpaused (on-wrist verification pending).
- Issue #24 (branch `mc/issue-24`, 2026-12-31): the Watch records one Apple Health strength workout per session and
  shows the live heart rate. See "Apple Health workout" below. Nothing about it is verified on a real Watch, and
  **WatchBridge probably drops the HealthKit entitlement** (see Known limits).
- Tests: 58 Node (`npm test`: 34 web, 3 simulator script, 14 IPA inspection, 7 artifact resolution), 72 shared rules
  (`Core`), 14 intent tests and 6 UI tests (4 main + 2 reinstall-over) in the iPhone simulator, one paired-simulator
  phone+Watch script.
- Linux IPA static inspection: `.github/workflows/ipa-inspect.yml` runs `scripts/inspect-ipa.mjs` and
  `scripts/ipa-parsers.mjs` on `ubuntu-latest` against built unsigned IPAs (see `docs/ipa-inspection.md`). Real-device
  on-wrist / in-gym verification remains UNVERIFIED until Nick reinstalls the merged `LiftLog.ipa` via WatchBridge.

| Criterion | Result | Evidence |
| --- | --- | --- |
| A1 unsigned IPA from CI | PASS for earlier builds | latest `mc/issue-24` CI pending |
| A2 to A8 | UNVERIFIED | device checklist |
| A9 signing and renewal in README | PARTLY | from WatchBridge's source and docs; observed behavior after installing |
| B1, B2 set saved, rest at the exercise's target | web tests PASS (real sync handler, invented data) | on the phone: UNVERIFIED |
| B3 warm-ups | PASS | web tests |
| B4 pause, +30s; B5 overtime total | rules PASS in `Core` | on the phone: UNVERIFIED |
| B6 PWA unaffected | PASS | nothing in `lift_log` or its backend changed |
| C1, C2, C4, C5 logging and undo from the Watch | rules PASS in `Core`, saving PASS in web tests | paired simulators pending; devices UNVERIFIED |
| C3 timers agree | UNVERIFIED | device checklist |
| C6 automatic renewal | FAIL with WatchBridge v0.1.10 | it does not renew apps that contain a Watch app |
| F1 Smart Stack layout | pending | screenshots from `IntentTests` |
| F2 Live Activity buttons, F3 zero notification, F4 Shortcuts | log, reps and +30s rules PASS in `Core` | intent and UI tests pending; devices UNVERIFIED |
| F5 phone-only IPA without a Watch app | pending | `phone-only-report.txt` from the `ipa` job |

## Where work picks up next

1. **Issue #24 CI:** `Tests`, `IPA Build` and `IPA Inspection` on `mc/issue-24`; then the runner reviews and merges.
   Open PRs for #16, #20, #21 and #23 may touch the same files.
2. **Real-device checks (after merge):** `docs/device-session.md`, part 4 (heart rate and Apple Health); the Smart Stack
   `m:ss` digits (#13); `session` time (#19); green, amber and red phases (#15); and the Watch pause button (#22): `over`
   freezes, `session` keeps ticking, resume does not jump, the iPhone follows, and a set logged while paused starts the
   next rest unpaused.
3. **Optional simulator run:** Trigger Actions → `iOS Simulator Tests` (`ios.yml`, `workflow_dispatch`) when Mac runner
   capacity is free to run `IntentTests` (including `testWatchPauseSyncsWithPhoneLiveActivityAndResumesFromEitherSurface`)
   and capture updated Watch screenshots.
4. **Signing/renewal decision:** Weekly reinstall by hand (WatchBridge), phone-only with SideStore, or $99/year
   (table in `docs/sidestore.md`).

## How it works

- **Web screens.** `web/upstream` is an exact copy of `lift_log/public` (commit in `web/UPSTREAM_COMMIT`). Native
  additions in `web/native` wrap the upstream global functions (`toggle`, `detail`, `home`, `finish`, `historyView`,
  `settings`, `exportJSON`). `npm run web:sync` then `npm test` picks up PWA changes; a test fails if a place the
  additions attach to has moved.
- **Sync.** The page's `/api/sync` requests go through Swift (`SyncClient`), because the server allows no
  cross-origin requests. The server address and sync code are in the Keychain and entered by the user in Settings.
  The API replaces the whole database, last write wins: the native app has the same overlap risk as two PWA devices.
- **Timer.** `Core/RestSession.swift` holds all rules, as dates, so nothing depends on the app staying awake.
  `RestController` owns the one instance and sends each change to the Live Activity, the Watch and the page.
- **Flip at zero.** On phone Lock Screen and Dynamic Island, `Text(date, style: .timer)` counts down and then up by
  itself. On Watch Smart Stack (`SmartStackRest`) and Watch complication (`ComplicationEntry`), `RestTimer.watchTimerInterval(isOver:)`
  drives `Text(timerInterval:pauseTime:countsDown:showsHours:)` (`showsHours: false`, expected to stay in digital `m:ss`
  format rather than `"<1 minute"` / `"1 minute"`, to be confirmed on wrist). In the resting Smart Stack state, both the
  countdown (`startedAt...endsAt`) and a compact overtime count-up (`endsAt...endsAt+4h`) are rendered so exact `+m:ss`
  overtime ticks from zero onward even when suspended past the background grant; the complication transitions at zero
  via its WidgetKit timeline entry at `endsAt`. `ContentState.isOvertime` flips from `false` to `true` at zero via
  `RestController`'s zero timer (kept alive across zero for short rests within iOS's ~25–30s `beginBackgroundTask`
  grant; requested when remaining <=35s) or on wake/foreground, guaranteeing a distinct `ContentState` so ActivityKit
  redraws red (`+0:01` / `OVERTIME`). `staleDate` is also set to zero as a secondary hint, though iOS evaluates
  `staleDate` lazily when suspended past the background grant without APNs push or `HKWorkoutSession`.
- **Sets logged outside the page** (Watch, Live Activity, notification, Shortcuts) are all the same `WatchEvent` with a
  UUID. Swift applies it to its copy of the workout at once (`Workout.apply`), starts the rest, and keeps the event in
  a journal on disk. The page saves it with the web app's own code (`watch-sync.js`) and confirms it. Only the page
  writes workout data. It pulls the newest cloud copy first, so a page that slept for days cannot overwrite the PWA.
- **Watch.** WatchConnectivity only. The phone sends the workout, timer and handled event IDs (`PhoneState`); the
  Watch shows that plus its unconfirmed taps, and resends those, in order, until they are confirmed.
- **Watch haptics** need a "physical therapy" extended session, which watchOS starts only with the app on screen.
- **Complication.** Gets its state through an App Group whose name is derived from the signed bundle ID. No group:
  it shows only the name and opens the app.
- **Apple Health workout.** `SessionLog` (Core, in `PhoneState.sessions`) opens with the first logged warm-up or set, whose
  event ID becomes the session ID on both devices, and closes on finish. `WorkoutTracker` (Core, saved on the Watch)
  turns that into start, save or discard, at most once per ID. `WorkoutRecorder` (Watch) does it with
  `HKWorkoutSession` / `HKLiveWorkoutBuilder`. watchOS starts a workout only with the app on screen or when the phone
  asks, so a session begun on the phone calls `startWatchApp`, but only once the Watch has reported Health access.
  `SessionLog.open.startedAt` and `RestSession.sessionStartedAt` (#19) follow the same rule; keep both. `PhoneState` has a
  hand-written decoder: a new field must be added there too, or it silently never reaches the Watch.
- **IPA entitlements.** CI builds without signing, which leaves entitlements out, so `scripts/adhoc-sign.sh` signs the
  full IPA without an identity to embed them. `inspect-ipa.mjs` reads them from the executables.
- **Phone-only build.** `project.phone-only.yml` drops the Watch app from the same project.
- **IPA static inspection.** `.github/workflows/ipa-inspect.yml` resolves target artifacts with
  `scripts/resolve-ipa-artifact.mjs` (skipping cleanly with a summary on `workflow_run` or explicit `run_id` when no
  non-expired `LiftLog-ipa` artifact exists yet) and runs `scripts/inspect-ipa.mjs` (using pure Node.js ZIP, plist,
  Mach-O, and `project.yml` parsers in `scripts/ipa-parsers.mjs`) on `ubuntu-latest`, failing the job on any named
  assertion failure. Details and verified runs are recorded in `docs/ipa-inspection.md`.

## Rules (do not regress)

- Never edit `web/upstream` or `server/upstream` by hand. Never change `lift_log` from this repo.
- Never test against the live server. Tests use `server/mock-server.mjs` and invented data.
- This repo is public: no custom domain, sync code, or real exercise notes or workouts, including in screenshots.
- Never depend on the exact bundle ID at run time: signing adds the team ID. The IDs in `project.yml` never change.
- Keep `loggingBehavior: none` in the Capacitor config: plugin calls carry the sync code.
- Rest targets, body parts and warm-ups stay on the phone, never in the synced data.
- `Workout.apply` (Swift) and `applyWatchEvent` (JS) must keep the same rules; both have tests.
- A push to the same branch cancels a CI run still in progress. The `xcode-27` runners can take 15 minutes or more to start, and GitHub
  gives up on a job after about 15 minutes; run it again.

## Choices the owner may veto

Made where the spec was silent:

- Overtime counts on working sets and warm-up intervals (including warm-up -> set 1), not timer tests.
- **Stop** keeps the overtime so far. Finishing the workout drops the rest still running, since no set follows it.
- Unchecking a set brings back the rest that was running before it.
- A rest forgotten for over 4 hours is cleared.
- Body part and compound/accessory are guessed from the exercise name (`rest-rules.js`), because the synced data has
  only the workout group. Both can be changed per exercise on the phone.
- Session overtime also shows small on the Live Activity (the spec says both yes and no).
- Reps −/+ on the Live Activity changes the active side for R/L split exercises (R then L); the Watch app logs each side separately too.
- The zero notification uses a silent sound file, so the phone vibrates without a sound. The Watch may still chime
  unless it is in Silent Mode. With the Watch app running, both it and the notification tap the wrist.
- "Start rest timer" in Shortcuts uses the current exercise's rest, and its overtime counts.
- A pick on the Watch does not change the screen open on the phone.
- On the phone, haptics at each overtime minute work only while the app is open: iOS gives a suspended app none.
- Undoing the only set or warm-up of a session discards its Health workout; logging again starts a new one.
- Pausing the rest does not pause the Health workout.
- A session with nothing logged for 4 hours is saved to Health as ending at its last set.
- If another app's workout ends ours, what was recorded is saved and Lift Log starts no second one that session.
- Health permission is asked on the Watch at the first set logged with the Watch app open.

## Known limits

- WatchBridge (source read 2026-12-31, commit `d628ef4`) signs with only what Apple's profile grants and enables App Groups but
  never HealthKit on the App IDs. Unless HealthKit is already enabled there, the installed app has no Health access:
  no prompt, no heart rate, everything else unchanged. The end of the Watch exercise list then says "Apple Health:
  not available in this install". Whether a free Apple ID may have HealthKit at all is disputed; a paid account may.
- Heart rate shows `--` until the first reading and when the last is over 30 seconds old. Health does not tell an app
  that *reading* was refused, so then it stays `--`.
- If watchOS cannot give back a workout after a crash, a new one covers the session from its first warm-up, without
  the heart rate and energy recorded before.
- The phone-only build has no HealthKit.

- iOS lets an app start a Live Activity only while it is open or from one of its buttons or Shortcuts actions. A set
  logged on the Watch updates a running one but cannot start one. Opening the app during a rest starts it.
- If iOS has closed the phone app, a Watch set starts it in the background and loads the page without a screen. Works
  in the simulator at best; on the phone the set may reach the cloud only when the app is next opened. It is not lost.
- The Watch's Undo covers sets logged on this phone or Watch, not ones checked off in the PWA.
- The Smart Stack layout has room for four buttons: the last is Pause while counting down, +30s once over.
- Apple's docs do not say outright that buttons work in the Smart Stack on watchOS 27.

## Environment

- Developed on Windows; Swift is compiled only in CI. `gh run download <run> -n LiftLog-ipa` gets the IPA.
- Owner's devices, confirmed 2026-12-29: iPhone 16 Plus on iOS 27, Watch SE 3 on watchOS 27. Minimum iOS and watchOS
  stay at 27.0, and the Watch app is arm64 only. Closed question.
- The device session waits on a USB data connection between the phone and the laptop (2026-12-29: charges only;
  Windows has never detected an Apple device, so the fault comes before any driver or WatchBridge).
- `npm run preview` uses port 8790 and a stand-in for the Swift timer; its timer is not the real one.

## Decided: do not raise again

- Rest targets in the backend: declined 2026-12-29 (local only).
- Timer sounds, notes or RPE on the Watch, standalone Watch logging: out of scope, 2026-12-29. (HealthKit was on this list until the owner asked for it on 2026-12-31, issue #24.)
- Phase gates: dropped 2026-12-29.

## History

- 2026-12-29: first CI run cancelled by GitHub (no `xcode-27` machine free). The second built the IPA
  but got no machine for the other two jobs. The core tests now run on Linux.
