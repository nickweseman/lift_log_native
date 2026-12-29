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
| iPhone app (Capacitor), Live Activity, Watch app | `ios` |
| Xcode project definition (XcodeGen) | `project.yml` |
| Test server running Lift Log's own sync code on invented data | `server` |

## Build

There is no Mac: everything builds on GitHub Actions. `tests.yml` runs on Linux at every push; `ios.yml` runs on
Mac runners when `master` changes, and can be started by hand (Actions → iOS → Run workflow).

- `web`: tests of the web additions and the sync contract
- `core`: tests of the timer rules
- `ipa`: builds the unsigned `LiftLog.ipa`, checks its contents, and uploads it as the `LiftLog-ipa` artifact
- `simulator`: logs a set against the test server, runs the timer to overtime in the background, and uploads
  screenshots as the `simulator` artifact

On any computer with Node 24: `npm install`, then `npm test`, or `npm run preview` to see the screens at
http://127.0.0.1:8790 with a stand-in for the native parts.

## Install and renew

The IPA is unsigned. [WatchBridge](https://github.com/AdminZachary/WatchBridge) signs it with a free Apple ID
and installs both apps from Windows. Steps: `docs/device-session.md`.

- Signing adds the Apple team ID to every bundle ID (`com.nickweseman.liftlog.<TEAMID>`, `….widget`,
  `….watchkitapp`), so nothing in the code may depend on the exact ID.
- Free signatures last 7 days. WatchBridge renews iPhone-only apps by itself, but **not apps with a Watch app**
  (its docs/automatic-renewal.md, v0.1.10), so this app must be installed again by hand each week.
- No entitlements are needed. App Groups are not used: phone and Watch talk over WatchConnectivity.
