import Foundation
import Testing
@testable import LiftLogCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
private let first = UUID(), second = UUID()

private func opened() -> SessionLog {
    var log = SessionLog()
    log.logged("warmup:a:0", id: first, at: t0)
    return log
}

/// Plays the part of the Watch: carries out each step and lists what reached Health.
private struct Watch {
    var tracker = WorkoutTracker()
    var saved: [Date] = []
    var starts = 0, discards = 0

    mutating func see(_ log: SessionLog, now: Date) {
        switch tracker.step(log, now: now) {
        case let .start(id, _): tracker.started(id); starts += 1
        case let .save(end): tracker.ending(); saved.append(end); tracker.close()
        case .discard: tracker.ending(); discards += 1; tracker.close()
        case nil: break
        }
    }

    /// What would happen next, without doing it.
    func next(_ log: SessionLog, now: Date) -> WorkoutTracker.Step? {
        var copy = tracker
        return copy.step(log, now: now)
    }

    mutating func relaunch(recovered: Bool) throws {
        tracker = try JSONDecoder().decode(WorkoutTracker.self, from: JSONEncoder().encode(tracker))
        tracker.relaunched(recovered: recovered)
    }
}

private func sample() -> PhoneState {
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "50 lb", reps: 8) }
    return PhoneState(workout: Workout(exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: [.init(label: "10", seconds: 30)]),
    ]))
}

@Test func sessionOpensAtFirstWarmupAndFinishesOnce() {
    var log = opened()
    log.logged("set:a:0", id: second, at: at(100))
    #expect(log.open?.id == first)
    #expect(log.open?.startedAt == t0)
    log.finish(at: at(3000))
    let once = log
    log.finish(at: at(3005))
    #expect(log == once)
    #expect(log.ended.map(\.id) == [first])
    // A set tapped before finishing but delivered after it opens nothing; a later one is a new session.
    log.logged("set:a:1", id: second, at: at(2990))
    #expect(log.open == nil)
    log.logged("set:a:1", id: second, at: at(5000))
    #expect(log.open?.id == second)
}

@Test func onlyUndoingEverythingCancelsTheSession() {
    var log = opened()
    log.logged("set:a:0", id: second, at: at(60))
    log.undone("set:a:0", at: at(70))
    #expect(log.open?.id == first)
    log.undone("set:b:9", at: at(75)) // not from this session
    #expect(log.open != nil)
    log.undone("warmup:a:0", at: at(80))
    #expect(log.open == nil)
    #expect(log.ended.first?.cancelled == true)
}

@Test func forgottenSessionEndsAtItsLastSet() {
    var log = opened()
    log.logged("set:a:0", id: second, at: at(600))
    var watch = Watch()
    watch.see(log, now: at(600))
    watch.see(log, now: at(600 + SessionLog.abandonedAfter + 1))
    #expect(watch.saved == [at(600)])
    log.finish(at: at(20 * 3600)) // finished the next morning
    #expect(log.ended.first?.at == at(600))
    watch.see(log, now: at(20 * 3600))
    #expect(watch.saved.count == 1)
}

@Test func oneHealthWorkoutAcrossRepeatsAndDoubleFinish() {
    var log = opened()
    var watch = Watch()
    for i in 0..<5 { watch.see(log, now: at(Double(i))) }
    log.logged("set:a:0", id: second, at: at(100))
    watch.see(log, now: at(100))
    #expect(watch.starts == 1)
    let beforeFinish = log
    log.finish(at: at(3000))
    log.finish(at: at(3001))
    watch.see(log, now: at(3002))
    watch.see(log, now: at(3003))
    watch.see(beforeFinish, now: at(3004)) // an old message
    #expect(watch.starts == 1)
    #expect(watch.saved == [at(3000)])
}

@Test func relaunchMidSessionReconnectsOrReplacesTheLostWorkout() throws {
    var log = opened()
    var reconnected = Watch()
    reconnected.see(log, now: t0)
    try reconnected.relaunch(recovered: true)
    reconnected.see(log, now: at(50))
    #expect(reconnected.starts == 1)

    var lost = Watch()
    lost.see(log, now: t0)
    try lost.relaunch(recovered: false)
    #expect(lost.next(log, now: at(50)) == .start(id: first, at: t0)) // still from the first warm-up
    lost.see(log, now: at(50))

    log.finish(at: at(900))
    reconnected.see(log, now: at(901))
    lost.see(log, now: at(901))
    #expect(reconnected.saved.count == 1)
    #expect(lost.saved.count == 1)
}

@Test func relaunchWhileSavingNeverSavesTwice() throws {
    var log = opened()
    var watch = Watch()
    watch.see(log, now: t0)
    log.finish(at: at(900))
    #expect(watch.next(log, now: at(901)) == .save(at: at(900)))
    watch.tracker.ending()
    #expect(watch.next(log, now: at(902)) == nil) // already being saved
    var interrupted = watch
    try watch.relaunch(recovered: false)
    #expect(watch.next(log, now: at(903)) == nil)
    try interrupted.relaunch(recovered: true) // the session is still there, so saving goes on
    #expect(interrupted.next(log, now: at(903)) == .save(at: at(900)))
}

@Test func undoDiscardsAndLoggingAgainStartsAfresh() {
    var log = opened()
    var watch = Watch()
    watch.see(log, now: t0)
    log.undone("warmup:a:0", at: at(5))
    watch.see(log, now: at(5))
    watch.see(log, now: at(6))
    #expect(watch.discards == 1)
    #expect(watch.saved.isEmpty)
    log.logged("warmup:a:0", id: second, at: at(9))
    watch.see(log, now: at(9))
    log.finish(at: at(900))
    watch.see(log, now: at(900))
    #expect(watch.starts == 2)
    #expect(watch.saved == [at(900)])
}

@Test func workoutEndedByAnotherAppIsNotStartedAgain() {
    var log = opened()
    var watch = Watch()
    watch.see(log, now: t0)
    watch.tracker.close()
    log.logged("set:a:0", id: second, at: at(60))
    watch.see(log, now: at(60))
    #expect(watch.starts == 1)
}

@Test func startThatFailedMayBeTriedAgain() {
    var watch = Watch()
    watch.see(opened(), now: t0)
    watch.tracker.startFailed()
    watch.see(opened(), now: at(10))
    #expect(watch.starts == 2)
}

@Test func phoneAndWatchAgreeOnTheSession() throws {
    let tap = WatchEvent(at: t0, kind: .warmup, exercise: "a", set: 0)
    let phone = sample().applying([tap])
    var watchSide = sample().applying([tap])
    #expect(phone.sessions?.open?.id == tap.id)
    #expect(watchSide.sessions == phone.sessions)

    // Both opened it at the same moment: the phone's id is adopted without a second workout.
    var watch = Watch()
    watch.see(try #require(watchSide.sessions), now: t0)
    var fromPhone = SessionLog()
    fromPhone.logged("set:a:0", id: second, at: at(-1))
    watchSide = sample()
    watchSide.sessions = fromPhone
    watchSide.apply(tap)
    watch.see(try #require(watchSide.sessions), now: at(1))
    #expect(watch.starts == 1)
    #expect(watch.tracker.running?.id == second)
    fromPhone.finish(at: at(600))
    watch.see(fromPhone, now: at(600))
    #expect(watch.saved == [at(600)])

    // Undo of the only tap; picking an exercise is not logging.
    var undone = phone
    undone.apply(WatchEvent(at: at(4), kind: .undoWarmup, exercise: "a", set: 0))
    #expect(undone.sessions?.ended.first?.cancelled == true)
    #expect(sample().applying([WatchEvent(at: t0, kind: .pick, exercise: "a")]).sessions?.open == nil)
}

@Test func pausingTheRestLeavesTheSessionOpen() {
    var state = sample().applying([WatchEvent(at: t0, kind: .log, exercise: "a", set: 0)])
    let before = state.sessions
    state.rest.togglePause(at: at(10))
    #expect(state.sessions == before)
    // Resumed with the Watch's own button
    state.apply(WatchEvent(at: at(20), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: false))
    #expect(state.rest.current?.pausedAt == nil)
    #expect(state.sessions == before)
}

@Test func sessionAndAllowanceReachTheWatch() throws {
    var state = sample()
    state.allowance = SetAllowance(setupSeconds: 20, perRepSeconds: 5)
    state.apply(WatchEvent(at: t0, kind: .warmup, exercise: "a", set: 0))
    let received = try #require(WatchMessage.decode(PhoneState.self, from: WatchMessage.encode(fitting: state)))
    #expect(received.sessions?.open != nil)
    #expect(received == state)
    #expect(received.rest.sessionStartedAt == received.sessions?.open?.startedAt)
}

@Test func stateSavedByAnOlderVersionStillLoads() throws {
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample())) as? [String: Any])
    object["sessions"] = nil
    let old = try JSONDecoder().decode(PhoneState.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.sessions == nil)
    #expect(old.workout == sample().workout)
}

@Test func heartRateShowsAPlaceholderUntilFreshDataArrives() {
    #expect(HeartRate.text(nil, at: t0) == "--")
    let reading = HeartRate(bpm: 127.6, at: t0)
    #expect(HeartRate.text(reading, at: at(5)) == "128")
    #expect(HeartRate.text(reading, at: at(31)) == "--")
    #expect(HeartRate.text(HeartRate(bpm: 0, at: t0), at: t0) == "--")
}

@Test func onlySetsAndWarmupsCountAsLogging() {
    #expect(SessionLog.isSet("set:a:0"))
    #expect(SessionLog.isSet("warmup:a:0"))
    #expect(!SessionLog.isSet("test"))
    #expect(!SessionLog.isSet("shortcut"))
}

@Test func sessionFinishedInTheWebAppIsNoticed() {
    var before = sample().workout
    before.session = "one"
    var after = before
    after.session = "two"
    #expect(!before.wasFinishedElsewhere(comparedTo: after)) // only warm-ups so far: a sync may replace the session
    before.exercises[0].sets[0].logged = true
    #expect(before.wasFinishedElsewhere(comparedTo: after))
    #expect(!before.wasFinishedElsewhere(comparedTo: before))
    after.session = "one"
    #expect(!before.wasFinishedElsewhere(comparedTo: after)) // unchecked, not finished
}
