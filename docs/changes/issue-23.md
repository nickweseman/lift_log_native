# Issue #23: Watch header never shows part of a machine name (2026-12-31, PR #29)

**What changed.** The set-logger header on the Watch (`ios/Watch/ExerciseHeader.swift`) stays on one line.
`ViewThatFits` takes the first layout from `Core/Sources/LiftLogCore/ExerciseHeading.swift` that fits whole: both at
full size, machine smaller, both smaller, then the exercise name alone. Only that last one may shrink further or be cut.

**Decisions.**
- The name is split at its last " · ", the separator `fullName()` in the web app joins exercise and machine with.
- VoiceOver always reads the full name. The picker list is unchanged.
- A hidden headline character keeps the header the same height in every layout.
- `project.yml` compiles the header into `LiftLogTests` too, so the iPhone simulator can draw it.

**How it was verified.**
- 5 tests in `ExerciseHeadingTests.swift` (`Core`, run on Linux in the `Tests` workflow).
- `watch-longname.png` from simulator run 53008050215 (commit `d5c4a53`, before the rebases): full exercise name, no
  partial machine.
- Current CI results are in PR #29.

**Open.**
- The 4 tests in `ios/Tests/ExerciseHeaderTests.swift` have never run: no Mac runner was free for that job.
- How it looks on the owner's Watch is unverified. After installing the `master` build, open an exercise with a long
  machine name.
- After the merge: confirm the `master` runs are green and post the `LiftLog-ipa` link and IDs on the issue.
