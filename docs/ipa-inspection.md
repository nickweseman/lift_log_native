# IPA Static Inspection (Linux CI Lane)

Static verification of the built IPAs (`LiftLog.ipa` and `LiftLog-phone-only.ipa`) on `ubuntu-latest`, with
no macOS runner, no simulator, and no Apple tooling (`plutil` / `lipo` replaced by pure Node.js ZIP, binary/XML
plist, and Mach-O parsers in `scripts/ipa-parsers.mjs` and `scripts/inspect-ipa.mjs`).

Real-device acceptance criteria (`A2`–`A8`, `B1`–`B5` on device, `C1`–`C6`, `F1`–`F4` on device) stay **UNVERIFIED**
until run against physical hardware (`docs/device-session.md`).

## Workflow

- **Workflow:** `.github/workflows/ipa-inspect.yml` (`IPA Inspection` → job `ipa-inspect` on `ubuntu-latest`)
- **Triggers:** `push`, `pull_request`, `workflow_run` (after `IPA Build` completes), and manual `workflow_dispatch` (optional `run_id` input)
- **Artifact resolution (`scripts/resolve-ipa-artifact.mjs`):**
  - On `workflow_run` (or `workflow_dispatch` with an explicit `run_id`), inspects the triggering run's artifacts directly. If the run exists but did not upload a non-expired `LiftLog-ipa` artifact (or `LiftLog.ipa` is absent inside it, e.g. when the macOS `ipa` job was cancelled or failed before packaging), the workflow skips download/inspect/upload cleanly with `::notice::` and writes a skipped status summary instead of failing.
  - On `push`, `pull_request`, or blank `workflow_dispatch`, resolves the latest non-expired `LiftLog-ipa` that actually contains `LiftLog.ipa` (matching `head_sha`, then `master`, then latest — skipping log-only `LiftLog-ipa` artifacts from earlier failed or cancelled builds) and runs full static inspection.
- **Failure mode:** binary pass/fail once an IPA is resolved — exits `1` with named assertion failures on any failed check (no `continue-on-error`). Uploads `ipa-inspection-report` (`full-report.txt`, `full-report.json`, `phone-only-report.txt`, `phone-only-report.json`).

The IPA found may come from an older commit, so it is checked with that commit's own `inspect-ipa.mjs`.

## What is asserted

| Category | Assertions |
| --- | --- |
| **Bundle IDs** | `com.nickweseman.liftlog` (phone), `com.nickweseman.liftlog.widget` (Live Activity widget), `com.nickweseman.liftlog.watchkitapp` (Watch), `com.nickweseman.liftlog.watchkitapp.widget` (complication) |
| **Embedded Watch app & layout** | Full IPA embeds `Watch/LiftLogWatch.app` + `LiftLogComplication.appex` + `LiftLogWidget.appex`; `--phone-only` asserts `Watch/` is absent. Every executable is a valid `arm64` Mach-O binary |
| **Entitlements & capabilities** | Phone `NSSupportsLiveActivities: true`; Watch `WKBackgroundModes: ["physical-therapy", "workout-processing"]`; `com.apple.developer.healthkit: true` read from the phone and Watch executables of the full IPA (embedded by `scripts/adhoc-sign.sh`) and both Health usage texts; App Groups (`group.com.nickweseman.liftlog[.<TEAMID>]`) verified directly from Mach-O `LC_CODE_SIGNATURE` / `__TEXT,__entitlements` / `.xcent` when signed, or cross-checked against `project.yml` + verified absence of `embedded.mobileprovision` for unsigned CI IPAs (`CODE_SIGNING_ALLOWED=NO`) |
| **Info.plist keys** | Display name (`Lift Log`), package types (`APPL`/`XPC!`), short/bundle versions, supported platforms (`iPhoneOS`/`WatchOS`), device families (`[1]`/`[4]`), portrait orientation, single scene, launch screen color, `WKApplication: true`, `WKCompanionAppBundleIdentifier`, `NSExtensionPointIdentifier: com.apple.widgetkit-extension`, non-`dev` `LiftLogBuild` SHA |
| **Minimum OS** | `MinimumOSVersion: "27.0"` across all embedded bundles |
| **No dev endpoints & release hygiene** | `NSAllowsArbitraryLoads` not `true`, no `NSExceptionDomains`, `capacitor.config.json` has `loggingBehavior: "none"` and no `server.url` / `cleartext`, `preview-plugin.js` and `sw.js` absent, and content scans across text files and plists in every bundle (phone, widget, Watch, complication), Capacitor config, and Mach-O executables find no `http://`/`https://`/`ws://`/`wss://` URLs to `localhost`, loopback (`127.0.0.1`, `[::1]`), `0.0.0.0`, private LAN (`10.x`, `172.16-31.x`, `192.168.x`), `*.local`, `:8790`, tunnel hosts, `LIFTLOG_TEST_*` hooks, or hardcoded external URLs in app bundles |

## Local usage

```bash
node scripts/inspect-ipa.mjs path/to/LiftLog.ipa [expected-7char-sha] [--json out.json]
node scripts/inspect-ipa.mjs path/to/LiftLog-phone-only.ipa [expected-7char-sha] --phone-only
npm test
```

## Latest verified Linux CI run

- **Linux CI run:** [52637000961](https://github.com/nickweseman/lift_log_native/actions/runs/52637000961) (job `ipa-inspect` on `ubuntu-latest`, 10s, **PASS**, 2026-12-29)
- **Source iOS build run:** [52616980388](https://github.com/nickweseman/lift_log_native/actions/runs/52616980388) (`master` @ `f381010`)
- **Artifacts inspected:**
  - `LiftLog-ipa` (artifact ID `18185901134`) → `LiftLog.ipa`: **PASS (70/70 assertions passed)** — phone (`1.22 MB`), widget (`0.35 MB`), Watch (`0.38 MB`), and complication (`0.29 MB`) all `arm64`, `MinimumOSVersion: "27.0"`, `NSSupportsLiveActivities: true`, `WKBackgroundModes: ["physical-therapy"]`, unsigned (`CODE_SIGNING_ALLOWED=NO`, zero provisioning profiles) with Watch & Complication App Groups (`group.com.nickweseman.liftlog`) verified in `project.yml`, `loggingBehavior: "none"`, zero dev endpoints or debug hooks.
  - `LiftLog-phone-only` (artifact ID `18185088952`) → `LiftLog-phone-only.ipa`: **PASS (45/45 assertions passed)** — `Watch/` folder absent, phone + widget `arm64`, `MinimumOSVersion: "27.0"`, `NSSupportsLiveActivities: true`, zero provisioning profiles, zero dev endpoints.
- **Uploaded report artifact:** `ipa-inspection-report` (on run `52637000961`).
