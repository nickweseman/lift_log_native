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

@Test func warmupsAndTestsNeverCount() {
    for kind in [RestKind.warmup, .test] {
        var s = resting(30, kind: kind)
        #expect(s.current!.overtime(at: at(100)) == 70)
        #expect(s.totalOvertime(at: at(100)) == 0)
        s.stop(at: at(100))
        #expect(s.banked == 0)
    }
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
    var s = resting()
    #expect(s.nextMark(after: at(5)) == at(120))
    #expect(s.nextMark(after: at(120)) == at(180))
    #expect(s.nextMark(after: at(200)) == at(240))
    s.togglePause(at: at(200))
    #expect(s.nextMark(after: at(200)) == nil)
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

@Test func watchTimerIntervalCoversCountdownOvertimeAndEdgeCases() {
    var s = resting(150)
    let timer = s.current!
    let countdown = timer.watchTimerInterval(isOver: false)
    #expect(countdown.lowerBound == t0)
    #expect(countdown.upperBound == at(150))

    let overtime = timer.watchTimerInterval(isOver: true)
    #expect(overtime.lowerBound == at(150))
    #expect(overtime.upperBound == at(150 + RestSession.abandonedAfter))
    // Countdown and overtime ranges meet at endsAt with zero gap so dual-interval Smart Stack
    // views transition cleanly from countdown to system-driven overtime without waking the app.
    #expect(countdown.upperBound == overtime.lowerBound)

    // Extend from overtime resets countdown bounds cleanly to the new endsAt
    s.extend(at: at(200))
    let extended = s.current!
    #expect(extended.watchTimerInterval(isOver: false) == t0...at(230))
    #expect(extended.watchTimerInterval(isOver: true) == at(230)...at(230 + RestSession.abandonedAfter))
    #expect(extended.watchTimerInterval(isOver: false).upperBound == extended.watchTimerInterval(isOver: true).lowerBound)

    // Shortening to zero clamps cleanly without producing an invalid range
    var short = resting(20)
    short.shorten(at: at(5))
    let clamped = short.current!
    #expect(clamped.watchTimerInterval(isOver: false) == t0...at(5))
    #expect(clamped.watchTimerInterval(isOver: true) == at(5)...at(5 + RestSession.abandonedAfter))
    #expect(clamped.watchTimerInterval(isOver: false).upperBound == clamped.watchTimerInterval(isOver: true).lowerBound)

    // Defensive guard when startedAt > endsAt (synthetic/skewed input): lowerBound never exceeds upperBound
    let skewed = RestTimer(key: "k", label: "Row", kind: .working, startedAt: at(100), endsAt: at(60))
    #expect(skewed.watchTimerInterval(isOver: false) == at(60)...at(60))
    #expect(skewed.watchTimerInterval(isOver: true) == at(60)...at(60 + RestSession.abandonedAfter))
    #expect(skewed.watchTimerInterval(isOver: false).upperBound == skewed.watchTimerInterval(isOver: true).lowerBound)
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

    // Second warm-up and working sets do not reset sessionStartedAt.
    s.start(key: "warmup:a:1", label: "Row", kind: .warmup, seconds: 60, at: at(45))
    #expect(s.sessionStartedAt == t0)
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 120, at: at(120))
    #expect(s.sessionStartedAt == t0)
    #expect(s.sessionElapsed(at: at(270)) == 270)
    #expect(s.totalOvertime(at: at(270)) == 30)

    // Pausing rest freezes rest/overtime, while session elapsed keeps counting.
    s.togglePause(at: at(270))
    #expect(s.totalOvertime(at: at(330)) == 30)
    #expect(s.sessionElapsed(at: at(330)) == 330)
    s.togglePause(at: at(330))

    // Extending (+30s) erases current overtime, while session elapsed keeps counting.
    s.extend(at: at(340))
    #expect(s.totalOvertime(at: at(340)) == 0)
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
    s.start(key: "set:a:0", label: "Row", kind: .working, seconds: 120, at: at(120))
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(300)) // 60s banked

    let data = try JSONEncoder().encode(s)
    let relaunched = try JSONDecoder().decode(RestSession.self, from: data)
    #expect(relaunched == s)
    #expect(relaunched.sessionStartedAt == t0)
    // 42m10s later (2530s), elapsed is derived from the stored timestamp.
    #expect(relaunched.sessionElapsed(at: at(2530)) == 2530)
    #expect(clockText(relaunched.sessionElapsed(at: at(2530)) ?? 0) == "42:10")
    #expect(relaunched.banked == 60)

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
    idle.dropIfAbandoned(at: at(12 * 3600))
    #expect(idle.sessionStartedAt == t0)
    idle.dropIfAbandoned(at: at(12 * 3600 + 1))
    #expect(idle == RestSession())
}
