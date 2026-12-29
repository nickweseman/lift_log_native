import Foundation
import Testing
@testable import LiftLogCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func sample() -> PhoneState {
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "50 lb", reps: 8) }
    let sided = (0..<3).map { _ in Workout.SetRow(weight: "10 lb", reps: 8, repsL: 9) }
    return PhoneState(workout: Workout(category: "Back", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows),
        .init(id: "b", name: "Cable side", groups: ["Shoulders & Legs"], restSeconds: 120, sets: sided),
    ]))
}

private func log(_ exercise: String, set: Int? = nil, reps: Int = 7, repsL: Int? = nil, at: Date = t0) -> WatchEvent {
    WatchEvent(at: at, kind: .log, exercise: exercise, set: set, reps: reps, repsL: repsL)
}

@Test func logFillsTheNextRowAndStartsItsRest() {
    var s = sample()
    s.apply(log("a", set: 0, reps: 9))
    #expect(s.workout.exercises[0].sets.map(\.logged) == [true, false, false])
    #expect(s.workout.exercises[0].sets[0].reps == 9)
    #expect(s.workout.current == "a")
    #expect(s.rest.current?.key == "set:a:0")
    #expect(s.rest.current?.endsAt == at(150))
    s.apply(log("b", reps: 6, repsL: 5, at: at(200)))
    #expect(s.workout.exercises[1].sets[0].reps == 6)
    #expect(s.workout.exercises[1].sets[0].repsL == 5)
    #expect(s.rest.current?.endsAt == at(320))
    #expect(s.rest.banked == 50)
}

@Test func theSameEventCountsOnce() {
    var s = sample()
    let event = log("a", set: 0)
    s.apply(event)
    s.apply(event)
    #expect(s.workout.exercises[0].loggedCount == 1)
}

@Test func aRowTakenMeanwhileGoesToTheNextOne() {
    var s = sample()
    s.apply(log("a", set: 0))
    s.apply(log("a", set: 0)) // the Watch had not heard about the first yet
    #expect(s.workout.exercises[0].sets.map(\.logged) == [true, true, false])
}

@Test func loggingPastTheLastRowAddsOne() {
    var s = sample()
    for i in 0..<4 { s.apply(log("a", reps: 5 + i, at: at(Double(i)))) }
    #expect(s.workout.exercises[0].sets.map(\.reps) == [5, 6, 7, 8])
    #expect(s.workout.exercises[0].sets[3].weight == "50 lb")
    #expect(s.workout.exercises[0].next.index == 4)
}

@Test func undoRemovesExactlyThatSet() {
    var s = sample()
    s.apply(log("a", at: t0))
    let second = log("a", at: at(160))
    s.apply(second)
    s.apply(WatchEvent(at: at(165), kind: .undo, exercise: "a", set: 1, undoes: second.id))
    #expect(s.workout.exercises[0].sets.map(\.logged) == [true, false, false])
    #expect(s.workout.logged.map(\.set) == [0])
    #expect(s.rest.current?.key == "set:a:0") // the rest before it, overtime and all
    #expect(s.rest.totalOvertime(at: at(170)) == 20)
    let before = s
    s.apply(WatchEvent(at: at(166), kind: .undo, exercise: "a", set: 1, undoes: second.id))
    #expect(s.workout == before.workout)
}

@Test func undoFollowsASetThatLandedOnAnotherRow() {
    var s = sample()
    s.apply(log("a", set: 0))
    let moved = log("a", set: 0)
    s.apply(moved) // lands on row 1
    s.apply(WatchEvent(at: at(5), kind: .undo, exercise: "a", set: 0, undoes: moved.id))
    #expect(s.workout.exercises[0].sets.map(\.logged) == [true, false, false])
}

@Test func aLateEventDoesNotReplaceANewerRest() {
    var s = sample()
    s.rest.start(key: "set:b:0", label: "Cable side", kind: .working, seconds: 120, at: at(60))
    s.apply(log("a", at: at(10)))
    #expect(s.workout.exercises[0].loggedCount == 1)
    #expect(s.rest.current?.key == "set:b:0")
}

@Test func unknownExerciseChangesNothing() {
    var s = sample()
    s.apply(log("gone"))
    #expect(s.workout == sample().workout)
    #expect(s.rest.current == nil)
}

@Test func watchShowsUnconfirmedTapsOnTopOfThePhonesState() {
    let phone = sample()
    let outbox = [WatchEvent(at: t0, kind: .pick, exercise: "b"), log("b"), log("b", at: at(1))]
    let shown = phone.applying(outbox)
    #expect(shown.workout.exercises[1].loggedCount == 2)
    // The phone handled all three before its answer arrived: nothing doubles.
    #expect(shown.applying(outbox) == shown)
}

@Test func journalKeepsEventsUntilThePageConfirms() throws {
    var journal = WatchJournal()
    let first = log("a"), second = log("a", at: at(1))
    let results = [first, first, second].map { journal.accept($0) }
    #expect(results == [true, false, true])
    var restored = try JSONDecoder().decode(WatchJournal.self, from: JSONEncoder().encode(journal))
    #expect(restored.pending == [first, second])
    restored.confirm([first.id])
    #expect(restored.pending == [second])
    let again = restored.accept(first)
    #expect(!again)
}

@Test func stateFitsInOneMessage() throws {
    var s = sample()
    let filler = s.workout.exercises[0]
    s.workout.exercises = (0..<900).map { var e = filler; e.id = "x\($0)"; return e }
    let data = try #require(WatchMessage.encode(fitting: s))
    #expect(data.count <= WatchMessage.maxBytes)
    let back = try #require(WatchMessage.decode(PhoneState.self, from: data))
    #expect(back.workout.exercises.first?.id == "x0")
}

@Test func appGroupNameFollowsTheSignedBundleID() {
    for id in ["com.nickweseman.liftlog.TEAM123.watchkitapp", "com.nickweseman.liftlog.TEAM123.watchkitapp.widget"] {
        #expect(ComplicationState.appGroup(bundleID: id) == "group.com.nickweseman.liftlog.TEAM123")
    }
}
