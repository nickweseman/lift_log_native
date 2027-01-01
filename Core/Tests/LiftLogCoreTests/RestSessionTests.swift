import Foundation
import Testing
@testable import LiftLogCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func resting(_ seconds: TimeInterval = 120, kind: RestKind = .working) -> RestSession {
    var s = RestSession()
    s.start(key: "set:a:0", label: "Row", kind: kind, seconds: seconds, at: t0)
    return s
}

@Test func countsDownThenUp() {
    let timer = resting().current!
    #expect(timer.remaining(at: at(30)) == 90)
    #expect(timer.overtime(at: at(30)) == 0)
    #expect(!timer.isOver(at: at(119)))
    #expect(timer.isOver(at: at(120)))
    #expect(timer.remaining(at: at(200)) == 0)
    #expect(timer.overtime(at: at(320)) == 200)
}

@Test func totalIsTheSumOfEverySetsOvertime() {
    var s = resting()
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150)) // 30 over
    s.start(key: "set:a:2", label: "Row", kind: .working, seconds: 120, at: at(200)) // early
    s.start(key: "set:b:0", label: "Curl", kind: .working, seconds: 60, at: at(365)) // 45 over
    #expect(s.banked == 75)
    #expect(s.totalOvertime(at: at(435)) == 85)
    let total = s.finish()
    #expect(total == 75) // no set followed the last rest
    #expect(s == RestSession())
}

@Test func testsNeverCountWhileWarmupsCountOvertime() {
    // Timer tests from Settings never count toward session overtime.
    var testOnly = resting(30, kind: .test)
    #expect(testOnly.current!.overtime(at: at(100)) == 70)
    #expect(testOnly.totalOvertime(at: at(100)) == 0)
    testOnly.stop(at: at(100))
    #expect(testOnly.banked == 0)

    // Warm-up intervals (including warm-up -> Set 1) count toward session overtime.
    var warmup = resting(30, kind: .warmup)
    #expect(warmup.current!.overtime(at: at(100)) == 70)
    #expect(warmup.totalOvertime(at: at(100)) == 70)
    warmup.stop(at: at(100))
    #expect(warmup.banked == 70)
}

@Test func sessionOvertimeIncludesWarmupToSet1OverageJan1Sequence() {
    // Reproduces Jan 1 Shoulder Press sequence (A2):
    // Warm-up -> Set 1 over by 60s -> Set 2 rest shows over 1:00 -> Set 2 over by 113s (1:53) shows over 2:53
    // -> Set 2 logged at +113s -> before Set 3 total = 60 + 113 = 173s (NOT 113s).
    let allowance8 = SetAllowance.default.seconds(forReps: 8) // 10 + 4*8 = 42s
    var s = RestSession()
    // Last warm-up completes at t0: 60s rest + 42s Set 1 allowance -> overtime starts at t+102s.
    s.start(key: "warmup:sp:2", label: "Shoulder press", kind: .warmup, seconds: 60,
            allowanceSeconds: allowance8, allowanceReps: 8, at: t0)
    // Set 1 logged at t+162s (60s past target + allowance) -> banks 60s!
    s.start(key: "set:sp:0", label: "Shoulder press", kind: .working, seconds: 150,
            allowanceSeconds: allowance8, allowanceReps: 8, previousAllowance: allowance8, at: at(162))
    #expect(s.banked == 60)
    // During Set 2 rest (t+200s): total overage is 60s (1:00), NOT 0:00.
    #expect(s.totalOvertime(at: at(200)) == 60)
    // Set 2 overtime starts at 162 + 150 + 42 = 354s. At t+467s (+113s = +1:53 current overtime):
    // session total = 60 + 113 = 173s (2:53), NOT 113s.
    #expect(s.current!.overtime(at: at(467)) == 113)
    #expect(s.totalOvertime(at: at(467)) == 173)
    // Set 2 logged at t+467s -> before Set 3 while resting, total overage = 173s (60 + 113).
    s.start(key: "set:sp:1", label: "Shoulder press", kind: .working, seconds: 150,
            allowanceSeconds: allowance8, allowanceReps: 8, previousAllowance: allowance8, at: at(467))
    #expect(s.banked == 173)
    #expect(s.totalOvertime(at: at(500)) == 173)
}

@Test func warmupStillBanksTheWorkingRestBeforeIt() {
    var s = resting()
    s.start(key: "warmup:b:0", label: "Curl", kind: .warmup, seconds: 60, at: at(140))
    #expect(s.banked == 20)
}

@Test func pauseFreezesCountdownAndOvertime() {
    var s = resting()
    s.togglePause(at: at(100))
    #expect(s.current!.remaining(at: at(500)) == 20)
    s.togglePause(at: at(500))
    #expect(s.current!.endsAt == at(520))
    s.togglePause(at: at(530))
    #expect(s.totalOvertime(at: at(900)) == 10)
    s.togglePause(at: at(900))
    #expect(s.totalOvertime(at: at(905)) == 15)
}

@Test func pauseHandlesMinorClockSkewAndStartingNextRestUnpausesCleanly() {
    // Minor clock skew (Watch slightly behind phone): pause clamps to startedAt, resume never shrinks endsAt.
    var skewed = resting(120)
    skewed.togglePause(at: at(-2))
    #expect(skewed.current!.pausedAt == t0)
    #expect(skewed.current!.remaining(at: at(50)) == 120)
    skewed.togglePause(at: at(-1))
    #expect(skewed.current!.pausedAt == nil)
    #expect(skewed.current!.endsAt == at(120))

    // Starting next rest while paused during countdown banks zero overtime and starts unpaused.
    var countdown = resting(120)
    countdown.togglePause(at: at(100)) // 20s remaining
    countdown.start(key: "set:a:1", label: "Row", kind: .working, seconds: 150, at: at(500))
    #expect(countdown.banked == 0)
    #expect(countdown.current!.pausedAt == nil)
    #expect(countdown.current!.remaining(at: at(500)) == 150)

    // Starting next rest while paused during overtime banks only the frozen overtime, not paused duration.
    var over = resting(120)
    over.togglePause(at: at(145)) // +25s overtime frozen
    #expect(over.totalOvertime(at: at(900)) == 25)
    over.start(key: "set:a:1", label: "Row", kind: .working, seconds: 150, at: at(900))
    #expect(over.banked == 25)
    #expect(over.current!.pausedAt == nil)
    #expect(over.current!.remaining(at: at(900)) == 150)
    #expect(over.totalOvertime(at: at(900)) == 25)
}

@Test func pauseFreezesAllowanceWindowAndResumesWithoutJump() {
    var s = RestSession()
    // 120s rest + 42s allowance -> endsAt = at(120), overtimeStartsAt = at(162)
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 120, allowanceSeconds: 42, allowanceReps: 8, at: t0)

    // Enter allowance at t+135 (15s elapsed, 27s remaining) and pause
    s.togglePause(at: at(135))
    #expect(s.current!.phase(at: at(500)) == .allowance)
    #expect(s.current!.allowanceRemaining(at: at(500)) == 27)
    #expect(s.current!.overtime(at: at(500)) == 0)
    #expect(s.totalOvertime(at: at(500)) == 0)
    // Session elapsed continues counting while rest is paused (#19)
    #expect(s.sessionElapsed(at: at(500)) == 500)

    // Resume at t+500: continues from 27s allowance remaining without jump
    s.togglePause(at: at(500))
    #expect(s.current!.pausedAt == nil)
    #expect(s.current!.phase(at: at(500)) == .allowance)
    #expect(s.current!.allowanceRemaining(at: at(500)) == 27)
    #expect(s.current!.allowanceRemaining(at: at(510)) == 17)
    #expect(s.current!.phase(at: at(527)) == .overtime)
    #expect(s.current!.overtime(at: at(537)) == 10)
    #expect(s.totalOvertime(at: at(537)) == 10)

    // Starting next rest while paused in allowance banks 0 overtime and starts unpaused
    var pausedInAllowance = RestSession()
    pausedInAllowance.start(key: "set:a:0", label: "Row", kind: .working, seconds: 120, allowanceSeconds: 42, allowanceReps: 8, at: t0)
    pausedInAllowance.togglePause(at: at(140))
    pausedInAllowance.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, allowanceSeconds: 42, allowanceReps: 8, previousAllowance: 42, at: at(600))
    #expect(pausedInAllowance.banked == 0)
    #expect(pausedInAllowance.current!.pausedAt == nil)
    #expect(pausedInAllowance.current!.remaining(at: at(600)) == 120)
}

@Test func extendAddsTimeOrErasesOvertime() {
    var s = resting()
    s.extend(at: at(10))
    #expect(s.current!.endsAt == at(150))
    s.extend(at: at(250)) // 100 over
    #expect(s.current!.remaining(at: at(250)) == 30)
    #expect(s.totalOvertime(at: at(250)) == 0)
}

@Test func extendWhilePausedStaysPaused() {
    var s = resting()
    s.togglePause(at: at(150))
    s.extend(at: at(400))
    #expect(s.current!.remaining(at: at(400)) == 30)
    s.togglePause(at: at(500))
    #expect(s.current!.remaining(at: at(500)) == 30)
}

@Test func extendKeepsOvertimeOfEarlierSets() {
    var s = resting()
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150))
    s.extend(at: at(400))
    #expect(s.totalOvertime(at: at(400)) == 30)
}

@Test func undoRestoresTheRestBefore() {
    var s = resting()
    let before = s
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150))
    s.undoStart(key: "set:a:0") // not the running one
    #expect(s.current!.key == "set:a:1")
    s.undoStart(key: "set:a:1")
    #expect(s.current == before.current)
    #expect(s.banked == 0)
    #expect(s.totalOvertime(at: at(160)) == 40)
}

@Test func undoOfTheOnlyRestClearsIt() {
    var s = resting()
    s.undoStart(key: "set:a:0")
    #expect(s.current == nil)
}

@Test func stopKeepsOvertime() {
    var s = resting()
    s.stop(at: at(130))
    #expect(s.current == nil)
    #expect(s.banked == 10)
}

@Test func controlsDoNothingWithoutARest() {
    var s = RestSession()
    s.togglePause(at: t0)
    s.shorten(at: t0)
    s.extend(at: t0)
    s.stop(at: t0)
    #expect(s == RestSession())
}

@Test func shortenSubtracts30sClampsAtZeroAndIsNoOpInOvertime() {
    var s = resting(120)
    s.shorten(at: at(10)) // 110 left -> 80 left
    #expect(s.current!.remaining(at: at(10)) == 80)
    s.shorten(at: at(70)) // 20 left -> clamped to 0, no fabricated overtime
    #expect(s.current!.remaining(at: at(70)) == 0)
    #expect(s.current!.overtime(at: at(70)) == 0)
    #expect(s.current!.isOver(at: at(70)))

    // Already in overtime (+25s): -30s is a no-op (does not add or erase overtime)
    s.shorten(at: at(95))
    #expect(s.current!.overtime(at: at(95)) == 25)
    #expect(s.totalOvertime(at: at(95)) == 25)

    // +30s still erases overtime and counts down from 30s
    s.extend(at: at(95))
    #expect(s.current!.remaining(at: at(95)) == 30)
    #expect(s.totalOvertime(at: at(95)) == 0)

    // Paused countdown: -30s subtracts while staying paused and clamps at zero
    var paused = resting(100)
    paused.togglePause(at: at(40)) // 60 left
    paused.shorten(at: at(50)) // 30 left
    #expect(paused.current!.pausedAt == at(40))
    #expect(paused.current!.remaining(at: at(500)) == 30)
    paused.shorten(at: at(60)) // 0 left, still paused, 0 overtime
    #expect(paused.current!.remaining(at: at(500)) == 0)
    #expect(paused.current!.overtime(at: at(500)) == 0)
}

@Test func stopForFinalSetBanksOvertimeClearsTimerAndUndoRestores() {
    var s = resting(120)
    s.stopForFinalSet(key: "set:a:2", at: at(150)) // 30s over on previous rest
    #expect(s.current == nil)
    #expect(s.banked == 30)
    // Walking between exercises accrues zero additional overtime
    #expect(s.totalOvertime(at: at(400)) == 30)
    // Unchecking an unrelated set does nothing
    s.undoStart(key: "set:a:1")
    #expect(s.current == nil)
    // Unchecking the final set restores the previous rest and its overtime
    s.undoStart(key: "set:a:2")
    #expect(s.current?.key == "set:a:0")
    #expect(s.banked == 0)
    #expect(s.totalOvertime(at: at(160)) == 40)
    // Completing again then starting next exercise starts fresh while keeping banked overtime
    s.stopForFinalSet(key: "set:a:2", at: at(160))
    #expect(s.banked == 40)
    s.start(key: "warmup:b:0", label: "Curl", kind: .warmup, seconds: 30, at: at(300))
    #expect(s.current?.key == "warmup:b:0")
    #expect(s.banked == 40)
}

@Test func forgottenRestIsDropped() {
    var s = resting()
    s.dropIfAbandoned(at: at(120 + 4 * 3600))
    #expect(s.current != nil)
    s.dropIfAbandoned(at: at(121 + 4 * 3600))
    #expect(s.current == nil)
}

@Test func hapticMarks() {
    // Zero-allowance timer: target at 120s, then every 30s in red overtime (150, 180, 210...), stops on pause/stop.
    var s = resting()
    #expect(s.nextHapticMark(after: at(5)) == RestSession.HapticMark(at: at(120), kind: .targetReached))
    #expect(s.nextHapticMark(after: at(120)) == RestSession.HapticMark(at: at(150), kind: .overtimeRepeat))
    #expect(s.nextHapticMark(after: at(150)) == RestSession.HapticMark(at: at(180), kind: .overtimeRepeat))
    #expect(s.nextHapticMark(after: at(200)) == RestSession.HapticMark(at: at(210), kind: .overtimeRepeat))
    s.togglePause(at: at(200))
    #expect(s.nextHapticMark(after: at(200)) == nil)
    #expect(s.nextMark(after: at(200)) == nil)
    s.togglePause(at: at(250)) // resumed -> endsAt = 170 -> next 30s mark at 260
    #expect(s.nextHapticMark(after: at(250)) == RestSession.HapticMark(at: at(260), kind: .overtimeRepeat))
    s.stop(at: at(255))
    #expect(s.nextHapticMark(after: at(255)) == nil)
}

@Test func activityRelevanceScoreStaysMaxForOpenUnfinishedSession() {
    // Closed session with no active timer -> 0 (ActivityRelevance.closed)
    var s = RestSession()
    #expect(!s.hasOpenSession)
    #expect(s.activityRelevanceScore == RestSession.ActivityRelevance.closed)
    #expect(RestSession.ActivityRelevance.activeSession == 100)
    #expect(RestSession.ActivityRelevance.activeSession > RestSession.ActivityRelevance.closed)

    // Active countdown, allowance, overtime, and paused across working, warm-up, and test rests all hold max (100)
    for kind in [RestKind.working, .warmup, .test] {
        var r = RestSession()
        r.start(key: "set:a:0", label: "Row", kind: kind, seconds: 60, allowanceSeconds: 38, allowanceReps: 7, at: t0)
        #expect(r.hasOpenSession == (kind != .test))
        #expect(r.current!.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
        #expect(r.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

        if kind != .test {
            // Inside set-time allowance window (t = 75, between endsAt=60 and overtimeStartsAt=98): score stays 100
            #expect(r.current!.phase(at: at(75)) == .allowance)
            #expect(r.current!.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
            #expect(r.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
        }

        // Paused during allowance (or resting for test) still holds max (100)
        r.togglePause(at: at(75))
        if kind != .test {
            #expect(r.current!.phase(at: at(500)) == .allowance)
        }
        #expect(r.current!.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
        #expect(r.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

        // Resumed and past target + allowance (overtime) still holds max (100)
        r.togglePause(at: at(500))
        #expect(r.current!.isOver(at: at(550)))
        #expect(r.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

        // +30s and -30s keep max (100)
        r.extend(at: at(600))
        #expect(r.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
        r.shorten(at: at(600))
        #expect(r.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    }

    // Standalone Settings timer test never opens a session: stopping it drops immediately to 0
    var testOnly = resting(30, kind: .test)
    #expect(!testOnly.hasOpenSession)
    #expect(testOnly.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    testOnly.stop(at: at(10))
    #expect(!testOnly.hasOpenSession)
    #expect(testOnly.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // After final working set or Stop in a real workout: no timer runs and no overtime accrues,
    // yet the open session keeps relevance at max (100) until finished or abandoned.
    s = resting(60)
    s.stopForFinalSet(key: "set:a:2", at: at(70))
    #expect(s.current == nil)
    #expect(s.banked == 10)
    #expect(s.totalOvertime(at: at(400)) == 10)
    #expect(s.hasOpenSession)
    #expect(s.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

    s.undoStart(key: "set:a:2")
    #expect(s.hasOpenSession)
    #expect(s.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

    s.stop(at: at(80))
    #expect(s.current == nil)
    #expect(s.hasOpenSession)
    #expect(s.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

    // Undoing the very first tap clears sessionStartedAt -> closed (0)
    var singleTap = resting(60, kind: .warmup)
    #expect(singleTap.hasOpenSession)
    singleTap.undoStart(key: "set:a:0")
    #expect(!singleTap.hasOpenSession)
    #expect(singleTap.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // Finishing the workout drops back to closed (0)
    s = resting(60)
    _ = s.finish()
    #expect(!s.hasOpenSession)
    #expect(s.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // Abandoned running rest measures 4h from overtimeStartsAt (endsAt + allowanceSeconds), not endsAt
    var withAllowance = RestSession()
    withAllowance.start(key: "set:a:0", label: "Row", kind: .working, seconds: 60, allowanceSeconds: 38, allowanceReps: 7, at: t0)
    withAllowance.dropIfAbandoned(at: at(60 + 38 + 4 * 3600))
    #expect(withAllowance.hasOpenSession)
    #expect(withAllowance.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    withAllowance.dropIfAbandoned(at: at(61 + 38 + 4 * 3600))
    #expect(!withAllowance.hasOpenSession)
    #expect(withAllowance.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // Abandoned paused rest (>12h past pausedAt) drops back to closed (0); <=12h stays open
    var paused = resting(60)
    paused.togglePause(at: at(20))
    paused.dropIfAbandoned(at: at(20 + 12 * 3600))
    #expect(paused.hasOpenSession)
    #expect(paused.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    paused.dropIfAbandoned(at: at(21 + 12 * 3600))
    #expect(!paused.hasOpenSession)
    #expect(paused.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // Abandoned idle open session (no timer running, >12h past sessionStartedAt) drops to closed (0)
    var idleOpen = resting(60)
    idleOpen.stop(at: at(30))
    idleOpen.dropIfAbandoned(at: at(12 * 3600))
    #expect(idleOpen.hasOpenSession)
    #expect(idleOpen.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    idleOpen.dropIfAbandoned(at: at(12 * 3600 + 1))
    #expect(!idleOpen.hasOpenSession)
    #expect(idleOpen.activityRelevanceScore == RestSession.ActivityRelevance.closed)
}

@Test func survivesSavingAndLoading() throws {
    var s = resting()
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150))
    var loaded = try JSONDecoder().decode(RestSession.self, from: JSONEncoder().encode(s))
    #expect(loaded == s)
    loaded.undoStart(key: "set:a:1")
    #expect(loaded.current?.key == "set:a:0")
}

@Test func clockFormat() {
    #expect(clockText(0) == "0:00")
    #expect(clockText(65.9) == "1:05")
    #expect(clockText(3725) == "1:02:05")
    #expect(clockText(-3) == "0:00")
}

@Test func setAllowanceFormulaDefaultsCustomClampingAndUnilateral() {
    let def = SetAllowance.default
    #expect(def.setupSeconds == 10)
    #expect(def.perRepSeconds == 4)
    #expect(def.seconds(forReps: 7) == 38)
    #expect(def.seconds(forReps: 5) == 30)
    #expect(def.seconds(forReps: 10) == 50)
    #expect(def.seconds(forReps: 0) == 10)
    #expect(def.seconds(forReps: -3) == 10)
    // Unilateral per-side exercises sum both sides
    #expect(def.seconds(forReps: 8, repsL: 7) == 70)

    // Custom settings and clamping
    let custom = SetAllowance(setupSeconds: 15, perRepSeconds: 3)
    #expect(custom.seconds(forReps: 8) == 39)
    let zeroed = SetAllowance(setupSeconds: -5, perRepSeconds: -2)
    #expect(zeroed.setupSeconds == 0)
    #expect(zeroed.perRepSeconds == 0)
    #expect(zeroed.seconds(forReps: 10) == 0)
    let capped = SetAllowance(setupSeconds: 999, perRepSeconds: 99)
    #expect(capped.setupSeconds == SetAllowance.maxSetup)
    #expect(capped.perRepSeconds == SetAllowance.maxPerRep)
}

@Test func phaseTransitionsAndOvertimeBoundariesWithAllowance() {
    // Target 150s, 7 prefilled reps -> 38s allowance -> overtime starts at 188s
    var s = RestSession()
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150,
            allowanceSeconds: SetAllowance.default.seconds(forReps: 7), at: t0)
    let timer = s.current!
    #expect(timer.allowanceSeconds == 38)
    #expect(timer.endsAt == at(150))
    #expect(timer.overtimeStartsAt == at(188))

    // Resting phase (before target)
    #expect(timer.phase(at: at(0)) == .resting)
    #expect(timer.phase(at: at(149.9)) == .resting)
    #expect(!timer.hasReachedTarget(at: at(149.9)))
    #expect(!timer.isOver(at: at(149.9)))
    #expect(timer.overtime(at: at(149.9)) == 0)
    #expect(timer.nextPhaseTransition(after: at(10)) == at(150))

    // Exact target boundary (t = 150): transitions resting -> allowance
    #expect(timer.phase(at: at(150)) == .allowance)
    #expect(timer.hasReachedTarget(at: at(150)))
    #expect(!timer.isOver(at: at(150)))
    #expect(timer.remaining(at: at(150)) == 0)
    #expect(timer.allowanceRemaining(at: at(150)) == 38)
    #expect(timer.allowanceElapsed(at: at(150)) == 0)
    #expect(timer.overtime(at: at(150)) == 0)
    #expect(s.totalOvertime(at: at(150)) == 0)
    #expect(timer.nextPhaseTransition(after: at(150)) == at(188))

    // Mid-allowance (t = 170): 18s allowance remaining, 0 overtime
    #expect(timer.phase(at: at(170)) == .allowance)
    #expect(timer.allowanceRemaining(at: at(170)) == 18)
    #expect(timer.allowanceElapsed(at: at(170)) == 20)
    #expect(timer.overtime(at: at(170)) == 0)
    #expect(s.totalOvertime(at: at(170)) == 0)

    // Just before target + allowance (t = 187.9): still allowance, 0 overtime
    #expect(timer.phase(at: at(187.9)) == .allowance)
    #expect(!timer.isOver(at: at(187.9)))
    #expect(timer.overtime(at: at(187.9)) == 0)

    // Exact target + allowance boundary (t = 188): transitions allowance -> overtime, 0s overtime
    #expect(timer.phase(at: at(188)) == .overtime)
    #expect(timer.isOver(at: at(188)))
    #expect(timer.allowanceRemaining(at: at(188)) == 0)
    #expect(timer.overtime(at: at(188)) == 0)
    #expect(s.totalOvertime(at: at(188)) == 0)
    #expect(timer.nextPhaseTransition(after: at(188)) == nil)

    // Target + allowance + 20s (t = 208): exactly 20s overtime
    #expect(timer.phase(at: at(208)) == .overtime)
    #expect(timer.overtime(at: at(208)) == 20)
    #expect(s.totalOvertime(at: at(208)) == 20)
}

@Test func recordedOvertimeExcludesAllowanceAndUsesActualLoggedReps() {
    let allowance = SetAllowance.default
    // Exact target + allowance -> 0 banked overtime
    var exact = RestSession()
    exact.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150,
                allowanceSeconds: allowance.seconds(forReps: 7), at: t0) // 150 + 38 = 188
    exact.start(key: "set:a:1", label: "Row", kind: .working, seconds: 150,
                allowanceSeconds: allowance.seconds(forReps: 7),
                previousAllowance: allowance.seconds(forReps: 7), at: at(188))
    #expect(exact.banked == 0)

    // Target + allowance + 20s -> 20s banked overtime
    var over = RestSession()
    over.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150,
               allowanceSeconds: allowance.seconds(forReps: 7), at: t0)
    over.start(key: "set:a:1", label: "Row", kind: .working, seconds: 150,
               allowanceSeconds: allowance.seconds(forReps: 7),
               previousAllowance: allowance.seconds(forReps: 7), at: at(208))
    #expect(over.banked == 20)

    // Prefilled 7 reps (38s), but actually logged 10 reps (50s) at t = 200 -> 0s banked (150 + 50 == 200)
    var moreReps = RestSession()
    moreReps.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150,
                   allowanceSeconds: allowance.seconds(forReps: 7), at: t0)
    moreReps.start(key: "set:a:1", label: "Row", kind: .working, seconds: 150,
                   allowanceSeconds: allowance.seconds(forReps: 8),
                   previousAllowance: allowance.seconds(forReps: 10), at: at(200))
    #expect(moreReps.banked == 0)

    // Prefilled 10 reps (50s), but actually logged 5 reps (30s) at t = 200 -> 20s banked (200 - (150 + 30))
    var fewerReps = RestSession()
    fewerReps.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150,
                    allowanceSeconds: allowance.seconds(forReps: 10), at: t0)
    fewerReps.stopForFinalSet(key: "set:a:1", previousAllowance: allowance.seconds(forReps: 5), at: at(200))
    #expect(fewerReps.banked == 20)
    #expect(fewerReps.current == nil)
}

@Test func repCountChangeMidRestRecomputesAllowanceAndPhase() {
    let allowance = SetAllowance.default
    var s = RestSession()
    // Start with 8 prefilled reps (42s allowance -> overtime at 192s)
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150,
            allowanceSeconds: allowance.seconds(forReps: 8), at: t0)
    // At t = 185s: inside allowance (7s remaining)
    #expect(s.current!.phase(at: at(185)) == .allowance)
    #expect(s.current!.allowanceRemaining(at: at(185)) == 7)

    // Reduce prefilled reps to 5 (30s allowance -> overtime at 180s): immediately flips to overtime +5s!
    s.setAllowance(allowance.seconds(forReps: 5))
    #expect(s.current!.phase(at: at(185)) == .overtime)
    #expect(s.current!.overtime(at: at(185)) == 5)

    // Increase prefilled reps to 10 (50s allowance -> overtime at 200s): back inside allowance (15s remaining)!
    s.setAllowance(allowance.seconds(forReps: 10))
    #expect(s.current!.phase(at: at(185)) == .allowance)
    #expect(s.current!.allowanceRemaining(at: at(185)) == 15)
    #expect(s.current!.overtime(at: at(185)) == 0)

    // Warm-ups also receive allowance, count overtime toward session total, and support live updates; timer tests stay at 0
    var wu = RestSession()
    wu.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30,
             allowanceSeconds: allowance.seconds(forReps: 10), allowanceReps: 10, at: t0)
    #expect(wu.current!.allowanceSeconds == 50)
    #expect(wu.current!.allowanceReps == 10)
    #expect(wu.current!.phase(at: at(29)) == .resting)
    #expect(wu.current!.phase(at: at(30)) == .allowance)
    #expect(wu.current!.allowanceRemaining(at: at(35)) == 45)
    #expect(wu.current!.phase(at: at(80)) == .overtime)
    #expect(wu.current!.overtime(at: at(95)) == 15)
    #expect(wu.totalOvertime(at: at(95)) == 15) // warm-up overtime counts toward session total
    wu.setAllowance(40, reps: 7)
    #expect(wu.current!.allowanceSeconds == 40)
    #expect(wu.current!.allowanceReps == 7)
    wu.stop(at: at(95))
    #expect(wu.banked == 25) // 95 - (30 + 40) = 25s

    // Timer tests stay at 0 allowance, never bank overtime, and ignore setAllowance
    var t = resting(10, kind: .test)
    t.setAllowance(40, reps: 7)
    #expect(t.current!.allowanceSeconds == 0)
    #expect(t.current!.allowanceReps == nil)
    #expect(t.totalOvertime(at: at(30)) == 0)
}

@Test func extendShortenPauseAndHapticsWithAllowance() {
    var s = RestSession()
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150, allowanceSeconds: 38, at: t0)

    // Haptics (A4): green->yellow at target (150s), yellow->red at overtime start (188s), then every 30s in red (218, 248, 278...).
    #expect(s.nextHapticMark(after: at(5)) == RestSession.HapticMark(at: at(150), kind: .targetReached))
    #expect(s.nextHapticMark(after: at(150)) == RestSession.HapticMark(at: at(188), kind: .overtimeStarted))
    #expect(s.nextHapticMark(after: at(170)) == RestSession.HapticMark(at: at(188), kind: .overtimeStarted))
    #expect(s.nextHapticMark(after: at(188)) == RestSession.HapticMark(at: at(218), kind: .overtimeRepeat))
    #expect(s.nextHapticMark(after: at(218)) == RestSession.HapticMark(at: at(248), kind: .overtimeRepeat))
    #expect(s.nextHapticMark(after: at(250)) == RestSession.HapticMark(at: at(278), kind: .overtimeRepeat))
    #expect(s.nextMark(after: at(150)) == at(188))
    #expect(s.nextMark(after: at(188)) == at(218))

    // Pause during allowance freezes allowance countdown and resumes cleanly
    s.togglePause(at: at(160)) // 28s of allowance left
    #expect(s.current!.phase(at: at(500)) == .allowance)
    #expect(s.current!.allowanceRemaining(at: at(500)) == 28)
    s.togglePause(at: at(500)) // shifts endsAt by +340 -> endsAt = 490, overtimeStartsAt = 528
    #expect(s.current!.allowanceRemaining(at: at(500)) == 28)
    #expect(s.current!.phase(at: at(528)) == .overtime)

    // -30s in allowance is a no-op; +30s in allowance exits to 30s resting followed by full 38s allowance
    s.shorten(at: at(510))
    #expect(s.current!.allowanceRemaining(at: at(510)) == 18)
    s.extend(at: at(510))
    #expect(s.current!.phase(at: at(510)) == .resting)
    #expect(s.current!.remaining(at: at(510)) == 30)
    #expect(s.current!.endsAt == at(540))
    #expect(s.current!.overtimeStartsAt == at(578))

    // +30s in overtime erases accrued overtime and resets to 30s resting + full 38s allowance
    #expect(s.totalOvertime(at: at(600)) == 22)
    s.extend(at: at(600))
    #expect(s.current!.phase(at: at(600)) == .resting)
    #expect(s.current!.remaining(at: at(600)) == 30)
    #expect(s.totalOvertime(at: at(600)) == 0)
    #expect(s.current!.overtimeStartsAt == at(668))
}

@Test func watchTimerIntervalCoversAllThreePhasesAndEdgeCases() {
    var s = RestSession()
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150, allowanceSeconds: 38, allowanceReps: 7, at: t0)
    let timer = s.current!
    let restingRange = timer.watchTimerInterval(for: .resting)
    let allowanceRange = timer.watchTimerInterval(for: .allowance)
    let overtimeRange = timer.watchTimerInterval(for: .overtime)
    #expect(restingRange == t0...at(150))
    #expect(allowanceRange == at(150)...at(188))
    #expect(overtimeRange == at(188)...at(188 + RestSession.abandonedAfter))
    // Zero-gap continuity across all three intervals so inline Smart Stack / Lock Screen ranges stay accurate when suspended
    #expect(restingRange.upperBound == allowanceRange.lowerBound)
    #expect(allowanceRange.upperBound == overtimeRange.lowerBound)

    // Extend from overtime resets all three ranges cleanly with zero gaps
    s.extend(at: at(220))
    let extended = s.current!
    #expect(extended.watchTimerInterval(for: .resting) == t0...at(250))
    #expect(extended.watchTimerInterval(for: .allowance) == at(250)...at(288))
    #expect(extended.watchTimerInterval(for: .overtime) == at(288)...at(288 + RestSession.abandonedAfter))

    // Shortening to zero clamps cleanly without producing an invalid range
    var short = resting(20)
    short.shorten(at: at(5))
    let clamped = short.current!
    #expect(clamped.watchTimerInterval(for: .resting) == t0...at(5))
    #expect(clamped.watchTimerInterval(for: .allowance) == at(5)...at(5))
    #expect(clamped.watchTimerInterval(for: .overtime) == at(5)...at(5 + RestSession.abandonedAfter))

    // Defensive guard when startedAt > endsAt (skewed input)
    let skewed = RestTimer(key: "k", label: "Row", kind: .working, startedAt: at(100), endsAt: at(60), allowanceSeconds: 0)
    #expect(skewed.watchTimerInterval(for: .resting) == at(60)...at(60))
    #expect(skewed.watchTimerInterval(for: .allowance) == at(60)...at(60))
    #expect(skewed.watchTimerInterval(for: .overtime) == at(60)...at(60 + RestSession.abandonedAfter))
    #expect(skewed.watchTimerInterval(for: .resting).upperBound == skewed.watchTimerInterval(for: .allowance).lowerBound)
    #expect(skewed.watchTimerInterval(for: .allowance).upperBound == skewed.watchTimerInterval(for: .overtime).lowerBound)
}

@Test func legacyRestTimerWithoutAllowanceDecodesWithZeroAllowance() throws {
    let original = RestTimer(key: "k", label: "Row", kind: .working, startedAt: t0, endsAt: at(120))
    let data = try JSONEncoder().encode(original)
    // Strip allowanceSeconds to simulate persisted data from an older build
    var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    obj.removeValue(forKey: "allowanceSeconds")
    let legacyData = try JSONSerialization.data(withJSONObject: obj)
    let decoded = try JSONDecoder().decode(RestTimer.self, from: legacyData)
    #expect(decoded.allowanceSeconds == 0)
    #expect(decoded.phase(at: at(120)) == .overtime)
}

@Test func serverAddress() {
    #expect(ServerAddress.normalize(" lift.example.com/ ") == "https://lift.example.com")
    #expect(ServerAddress.normalize("https://Lift.example.com/api/sync?x=1") == "https://lift.example.com")
    #expect(ServerAddress.normalize("https://lift.example.com:8443") == "https://lift.example.com:8443")
    for bad in ["", "http://lift.example.com", "ftp://a.b", "https://user:pw@a.b", "nonsense", "http://localhost:1"] {
        #expect(ServerAddress.normalize(bad) == nil, "\(bad)")
    }
    #expect(ServerAddress.normalize("http://127.0.0.1:8790", allowLocalHTTP: true) == "http://127.0.0.1:8790")
    #expect(ServerAddress.normalize("http://a.b", allowLocalHTTP: true) == nil)
}

@Test func sessionStartsAtFirstWarmupAndKeepsCountingThroughExercisesAndOvertime() {
    var s = RestSession()
    #expect(s.sessionStartedAt == nil)
    #expect(s.sessionElapsed(at: t0) == nil)

    // Timer test from Settings never starts the workout session.
    s.start(key: "test", label: "Timer test", kind: .test, seconds: 10, at: at(-60))
    #expect(s.sessionStartedAt == nil)
    s.stop(at: at(-50))
    #expect(s.sessionStartedAt == nil)

    // First warm-up starts the session clock.
    s.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30, at: t0)
    #expect(s.sessionStartedAt == t0)
    #expect(s.sessionElapsed(at: at(25)) == 25)

    // Second warm-up and working sets do not reset sessionStartedAt; warm-up overages bank too (A2).
    // warmup:a:0 (30s) -> at(45) banks 15s; warmup:a:1 (60s -> 105) -> at(120) banks 15s (banked = 30s).
    s.start(key: "warmup:a:1", label: "Row", kind: .warmup, seconds: 60, at: at(45))
    #expect(s.sessionStartedAt == t0)
    #expect(s.banked == 15)
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 120, at: at(120))
    #expect(s.sessionStartedAt == t0)
    #expect(s.banked == 30)
    #expect(s.sessionElapsed(at: at(270)) == 270)
    #expect(s.totalOvertime(at: at(270)) == 60)

    // Pausing rest freezes rest/overtime, while session elapsed keeps counting.
    s.togglePause(at: at(270))
    #expect(s.totalOvertime(at: at(330)) == 60)
    #expect(s.sessionElapsed(at: at(330)) == 330)
    s.togglePause(at: at(330))

    // Extending (+30s) erases current overtime (keeping prior banked 30s), while session elapsed keeps counting.
    s.extend(at: at(340))
    #expect(s.totalOvertime(at: at(340)) == 30)
    #expect(s.sessionElapsed(at: at(340)) == 340)

    // Final working set stops rest timer between exercises, keeps session clock running.
    s.stopForFinalSet(key: "set:a:2", at: at(400))
    #expect(s.current == nil)
    #expect(s.sessionStartedAt == t0)
    #expect(s.sessionElapsed(at: at(550)) == 550)

    // Next exercise warm-up continues the same session elapsed clock.
    s.start(key: "warmup:b:0", label: "Curl", kind: .warmup, seconds: 30, at: at(550))
    #expect(s.sessionStartedAt == t0)
    #expect(s.sessionElapsed(at: at(600)) == 600)

    // Stopping rest manually preserves session start; finishing clears it.
    s.stop(at: at(610))
    #expect(s.sessionStartedAt == t0)
    _ = s.finish()
    #expect(s.sessionStartedAt == nil)
    #expect(s.sessionElapsed(at: at(700)) == nil)
}

@Test func sessionFallsBackToFirstWorkingSetWhenNoWarmupLogged() {
    var s = RestSession()
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150, at: at(100))
    #expect(s.sessionStartedAt == at(100))
    #expect(s.sessionElapsed(at: at(250)) == 150)

    // A later warm-up on another exercise never moves session start forward.
    s.start(key: "warmup:b:0", label: "Curl", kind: .warmup, seconds: 30, at: at(600))
    #expect(s.sessionStartedAt == at(100))
    #expect(s.sessionElapsed(at: at(650)) == 550)

    // Single-set exercise starting directly with stopForFinalSet also sets session start.
    var singleSet = RestSession()
    singleSet.stopForFinalSet(key: "set:c:0", at: at(50))
    #expect(singleSet.sessionStartedAt == at(50))
    #expect(singleSet.sessionElapsed(at: at(110)) == 60)
    singleSet.undoStart(key: "set:c:0")
    #expect(singleSet.sessionStartedAt == nil)
}

@Test func undoFirstTapClearsSessionStartWhileLaterUndoPreservesIt() {
    var s = RestSession()
    s.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30, at: t0)
    #expect(s.sessionStartedAt == t0)
    s.undoStart(key: "warmup:a:0")
    #expect(s.sessionStartedAt == nil)

    s.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30, at: at(30))
    s.start(key: "warmup:a:1", label: "Row", kind: .warmup, seconds: 60, at: at(70))
    s.undoStart(key: "warmup:a:1")
    #expect(s.sessionStartedAt == at(30))
    #expect(s.sessionElapsed(at: at(100)) == 70)
}

@Test func sessionStartSurvivesRelaunchAndDecodesLegacyPayloads() throws {
    var s = RestSession()
    s.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30, at: t0)
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 120, at: at(120)) // 90s warmup->set1 banked
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(300)) // +60s = 150s banked

    let data = try JSONEncoder().encode(s)
    let relaunched = try JSONDecoder().decode(RestSession.self, from: data)
    #expect(relaunched == s)
    #expect(relaunched.sessionStartedAt == t0)
    // 42m10s later (2530s), elapsed is derived from the stored timestamp.
    #expect(relaunched.sessionElapsed(at: at(2530)) == 2530)
    #expect(clockText(relaunched.sessionElapsed(at: at(2530)) ?? 0) == "42:10")
    #expect(relaunched.banked == 150)

    // Relaunch between exercises (current == nil after final set) also restores session elapsed.
    var between = s
    between.stopForFinalSet(key: "set:a:2", at: at(450))
    let betweenReloaded = try JSONDecoder().decode(RestSession.self, from: JSONEncoder().encode(between))
    #expect(betweenReloaded.current == nil)
    #expect(betweenReloaded.sessionStartedAt == t0)
    #expect(betweenReloaded.sessionElapsed(at: at(1800)) == 1800)

    // Legacy persisted JSON without sessionStartedAt decodes cleanly.
    let legacy = try JSONDecoder().decode(RestSession.self, from: Data(#"{"banked":45}"#.utf8))
    #expect(legacy.banked == 45)
    #expect(legacy.sessionStartedAt == nil)
    #expect(legacy.sessionElapsed(at: at(100)) == nil)

    // Idle session abandoned past 12h is cleared; <= 12h stays active.
    var idle = betweenReloaded
    let droppedAtBoundary = idle.dropIfAbandoned(at: at(12 * 3600))
    #expect(!droppedAtBoundary)
    #expect(idle.sessionStartedAt == t0)
    let droppedAfterBoundary = idle.dropIfAbandoned(at: at(12 * 3600 + 1))
    #expect(droppedAfterBoundary)
    #expect(idle == RestSession())

    // Paused rest abandoned past 12h also reports true from dropIfAbandoned.
    var paused = resting(60)
    paused.togglePause(at: at(20))
    let droppedPausedAtBoundary = paused.dropIfAbandoned(at: at(20 + 12 * 3600))
    #expect(!droppedPausedAtBoundary)
    #expect(paused.hasOpenSession)
    let droppedPausedAfterBoundary = paused.dropIfAbandoned(at: at(21 + 12 * 3600))
    #expect(droppedPausedAfterBoundary)
    #expect(paused == RestSession())
}

@Test func finishSummaryCapturesRunningAllowanceAdjustedOvertimeAndSessionStart() {
    let allowance = SetAllowance.default.seconds(forReps: 8) // 10 + 4*8 = 42s
    var s = RestSession()
    s.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30, allowanceSeconds: 50, at: t0)
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150, allowanceSeconds: allowance, at: at(60))
    // Set 2 at 60 + 150 + 42 + 30 = 282s -> 30s banked; starts 150s rest + 42s allowance (overtime starts at 474s).
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 150,
            allowanceSeconds: allowance, previousAllowance: allowance, at: at(282))
    #expect(s.banked == 30)

    // Finishing during the allowance window (460s < 474s) counts only banked 30s.
    var duringAllowance = s
    let allowSummary = duringAllowance.finishSummary(at: at(460))
    #expect(allowSummary.overtime == 30)
    #expect(allowSummary.startedAt == t0)
    #expect(duringAllowance == RestSession())

    // Finishing 120s into overtime (594s = 474 + 120) captures totalOvertime(at:) = 30 + 120 = 150s (matches Watch).
    #expect(s.totalOvertime(at: at(594)) == 150)
    let overSummary = s.finishSummary(at: at(594))
    #expect(overSummary.overtime == 150)
    #expect(overSummary.startedAt == t0)
    #expect(s == RestSession())

    // Finishing during a running warm-up overtime counts warm-up overtime; timer tests never count.
    var wu = RestSession()
    wu.start(key: "warmup:a:0", label: "Row", kind: .warmup, seconds: 30, allowanceSeconds: 0, at: t0)
    let wuSummary = wu.finishSummary(at: at(200))
    #expect(wuSummary.overtime == 170)
    #expect(wuSummary.startedAt == t0)

    var timerTest = RestSession()
    timerTest.start(key: "test", label: "Timer test", kind: .test, seconds: 30, allowanceSeconds: 0, at: t0)
    let testSummary = timerTest.finishSummary(at: at(200))
    #expect(testSummary.overtime == 0)
    #expect(testSummary.startedAt == nil)
}

@Test func restoreSessionTimerPreservesRecentStartAndBankedAndRejectsAbandoned() {
    var s = RestSession()
    s.restore(startedAt: t0, banked: 120, at: at(1800))
    #expect(s.sessionStartedAt == t0)
    #expect(s.banked == 120)
    #expect(s.current == nil)

    // Does not move startedAt forward or lower banked, and nil/negative/NaN inputs are safe.
    s.restore(startedAt: at(300), banked: 40, at: at(1900))
    #expect(s.sessionStartedAt == t0)
    #expect(s.banked == 120)
    s.restore(startedAt: nil, banked: nil, at: at(1900))
    s.restore(startedAt: nil, banked: -10, at: at(1900))
    s.restore(startedAt: nil, banked: .nan, at: at(1900))
    #expect(s.sessionStartedAt == t0)
    #expect(s.banked == 120)

    // Does not overwrite banked while an active rest is running, but still keeps an earlier startedAt.
    var active = RestSession()
    active.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150, at: at(600))
    active.restore(startedAt: t0, banked: 90, at: at(610))
    #expect(active.sessionStartedAt == t0)
    #expect(active.banked == 0)
    #expect(active.current?.key == "set:a:0")

    // Abandoned saved timer (>12h old) is rejected and not restored into an empty session.
    var nextDay = RestSession()
    nextDay.restore(startedAt: t0, banked: 95, at: at(24 * 3600))
    #expect(nextDay == RestSession())

    // reset() clears active rest, banked overtime, and sessionStartedAt (e.g. after a PWA finish pull).
    active.reset()
    #expect(active == RestSession())
}

@Test func resetKeepingStartedAtClearsOldSessionWhilePreservingNewWatchStartAndRest() {
    let workout = Workout(exercises: [
        .init(id: "t1", name: "Row", groups: ["Back"], restSeconds: 150, sets: [
            .init(weight: "135 lb", reps: 8),
            .init(weight: "135 lb", reps: 8),
            .init(weight: "135 lb", reps: 8),
        ]),
    ])
    let allowance = SetAllowance.default.seconds(forReps: 8) // 42s

    // Workout 1 started at t0 (15:00Z), banked 40s overtime, and left a running rest from +232s.
    var rest = RestSession()
    rest.start(key: "set:t1:0", label: "Row", kind: .working, seconds: 150,
               allowanceSeconds: allowance, at: t0)
    rest.start(key: "set:t1:1", label: "Row", kind: .working, seconds: 150,
               allowanceSeconds: allowance, previousAllowance: allowance, at: at(232))
    #expect(rest.sessionStartedAt == t0)
    #expect(rest.banked == 40)

    // Workout 1 was finished in the PWA at +3600s (16:00Z), then Watch logs Set 1 of Workout 2 at +10800s (18:00Z)
    // before the phone pulls. Applying that Watch event keeps the old 15:00Z start and adds stale overtime.
    var phone = PhoneState(workout: workout, rest: rest)
    let watchSetAt = at(3 * 3600)
    phone.apply(WatchEvent(at: watchSetAt, kind: .log, exercise: "t1", set: 0, reps: 8))
    #expect(phone.rest.sessionStartedAt == t0)
    #expect(phone.rest.banked > 40)
    #expect(phone.rest.current?.startedAt == watchSetAt)

    // Cloud pull detects the new session and calls reset(keepingStartedAt: 18:00Z).
    phone.rest.reset(keepingStartedAt: watchSetAt)
    #expect(phone.rest.sessionStartedAt == watchSetAt)
    #expect(phone.rest.hasOpenSession)
    #expect(phone.rest.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    #expect(phone.rest.banked == 0)
    #expect(phone.rest.current?.key == "set:t1:0")
    #expect(phone.rest.current?.startedAt == watchSetAt)
    #expect(phone.rest.current?.endsAt == watchSetAt.addingTimeInterval(150))

    // Undoing the Watch set after reset cannot resurrect Workout 1's old start or banked overtime.
    var afterUndo = phone.rest
    afterUndo.undoStart(key: "set:t1:0")
    #expect(afterUndo.current == nil)
    #expect(afterUndo.banked == 0)
    #expect(afterUndo.sessionStartedAt == watchSetAt)

    // Finishing Workout 2 at 18:30Z after stopping the rest records 18:00Z start and 0s overage,
    // and closes the session for Live Activity relevance.
    phone.rest.stop(at: watchSetAt.addingTimeInterval(100))
    let summary = phone.rest.finishSummary(at: watchSetAt.addingTimeInterval(1800))
    #expect(summary.startedAt == watchSetAt)
    #expect(summary.overtime == 0)
    #expect(!phone.rest.hasOpenSession)
    #expect(phone.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // If the running rest started BEFORE keepingStartedAt (stale rest from Workout 1), it is dropped.
    var staleRest = RestSession()
    staleRest.start(key: "set:t1:0", label: "Row", kind: .working, seconds: 150, at: t0)
    staleRest.reset(keepingStartedAt: watchSetAt)
    #expect(staleRest.sessionStartedAt == watchSetAt)
    #expect(staleRest.banked == 0)
    #expect(staleRest.current == nil)
}
