import Foundation
import Testing
@testable import LiftLogCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func sample(current: String? = "a") -> PhoneState {
    PhoneState(workout: Workout(current: current, exercises: [
        .init(id: "a", name: "Row", groups: [], restSeconds: 150, sets: [.init(weight: "50 lb", reps: 8), .init(weight: "50 lb", reps: 7)]),
        .init(id: "b", name: "Cable side", groups: [], restSeconds: 120, sets: [.init(weight: "", reps: 8, repsL: 9)]),
    ]))
}

@Test func quickLogUsesPlannedRepsAndRestartsTheRest() throws {
    var s = sample()
    let quick = QuickLog()
    #expect(quick.next(in: s.workout)?.title == "Set 1 · 50 lb")
    s.apply(try #require(quick.event(exercise: "a", set: 0, in: s.workout, at: t0)))
    #expect(s.workout.exercises[0].sets[0] == .init(weight: "50 lb", reps: 8, logged: true))
    #expect(s.rest.current?.endsAt == t0.addingTimeInterval(150))
    #expect(quick.next(in: s.workout)?.reps == 7)
}

@Test func repsAdjustOnlyTheNextSet() throws {
    var s = sample(), quick = QuickLog()
    quick.adjust(by: 1, in: s.workout)
    quick.adjust(by: 1, in: s.workout)
    #expect(quick.next(in: s.workout)?.reps == 10)
    s.apply(try #require(quick.event(in: s.workout, at: t0)))
    #expect(s.workout.exercises[0].sets[0].reps == 10)
    #expect(quick.next(in: s.workout)?.reps == 7)
    for _ in 0..<20 { quick.adjust(by: -1, in: s.workout) }
    #expect(quick.next(in: s.workout)?.reps == 1)
    var sided = QuickLog()
    sided.adjust(by: -1, in: sample(current: "b").workout)
    #expect(sided.next(in: sample(current: "b").workout)?.repsText == "7/8")
}

@Test func anEditIsForgottenOnceItsSetIsLogged() throws {
    let before = sample()
    var after = before, quick = QuickLog()
    quick.adjust(by: 2, in: before.workout)
    let early = quick.forgetOldEdit(in: before.workout)
    #expect(!early)
    after.apply(try #require(quick.event(in: before.workout, at: t0)))
    let forgotten = quick.forgetOldEdit(in: after.workout)
    #expect(forgotten)
    #expect(quick.next(in: before.workout)?.reps == 8) // the same set in the next workout: planned reps again
}

@Test func aRepeatedOrLateTapLogsNothing() throws {
    var s = sample()
    let quick = QuickLog()
    s.apply(try #require(quick.event(exercise: "a", set: 0, in: s.workout, at: t0)))
    #expect(quick.event(exercise: "a", set: 0, in: s.workout, at: t0) == nil)
    #expect(quick.event(exercise: "b", set: 0, in: s.workout, at: t0) == nil)
    #expect(QuickLog().event(in: sample(current: nil).workout, at: t0) == nil)
}

@Test func shortcutMayGiveTheReps() {
    #expect(QuickLog().event(reps: 12, in: sample().workout, at: t0)?.reps == 12)
}
