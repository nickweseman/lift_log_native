# IPA Static Inspection (Linux CI Lane)

Static verification of the built unsigned IPAs (`LiftLog.ipa` and `LiftLog-phone-only.ipa`) on `ubuntu-latest`, with
no macOS runner, no simulator, and no Apple tooling (`plutil` / `lipo` replaced by pure Node.js ZIP, binary/XML
plist, and Mach-O parsers in `scripts/ipa-parsers.mjs` and `scripts/inspect-ipa.mjs`).

Real-device acceptance criteria (`A2`–`A8`, `B1`–`B5` on device, `C1`–`C6`, `F1`–`F4` on device) stay **UNVERIFIED**
until run against physical hardware (`docs/device-session.md`).

## Workflow

- **Workflow:** `.github/workflows/ipa-inspect.yml` (`IPA Inspection` → job `ipa-inspect` on `ubuntu-latest`)
- **Triggers:** `push`, `pull_request`, `workflow_run` (after `iOS` completes), and manual `workflow_dispatch` (optional `run_id` input)
- **Failure mode:** binary pass/fail — exits `1` with named assertion failures on any failed check (no `continue-on-error`). Uploads `ipa-inspection-report` (`full-report.txt`, `full-report.json`, `phone-only-report.txt`, `phone-only-report.json`).

## What is asserted

| Category | Assertions |
| --- | --- |
| **Bundle IDs** | `com.nickweseman.liftlog` (phone), `com.nickweseman.liftlog.widget` (Live Activity widget), `com.nickweseman.liftlog.watchkitapp` (Watch), `com.nickweseman.liftlog.watchkitapp.widget` (complication) |
| **Embedded Watch app & layout** | Full IPA embeds `Watch/LiftLogWatch.app` + `LiftLogComplication.appex` + `LiftLogWidget.appex`; `--phone-only` asserts `Watch/` is absent. Every executable is a valid `arm64` Mach-O binary |
| **Entitlements & capabilities** | Phone `NSSupportsLiveActivities: true`; Watch `WKBackgroundModes: ["physical-therapy"]`; App Groups (`group.com.nickweseman.liftlog[.<TEAMID>]`) verified directly from Mach-O `LC_CODE_SIGNATURE` / `__TEXT,__entitlements` / `.xcent` when signed, or cross-checked against `project.yml` + verified absence of `embedded.mobileprovision` for unsigned CI IPAs (`CODE_SIGNING_ALLOWED=NO`) |
| **Info.plist keys** | Display name (`Lift Log`), package types (`APPL`/`XPC!`), short/bundle versions, supported platforms (`iPhoneOS`/`WatchOS`), device families (`[1]`/`[4]`), portrait orientation, single scene, launch screen color, `WKApplication: true`, `WKCompanionAppBundleIdentifier`, `NSExtensionPointIdentifier: com.apple.widgetkit-extension`, non-`dev` `LiftLogBuild` SHA |
| **Minimum OS** | `MinimumOSVersion: "27.0"` across all embedded bundles |
| **No dev endpoints & release hygiene** | `NSAllowsArbitraryLoads` not `true`, no `NSExceptionDomains`, `capacitor.config.json` has `loggingBehavior: "none"` and no `server.url` / `cleartext`, `preview-plugin.js` and `sw.js` absent, and content scans across web assets, plists, Capacitor config, and Mach-O executables find no `localhost`/`127.0.0.1`/`0.0.0.0`/:8790, tunnel hosts, `LIFTLOG_TEST_*` hooks, or hardcoded external URLs |

## Local usage

```bash
node scripts/inspect-ipa.mjs path/to/LiftLog.ipa [expected-7char-sha] [--json out.json]
node scripts/inspect-ipa.mjs path/to/LiftLog-phone-only.ipa [expected-7char-sha] --phone-only
npm test
```

## Latest verified Linux CI run

- Pending initial push verification (updated once the Linux workflow run completes).
