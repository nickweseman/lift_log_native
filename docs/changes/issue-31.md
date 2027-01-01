# Issue #31 — Jan 1 Workout Feedback Batch (8 items)

Date: 2027-01-01
Branch: `mc/issue-31`

## What Changed

1. **Set 1 allowance uses pre-populated default reps (A1, bug):**
   - When the final warm-up step completes (3 of 3 at 3 reps, or 1 of 1 at 5 reps), the rest timer before Set 1 now computes its set-time allowance from Set 1's pre-populated default reps from the previous workout (`setup + perRep × defaultReps`), rather than the last warm-up's 3 or 5 reps. Earlier warm-up intervals continue using their own reps.
   - Updated in both `Core/Sources/LiftLogCore/Workout.swift` (`Workout.apply(.warmup)`), `ios/App/RestController.swift` (`fallbackAllowanceReps`, `previousSetReps`), and `web/native/rest-rules.js` / `web/native/native-ui.js` (`warmupNextAllowance`, `toggleWarmup`, `toggleWarmupSide`).

2. **Session overtime total includes warm-up -> Set 1 overage (A2, bug):**
   - Added `RestKind.countsOvertime` (`self != .test`) in `Core/Sources/LiftLogCore/RestSession.swift` and matching `timer.kind !== 'test'` rules in `web/native/rest-rules.js`, `web/preview-plugin.js`, `ios/Shared/RestViews.swift`, and `ios/Watch/SetLogger.swift`.
   - Warm-up intervals (including warm-up -> Set 1) now bank and display overtime identically on phone, Live Activity, and Watch; Settings timer tests remain excluded.

3. **R/L split timer support (A3, feature) & phone/Watch R/L sync fix (A6, bug):**
   - Added `Side` (`R` / `L`), per-side completion (`loggedR`/`loggedL`, `doneR`/`doneL`), `restSidesSeconds`, and `WatchEvent.side` across `Core/Sources/LiftLogCore/WatchMessages.swift`, `Workout.swift`, `QuickLog.swift`, `ios/Shared/RestActivity.swift`, `ios/App/RestController.swift`, `ios/App/RestNotifier.swift`, `ios/Watch/PhoneLink.swift`, `ios/Watch/SetLogger.swift`, `web/native/rest-rules.js`, `web/native/native-ui.js`, `web/native/watch-sync.js`, and `web/native/native.css`.
   - Sequence: `warm-up R -> warm-up L -> ... -> set 1 R -> set 1 L -> set 2 R -> set 2 L -> ...`, with individual R and L checkmarks on both phone and Watch (no single checkmark covering both sides of a set) and a rest timer between every step.
   - Two local-only per-exercise rest settings in Exercise details (`liftlog-native:exercise-prefs`, never synced to cloud): **Rest between R and L** (defaults to the exercise's between-sets rest target until customized) and **Rest between sets** (existing rest target).
   - Partial R/L side completion is stored in local-only `liftlog-native:sides` so cloud/PWA `state.session.sets` schema stays untouched; `row.logged` becomes `true` once both R and L are checked.
   - Both phone and Watch drive the exact same per-side state transitions, so logging any side on either device advances both devices identically without timer divergence.

4. **Overtime haptics at green->yellow, yellow->red, and every 30s in red (A4, feature):**
   - Added `RestSession.HapticMark` (`.targetReached`, `.overtimeStarted`, `.overtimeRepeat`) and `nextHapticMark(after:)` (`overtimeHapticInterval = 30s`) in `Core/Sources/LiftLogCore/RestSession.swift`.
   - **Devices that buzz:**
     - **Apple Watch (primary):** `ios/Watch/RestHaptics.swift` plays `.notification` at green->yellow (target reached), `.failure` at yellow->red (allowance exhausted), and `.retry` every 30s in red overtime (kept awake by `WKExtendedRuntimeSession` or active `HKWorkoutSession`).
     - **iPhone (foreground):** `ios/App/RestController.swift` plays `.warning` + heavy impact at green->yellow, `.error` + heavy impact at yellow->red, and `.error` every 30s in red while the app is active (plus existing silent-sound local notification at 0:00 when backgrounded).
   - Haptics stop immediately on logging the set, pausing, or stopping the timer.

5. **History chart: session time + overtime + efficiency (A5, feature):**
   - Added inline SVG History chart (`historyTimerChart`, `historyTimerSeries`, `overtimeEfficiencyPct`) in `web/native/rest-rules.js`, `web/native/native-ui.js`, and `web/native/native.css`.
   - Plots total session time (`#338ced`) and total overtime (`#ff6b70`) per session over time from `#21`'s stored `timer` objects. Sessions without timer data are omitted; partial sessions missing one metric break only that series line as a gap (never plotted as zero).
   - **Efficiency definition (labeled in UI):** `Overtime % = overtime ÷ session time` (lower is tighter), shown in the chart footer (Latest / Avg), hover/tap tooltip, and per-session `.timerstats` line when both totals exist.

6. **Dynamic Island set-progress dots (A7, feature):**
   - Added `SetProgress` (`completed`, `total`, `inProgress`, `dotStates`) in `Core/Sources/LiftLogCore/Workout.swift`, wired through `ContentState.setProgress` (`ios/Shared/RestActivity.swift`), `LiveActivityDriver`, `RestController`, `RestFace`, `SetProgressDots` (`ios/Shared/RestViews.swift`), and `compactLeading` in `ios/Widget/LiftLogWidget.swift`.
   - **Truncation rule:** Strips the ` · Machine` suffix via `ExerciseHeading(displayName).exercise`, tail-truncates the exercise name if needed, and gives `SetProgressDots` `.layoutPriority(1)` so dots never clip while `compactTrailing` timer size/readability stays untouched (`maxWidth: 58`, `.font(.body.weight(.semibold))`).
   - **R/L choice:** Dots represent **full sets** (not individual sides), capped at 6 dots (compact `done/total` fallback above 6), with a distinguishable half-filled tinted ring when one side of the current R/L set is done.

7. **Progression messages on Watch with bidirectional dismiss (A8, feature):**
   - Added `ProgressionAlert` on `Workout` and `WatchEvent.Kind.dismissAlert` (with `alertId`) in `Core/Sources/LiftLogCore/`.
   - Wrapped `celebratePR`, `showRegression`, and `dismissPR` in `web/native/native-ui.js` so all 4 messages (`NEW WEIGHT PR!`, `NEW REP PR!`, `WEIGHT WENT DOWN` / `ASSISTANCE WENT UP`, `REPS WENT DOWN`) mirror to Watch via `workoutForWatch()`.
   - Added `ProgressionAlertOverlay` in `ios/Watch/WatchApp.swift` and `PhoneLink.dismissAlert(_:)` in `ios/Watch/PhoneLink.swift`; dismissing on either phone or Watch clears both immediately.

## Decisions

- **R/L default rest between sides:** Defaults to the exercise's existing between-sets rest target (`restTarget(e)`), editable independently in 15s steps (15s–10m) on the Exercise details screen.
- **R/L warm-up R->L rest:** Uses `min(step.seconds, restSidesTarget(e))` so short custom R<->L rests apply during warm-ups without inflating warm-up rests to full working-set rest when `restSides` is at its default.
- **Dynamic Island compact dots:** Sets (not individual sides), with partial R/L state shown on the current set's dot; machine suffix dropped first before tail-truncating the exercise name.
- **Efficiency definition:** `Overtime % = overtime ÷ session time` (rounded to 1 decimal, omitted when either total is absent or session time is 0).
- **Pre-existing date-sensitive test fixed:** `tests/native-ui.test.mjs` (`PWA round-trip`) passed a hardcoded `2026-12-31T18:00:00Z` in-progress timer without fixing `now`, causing it to expire (>12h) on `2027-01-01`; pinned `now: '2026-12-31T19:00:00.000Z'`.

## Verification

- Local: `npm test` (82 Node tests passing, including Round 2 regressions for R/L `removeSet`/`addSet` full & partial, single-side undo with no local side record on phone & Watch, and rows unlogged in the PWA / stale `{r: true, l: true}` entries), `npm run web:build`, `git diff --check origin/master...HEAD`.
- CI: `Tests` (`web` + `core` Swift tests on Linux), `IPA Build` (`LiftLog-ipa` + `LiftLog-phone-only`), and `IPA Inspection` (tracked on PR).

## Round 2 Fixes (Checker Defects 1–3)

- **Defect 1 (`A3`, removed and re-added R/L set):** Wrapped `removeSet` (and `setOrder` when resetting rows) in `web/native/native-ui.js` to prune `liftlog-native:sides` entries at removed indices (`pruneSideProgressForExercise`), cleared `liftlog-native:sides` on `finish()` (`clearSideProgress`), and stored only partial (single-side) entries in `liftlog-native:sides` (`writeSetSide`) so completed rows rely on `row.logged === true`.
- **Defect 2 (`A3`/`A6`, single-side undo clearing both sides):** `writeSetSide` now initializes from `setSideState(e, i, row)` (falling back to `state.session.sets[e.id][i]`), so undoing one side of a row logged without a local side record (e.g. PWA or pre-update) preserves the other side on both phone (`toggleSide`) and Watch (`applyWatchEvent`), matching Swift's `Workout.apply(.undo)`.
- **Defect 3 (`A3`, row unlogged elsewhere still showing both sides done):** `setSideState` returns `{r: false, l: false}` when `!row` or when a stored `{r: true, l: true}` entry contradicts `row.logged === false`; `hasAnyPartialSides` ignores stale/out-of-bounds entries; `reconcileSideProgress()` prunes stale entries on `pull()` and startup.

## Open / Unverified

- Real-device / on-wrist verification (Dynamic Island compact dots & truncation, Watch R/L checkmarks, Watch & foreground phone haptics at 0:00 / yellow->red / every 30s in red, Watch progression alert display/dismiss, History chart visual check) waits on Nick reinstalling the merged `LiftLog.ipa` via WatchBridge during a real workout.
