# Lift Log Native

iPhone and Apple Watch companion for [Lift Log](https://github.com/nickweseman/lift_log): a rest timer that
counts down, then up in red, in the Dynamic Island, on the Lock Screen and on the Watch. The Lift Log web app
is unchanged and stays the backup; both use the same workout data.

## How it is put together

| Part | Where |
| --- | --- |
| Web screens copied from Lift Log, never edited here | `web/upstream` (`npm run web:sync` refreshes them) |
| Native-only additions to those screens | `web/native` |
| Timer rules, shared by phone, widget and Watch | `Core` (Swift package) |
| iPhone app (Capacitor), Live Activity, Watch app and complication | `ios` |
| Xcode project definition (XcodeGen) | `project.yml` |
| Test server running Lift Log's own sync code on invented data | `server` |

## Build

There is no Mac: everything builds on GitHub Actions. `tests.yml` and `ipa-inspect.yml` run on Linux;
`ipa-build.yml` (`IPA Build`) runs the build-only `ipa` job on a single Mac runner on push/PR (or Actions → IPA
Build → Run workflow) so simulator queues never block IPA delivery; `ios.yml` (`iOS Simulator Tests`) runs the
simulator suites on demand (Actions → iOS Simulator Tests → Run workflow).

- `web`: tests of the web additions and the sync contract (`tests.yml`)
- `core`: tests of the timer rules (`tests.yml`)
- `ipa`: builds and checks the unsigned apps (`ipa-build.yml`). Artifacts: `LiftLog-ipa` (`LiftLog.ipa`, and the
  same without the complication) and `LiftLog-phone-only` (no Watch app, built from `project.phone-only.yml`)
- `ipa-inspect`: Linux static inspection of the uploaded unsigned IPAs (`ipa-inspect.yml`, triggered automatically
  after `IPA Build`)
- `phone-simulator`: tests the buttons' intents, then drives the app against the test server; uploads screenshots
  (`ios.yml`, manual dispatch)
- `watch-simulator`: Watch screenshots, and phone and Watch working together in paired simulators
  (`ios.yml`, manual dispatch)

On any computer with Node 24: `npm install`, then `npm test`, or `npm run preview` to see the screens at
http://127.0.0.1:8790 with a stand-in for the native parts.

## Install and renew

Two ways, compared in `docs/sidestore.md`: phone and Watch apps with WatchBridge (below), or the phone-only app with
SideStore, which renews itself on the phone. The IPA is unsigned. [WatchBridge](https://github.com/AdminZachary/WatchBridge) signs it with a free Apple ID
and installs both apps from Windows. Steps: `docs/device-session.md`.

- Signing adds the Apple team ID to every bundle ID (`com.nickweseman.liftlog.<TEAMID>`, `….widget`,
  `….watchkitapp`, `….watchkitapp.widget`), so nothing in the code may depend on the exact ID.
- Free signatures last 7 days. WatchBridge renews iPhone-only apps by itself, but **not apps with a Watch app**
  (its docs/automatic-renewal.md, v0.1.10), so this app must be installed again by hand each week.
- Heart rate and Apple Health need the HealthKit entitlement. The IPA contains it, but WatchBridge probably drops it
  (`AGENTS.md`, Known limits); the app then works without heart rate.
- Phone and Watch talk over WatchConnectivity, which needs no entitlement. The complication uses an App Group,
  which WatchBridge creates (`group.com.nickweseman.liftlog.<TEAMID>`). Without it the complication just opens the app.
