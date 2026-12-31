# Issue #16 — Live Activity Max `relevanceScore` for Open Sessions & Dynamic Island Exercise Name

Date: 2026-12-31
Branch: `mc/issue-16` (PR #18)

## What changed

- **Open-session max `relevanceScore` (N1 / A1):**
  - Added `RestSession.ActivityRelevance` (`activeSession = 100`, `closed = 0`), `RestSession.hasOpenSession` (`sessionStartedAt != nil`), `RestSession.activityRelevanceScore`, `RestTimer.activityRelevanceScore`, and `RestSession.reconcileWorkout(previous:current:at:)` in `Core/Sources/LiftLogCore/RestSession.swift`.
  - Made `RestActivityAttributes.ContentState.timer` optional (`RestTimer?`, encoded/decoded alongside `phase` and `exerciseName` in `ios/Shared/RestActivity.swift`) so `LiveActivityDriver.makeContent` (`ios/App/LiveActivityDriver.swift`) keeps the Live Activity active at `relevanceScore = 100` for the entire open, unfinished workout session:
    - Starts on the first logged warm-up or working set (merely browsing an exercise or picking a category with nothing logged never opens a session or starts a Live Activity).
    - Holds `relevanceScore = 100` across resting countdown, set-time allowance, overtime, paused states, and no-timer gaps after Stop or an exercise's final working set (preserving `#9`'s no-countdown / no-overtime rule between exercises and `#15`'s 3-phase `phase` / `staleDate = nextPhaseTransition(after:)` handling).
    - Ends immediately with `relevanceScore = 0` and `dismissalPolicy: .immediate` when finished in-app (`RestController.finish()`), finished externally in the PWA (same-day or new session via `reconcileWorkout` + `Workout.wasFinishedElsewhere`), when the sole first tap is undone, or when expired via `dropIfAbandoned` (`>4h` past `overtimeStartsAt` for running rests; `>12h` for paused rests or idle open sessions).
- **Current exercise name in Dynamic Island without resetting timer (N3 / A2):**
  - Added `ContentState.exerciseName` (wired through `CodingKeys`, `init(from:)`, and `encode(to:)`), `Workout.activeExerciseName` (`Core/Sources/LiftLogCore/Workout.swift`), and `RestFace.displayName` (`ios/Shared/RestViews.swift`).
  - `RestController.setWorkout` (`ios/App/RestController.swift`) and Watch `.pick` update `exerciseName` without touching `timer.startedAt`, `timer.endsAt`, or `timer.overtimeStartsAt`.
  - `LiftLogWidget.swift` (`ios/Widget/LiftLogWidget.swift`) renders `rest.displayName` alongside the timer in **Expanded** (`.leading` with 2-line tail truncation, `.trailing` unclipped timer) and **Compact** (`compactLeading` capped at 76pt single-line tail truncation, `compactTrailing` unclipped timer); **Minimal** stays timer-only (dumbbell icon when no timer is running).
  - Lock Screen, Dynamic Island, and Watch Smart Stack all use `rest.displayName` and preserve `#15`'s 3-state colors (resting green / allowance amber / overtime red), `lockScreenTime`, 3-phase `watchTime` (`watchTimerInterval(for:)`), `"Set time"` status, stale handling, and Smart Stack `+30` button whenever `phase != .resting && !isPaused` (hiding Pause/+30 when no timer is running).

## Decisions & platform findings (A3 / N2 — UNVERIFIED on devices)

- **ActivityKit `relevanceScore` scope:** Apple documents `ActivityContent.relevanceScore` (0...100 scale) as prioritizing multiple Live Activities *from the same app* (Dynamic Island precedence and Lock Screen vertical order), not cross-app priority over Apple's built-in Workout Live Activity. Setting `relevanceScore = 100` for the entire open session maximizes Lift Log's own relevance signal, but is **not guaranteed** to move Lift Log above Apple's Workout card in the Watch Smart Stack or take the iPhone Dynamic Island big pill from Apple's Workout app. Both surfaces remain **UNVERIFIED** until tested on Nick's devices during a real workout.
- **Interaction with `#24` (Watch Apple Health workout, merged in `6850d9c`):**
  - `master` now includes `WorkoutRecorder` (`HKWorkoutSession` / `HKLiveWorkoutBuilder` on the Watch) and `WatchLink.finishSession()` (`sessions.finish(at: .now)`). `#16` preserves `#24`'s `WatchLink.finishSession()` intact (so `RestController.finish()` ends both the HealthKit session and the Live Activity cleanly without wiping `workout.current` before the page publishes) and incorporates `Workout.wasFinishedElsewhere(comparedTo:)` into `RestSession.reconcileWorkout`.
  - **Tradeoff alternatives if Apple's built-in Workout still outranks Lift Log:**
    1. If Lift Log's own Watch `HKWorkoutSession` (`#24`) works with HealthKit entitlement enabled (requires HealthKit capability preserved on signing; note WatchBridge v0.1.10 likely drops HealthKit on free signing), Nick can skip running Apple's separate Workout app while keeping HR/Fitness recording — eliminating the competing Apple Workout Live Activity.
    2. Keep running Apple Workout in the background, and turn off Workout under **Watch Settings → Smart Stack → Live Activities → Workout → Off** (keeps Apple Workout HR recording while removing its competing Smart Stack card).
    3. Use Lift Log's native Watch app directly instead of the Smart Stack card.
    4. Skip Apple Workout altogether (loses workout HR/Fitness recording unless `#24`'s HealthKit recording is active).
- **Live Activity start constraint:** iOS allows `RestActivity.request` only while the phone app is open or from a `LiveActivityIntent` (not from a background WatchConnectivity tap); once started, Watch taps update it across the entire open session.

## Verification

- Local `npm test`: 59 pass, 0 fail (all web, simulator script, IPA inspection, and artifact resolution tests).
- Swift test counts on this branch: 79 Core `@Test` functions (`QuickLogTests`: 5, `RestSessionTests`: 33, `WorkoutTests`: 21, `HealthWorkoutTests`: 20), 16 `IntentTests` methods (including `testLiveActivityRelevanceScoreAcrossStates`, `testContentStateCodableRoundTripWithExerciseNameAndNilTimer`, and `#24`'s `testSessionOpensAtTheFirstSetAndFinishesOnce`), 6 `LiftLogUITests` methods.
- CI (`Tests`, `IPA Build`, `IPA Inspection`): run on the rebased head of `mc/issue-16` and tracked in PR #18.

## Open / unverified

- Real-device verification on Nick's iPhone 16 Plus (iOS 27) + Watch SE 3 (watchOS 27) after merging and reinstalling the `master` `LiftLog.ipa` via WatchBridge during a real workout with Apple Workout running:
  - Watch Smart Stack ordering (Lift Log vs Apple Workout card).
  - iPhone Dynamic Island big-pill vs detached-pill placement.
  - Dynamic Island expanded & compact exercise name + timer display across all three `#15` phases (resting green, allowance amber, overtime red), long-name truncation with unclipped timer, exercise-switch name update without timer reset, and no-timer open-session state (and no stray card while browsing before logging or after finishing).
- Manual iOS Simulator `IntentTests` / `LiftLogUITests` (`ios.yml`, `workflow_dispatch`): non-blocking known limit.
