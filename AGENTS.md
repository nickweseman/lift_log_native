# AGENTS.md

Native iPhone and Apple Watch companion for Lift Log (a phone-first workout PWA in its own repo, `lift_log`).
It adds a rest timer that counts down and then up in red, on the Dynamic Island, Lock Screen and Watch.
For one user. The PWA is unchanged and stays the backup; both use the same workout data.

Read `SPEC.md` first; its Revisions 2 and 3 override earlier text. `README.md` explains the layout and builds.

## Status (as of 2026-12-29)

- Phase 0 and the Phase 1 scaffolding are written. **Nothing has run on a real device.**
- Tests: 13 web (`npm test`), 18 timer rules (`Core`, run in CI), 2 simulator UI tests (CI).
- Results per criterion:

| Criterion | Result | Evidence |
| --- | --- | --- |
| A1 unsigned IPA from CI | PASS | run 52559584320, job `ipa`, commit 2292375 |
| A2 to A8 | UNVERIFIED | need the device session |
| A9 signing and renewal in README | PARTLY | from WatchBridge's source and docs; observed behavior after the session |
| B1 set reaches the backend | web tests PASS (real sync handler, invented data) | live backend: device session |
| B2 rest starts at the exercise's target | web tests PASS | on the phone: device session |
| B3 warm-ups | PASS | web tests |
| B4 Pause and +30s | rules tested in `Core` | on the phone: device session |
| B5 overtime total | rules tested in `Core` | |
| B6 PWA unaffected | PASS | nothing in `lift_log` or its backend changed |

## Where work picks up next

1. The owner runs `docs/device-session.md`. Fix what fails; retest only that.
2. Then Phase 2 (Watch logger). See "Notes for Phase 2".
3. C6 (automatic renewal) **cannot pass with WatchBridge v0.1.10**: it does not renew apps that contain a Watch app
   ("Watch saved renewal is not enabled in this build"). Options: reinstall weekly by hand, or the $99/year program.
   Owner's decision, after the device session.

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
- **Flip at zero.** `Text(date, style: .timer)` counts down and then up by itself; the content's `staleDate` is set
  to zero time, which makes iOS redraw it in red. The spec suggested `TimelineView`; Live Activities do not
  redraw on a timeline.
- **Watch.** WatchConnectivity only, no App Group. The phone sends its whole timer state; the Watch sends events with
  a UUID and the phone acts on each once. In this phase events are tests and log nothing.

## Rules (do not regress)

- Never edit `web/upstream` or `server/upstream` by hand. Never change `lift_log` from this repo.
- Never test against the live server. Tests use `server/mock-server.mjs` and invented data.
- This repo is public: no custom domain, sync code, or real exercise notes or workouts, including in screenshots.
- Never depend on the exact bundle ID at run time: signing adds the team ID. The IDs in `project.yml` never change.
- Keep `loggingBehavior: none` in the Capacitor config: plugin calls carry the sync code.
- Rest targets, body parts and warm-ups stay on the phone, never in the synced data.
- A push cancels a CI run still in progress. The `xcode-27` runners can take 15 minutes or more to start, and GitHub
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
- Haptics at zero work only while the app is open: iOS gives a suspended app none, and sounds are out of scope.

## Notes for Phase 2

- iOS lets an app *start* a Live Activity only while it is open, but *update* one from the background. So one
  activity is kept for the whole workout; a set logged on the Watch before any rest has started on the phone cannot
  show one.
- The web page may be suspended when a Watch event arrives. Start the rest in Swift at once, keep the event in a saved
  queue, and let the page apply it (by event ID) when it runs. Do not write the database from Swift as well.
- Exercises with right and left reps need two counters on the Watch.
- The complication needs its own target, `com.nickweseman.liftlog.watchkitapp.widget`.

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

## History

- 2026-12-29: first CI run cancelled by GitHub (no `xcode-27` machine free). The second built the IPA
  but got no machine for the other two jobs. The core tests now run on Linux.
