# AGENTS.md

Native iPhone and Apple Watch companion for Lift Log (a phone-first workout PWA in its own repo, `lift_log`).
It adds a rest timer that counts down and then up in red, on the Dynamic Island, Lock Screen and Watch.
For one user. The PWA is unchanged and stays the backup; both use the same workout data.

Read `SPEC.md` first; its Revisions 2 to 5 override earlier text (no phase gates since Revision 4). `README.md` explains the layout and builds.

## Status (as of 2026-12-30)

- Everything in the spec is written and on `master`: phone app, Live Activity, Watch logger with complication, and the
  phone-only fallback (Revision 5).
- First real-device install (2026-12-30 evening, `LiftLog.ipa` from run `52616980388`, commit `f381010`): Nick entered
  the server address in the native app, initially saw the web UI without native sections/timer until cached assets
  refreshed, and then observed native Settings, in-app rest bar, Dynamic Island on leaving app, and Watch countdown.
  Real-device testing also surfaced four follow-up defects/requirements: Dynamic Island stayed green in overtime (even
  after foregrounding), missing `-30s` button in the rest bar, rest timer starting after an exercise's final set,
  Watch lacking warm-up boxes/sync, and clarifying minimized zero haptics/alerts.
- Issue #9 fixes (branch `mc/issue-9`):
  - **Initial `f381010` Settings/timer observation (A1 — root cause NOT established) & reinstall-over precautions (A2):**
    The mechanism that hid the `Server` and `Rest timer` sections on Nick's first `f381010` install before they later
    appeared has **not been reproduced or established**. Ruled out by code and CI inspection: (a) missing scripts or
    Settings markup (`f381010:scripts/build-web.mjs`, `f381010:web/native/native-ui.js`, and CI run `52616980388`
    confirm `public/index.html`, `public/native/native-ui.js`, and both sections were bundled); (b) bundled `sw.js`
    (already deleted by `build-web.mjs` at `f381010`); (c) prior native build leaving stale HTTP cache (`f381010` was
    the first real-device install, and `@capacitor/ios` 9.2.1 `WebViewAssetHandler.swift:63` already sends
    `Cache-Control: no-cache`); (d) JS boot crash or `BridgeViewController` registration order (`capacitorDidLoad()`
    registers `LiftLogPlugin` and `.atDocumentStart` boot script before `loadWebView()`, and `native-ui.js` renders
    both Settings sections even with empty boot state or no plugin). Kept as **precautions** for future reinstall-overs:
    `?v=<buildSha>` asset versioning in `scripts/build-web.mjs`, neutralizing `navigator.serviceWorker.register` +
    clearing `CacheStorage` in `web/native/native-pre.js`, `WebAssetCache` + `BridgeViewController.purgeAssetCacheIfNeeded()`
    in `ios/App/LiftLogApp.swift` (clears `URLCache` and WebKit asset caches on `LiftLogBuild` change while keeping
    `localStorage`, `IndexedDB`, and cookies — exercised end-to-end by `LiftLogReinstallUITests` in CI), and the
    coral-red stopwatch icon badge distinguishing the native app from the Safari PWA.
  - **Dynamic Island / Live Activity overtime color:** Confirmed root cause: `RestActivityAttributes.ContentState` had
    no `isOvertime` field (identical before/after zero, so ActivityKit skipped re-rendering red even after
    foregrounding), and no background zero update was scheduled. Added explicit `isOvertime: Bool` to `ContentState`,
    prefixed overtime with `+` (`Text("+\(endsAt, style: .timer)")`), and added `zeroTimer` + bounded
    `beginBackgroundTask` (requested when remaining <=35s; iOS typically grants ~25–30s, so 30–35s is not assured)
    in `RestController` both on `didEnterBackground` and inside `scheduleZeroUpdate()`
    when a rest is started or extended while already backgrounded (e.g., Lock Screen `+30s`, Watch 30s warm-up).
    Platform limit: for long rests suspended past the ~25–30s background grant without APNs push (unavailable on free
    signing) or `HKWorkoutSession` (HealthKit out of scope), iOS evaluates `staleDate` lazily, so the digits flip to
    count-up at exact zero and the red color updates when iOS evaluates `staleDate` or on any wake/app open.
  - **In-app rest bar `-30s` control:** Added `RestSession.shorten(at:)`, `LiftLogPlugin.shorten`, and `-30s` beside
    `+30s` in `drawRestBar()`. Rule: subtracts 30s from remaining countdown, clamping at zero (never invents overtime);
    no-op when already in overtime (`+30s` still erases accrued overtime by design).
  - **Stop timer after final working set:** Added `RestSession.stopForFinalSet(key:at:)` and `Workout.Change.loggedFinal`
    so checking off the last remaining set of an exercise (phone or Watch) banks prior rest overtime and clears the
    timer (no countdown, no overtime accrual between exercises; unchecking restores the prior rest).
  - **Watch warm-ups:** Added `Workout.WarmupStep`, `bodyPart`, `WatchEvent.Kind.warmup` / `.undoWarmup`, warm-up
    progress boxes + `WU x/y` button + undo + `Set 1` skip in `SetLogger.swift`, and bidirectional sync in
    `watch-sync.js` / `native-ui.js` (zero working-set data written).
  - **Minimized zero alert / haptics limit:** Suspended iOS apps cannot invoke Core Haptics / `UINotificationFeedbackGenerator`
    and Live Activities have no standalone haptic trigger. `RestNotifier` schedules a local notification at zero with
    `silence.wav` (silent vibration on phone when allowed, or Watch tap when phone is locked); Watch `RestHaptics`
    taps at zero when the Watch app is open via `physical-therapy` `WKExtendedRuntimeSession`. Foreground zero haptic
    strengthened with `.warning` + `.heavy`. Device haptic strength remains UNVERIFIED until retest.
  - **CI build-only IPA split & PR build SHA:** Aligned with `master`'s build-only `.github/workflows/ipa-build.yml`
    (`IPA Build`, 1 `xcode-27` runner on push/PR/dispatch building + inspecting + uploading `LiftLog-ipa` and
    `LiftLog-phone-only` only when their `.ipa` files exist — with failed-build logs uploaded separately as
    `LiftLog-build-logs` — using `HEAD_SHA` = `github.event.pull_request.head.sha || github.sha`, `BUILD_SHA` on
    `web:build`, and `set -o pipefail`). Kept `.github/workflows/ios.yml` (`iOS Simulator Tests`) manual-only
    (`workflow_dispatch`) so simulator runs never compete with IPA delivery for Mac runners, pointed
    `.github/workflows/ipa-inspect.yml` at `workflows: ["IPA Build"]`, and updated `scripts/resolve-ipa-artifact.mjs`
    to skip log-only `LiftLog-ipa` artifacts from earlier failed/cancelled runs when resolving on `push`/`pull_request`.
    Hardened WatchConnectivity initial sync retry + `transferUserInfo` fallback in `PhoneLink` / `WatchLink` and
    extended `pair-test.sh` / `Debug.swift` to verify 3/3 Watch warm-ups confirmed by phone before Set 1/2 + undo.
- Tests: 52 Node (`npm test`: 29 web, 3 simulator script, 13 IPA inspection, 7 artifact resolution), 39 shared rules
  (`Core`), 12 intent tests and 6 UI tests (4 main + 2 reinstall-over) in the iPhone simulator, one paired-simulator
  phone+Watch script.
- Linux IPA static inspection: `.github/workflows/ipa-inspect.yml` runs `scripts/inspect-ipa.mjs` and
  `scripts/ipa-parsers.mjs` on `ubuntu-latest` against built unsigned IPAs (see `docs/ipa-inspection.md`). Real-device
  criteria for the new build remain UNVERIFIED until Nick reinstalls and retests.

| Criterion | Result | Evidence |
| --- | --- | --- |
| A1 unsigned IPA from CI | PASS for the first version | run 52559584320, commit 2292375; full app: run 52566334050 pending |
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

1. **Wait for PR #10 (`mc/issue-9`) CI:** `IPA Build` (`ipa-build.yml`) builds and uploads `LiftLog-ipa` and
   `LiftLog-phone-only`; `IPA Inspection` (`ipa-inspect.yml`) then statically verifies both IPAs on `ubuntu-latest`
   via `workflow_run`, and `Tests` (`tests.yml`) runs the 52 Node tests and 39 `Core` Swift tests.
2. **Owner sign-off & real-device retest:** Once `IPA Build` and `IPA Inspection` are green, post the direct
   `LiftLog-ipa` download link, run ID, artifact ID, and head SHA on PR #10 / issue #9. Nick decides whether to accept
   the A1 diagnosis ("cause not established, reinstall-over precautions added") and reinstalls `LiftLog.ipa` over the
   current install via WatchBridge to run `docs/device-session.md` (Settings `Server` + `Rest timer` + build marker,
   in-app `-30s`, final-set stop, Dynamic Island red overtime flip, Watch warm-ups, minimized zero alert).
3. **Optional simulator run:** Trigger Actions → `iOS Simulator Tests` (`ios.yml`, `workflow_dispatch`) when Mac runner
   capacity is free to capture updated screenshots (`IntentTests`, `LiftLogUITests`, `LiftLogReinstallUITests`, and
   paired Watch `pair.log`).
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
- **Flip at zero.** `Text(date, style: .timer)` counts down and then up by itself. `ContentState.isOvertime` flips
  from `false` to `true` at zero via `RestController`'s zero timer (kept alive across zero for short rests within
  iOS's ~25–30s `beginBackgroundTask` grant; requested when remaining <=35s) or on wake/foreground, guaranteeing a
  distinct `ContentState` so ActivityKit redraws red (`+0:01` / `OVERTIME`). `staleDate` is also set to zero as a
  secondary hint, though iOS evaluates `staleDate` lazily when suspended past the background grant without APNs push
  or `HKWorkoutSession`.
- **Sets logged outside the page** (Watch, Live Activity, notification, Shortcuts) are all the same `WatchEvent` with a
  UUID. Swift applies it to its copy of the workout at once (`Workout.apply`), starts the rest, and keeps the event in
  a journal on disk. The page saves it with the web app's own code (`watch-sync.js`) and confirms it. Only the page
  writes workout data. It pulls the newest cloud copy first, so a page that slept for days cannot overwrite the PWA.
- **Watch.** WatchConnectivity only. The phone sends the workout, timer and handled event IDs (`PhoneState`); the
  Watch shows that plus its unconfirmed taps, and resends those, in order, until they are confirmed.
- **Watch haptics** need a "physical therapy" extended session, which watchOS starts only with the app on screen.
- **Complication.** Gets its state through an App Group whose name is derived from the signed bundle ID. No group:
  it shows only the name and opens the app.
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

- Overtime counts only after working sets, not after warm-ups or timer tests.
- **Stop** keeps the overtime so far. Finishing the workout drops the rest still running, since no set follows it.
- Unchecking a set brings back the rest that was running before it.
- A rest forgotten for over 4 hours is cleared.
- Body part and compound/accessory are guessed from the exercise name (`rest-rules.js`), because the synced data has
  only the workout group. Both can be changed per exercise on the phone.
- Session overtime also shows small on the Live Activity (the spec says both yes and no).
- Reps −/+ on the Live Activity changes both sides together for exercises counted per side. The Watch app sets each.
- The zero notification uses a silent sound file, so the phone vibrates without a sound. The Watch may still chime
  unless it is in Silent Mode. With the Watch app running, both it and the notification tap the wrist.
- "Start rest timer" in Shortcuts uses the current exercise's rest, and its overtime counts.
- A pick on the Watch does not change the screen open on the phone.
- On the phone, haptics at each overtime minute work only while the app is open: iOS gives a suspended app none.

## Known limits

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
- HealthKit, timer sounds, notes or RPE on the Watch, standalone Watch logging: out of scope, 2026-12-29.
- Phase gates: dropped 2026-12-29.

## History

- 2026-12-29: first CI run cancelled by GitHub (no `xcode-27` machine free). The second built the IPA
  but got no machine for the other two jobs. The core tests now run on Linux.
