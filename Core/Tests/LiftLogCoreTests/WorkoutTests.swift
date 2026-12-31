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
    // Set 0 logged with 9 reps while set 1 is prefilled at 8 -> previous-set proxy is 9 reps (10 + 4*9 = 46s)
    s.apply(log("a", set: 0, reps: 9))
    #expect(s.workout.exercises[0].sets.map(\.logged) == [true, false, false])
    #expect(s.workout.exercises[0].sets[0].reps == 9)
    #expect(s.workout.current == "a")
    #expect(s.rest.current?.key == "set:a:0")
    #expect(s.rest.current?.endsAt == at(150))
    #expect(s.rest.current?.allowanceSeconds == 46)
    #expect(s.rest.current?.allowanceReps == 9)
    // Logging b with 6R + 5L = 11 actual reps (while set 1 of b is prefilled 8R + 9L = 17):
    // Banks a's rest using actual logged reps (10 + 4*11 = 54s -> at t = 254, 150 + 54 + 50 -> 50s banked),
    // and starts b's rest with previous-set proxy = 11 reps (54s, NOT 78s from unedited next row).
    s.apply(log("b", reps: 6, repsL: 5, at: at(254)))
    #expect(s.workout.exercises[1].sets[0].reps == 6)
    #expect(s.workout.exercises[1].sets[0].repsL == 5)
    #expect(s.rest.current?.endsAt == at(374))
    #expect(s.rest.current?.allowanceSeconds == 54)
    #expect(s.rest.current?.allowanceReps == 11)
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
    #expect(s.rest.current?.key == "set:a:0") // the rest before it, allowance and overtime intact
    // Set 0 was logged with 7 reps (default in log() helper) -> 10 + 4*7 = 38s allowance (target 150 + 38 = 188)
    #expect(s.rest.current?.allowanceSeconds == 38)
    #expect(s.rest.totalOvertime(at: at(188)) == 0)
    #expect(s.rest.totalOvertime(at: at(208)) == 20)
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

@Test func finalWorkingSetStopsRestAndUndoRestoresPreviousRest() {
    var s = sample()
    s.apply(log("a", set: 0, at: t0))
    #expect(s.rest.current?.key == "set:a:0")
    s.apply(log("a", set: 1, at: at(100)))
    #expect(s.rest.current?.key == "set:a:1")
    // Final set (index 2 of 3) logged with 7 reps (allowance = 10 + 4*7 = 38s) at 100 + 150 + 38 + 25 = 313s -> 25s overtime
    let finalEvent = log("a", set: 2, reps: 7, at: at(313))
    s.apply(finalEvent)
    #expect(s.workout.exercises[0].loggedCount == 3)
    #expect(s.rest.current == nil)
    #expect(s.rest.banked == 25)
    #expect(s.rest.totalOvertime(at: at(600)) == 25) // no overtime accrues between exercises
    // Undoing the final set restores set 1's rest
    s.apply(WatchEvent(at: at(318), kind: .undo, exercise: "a", set: 2, undoes: finalEvent.id))
    #expect(s.workout.exercises[0].loggedCount == 2)
    #expect(s.rest.current?.key == "set:a:1")
    #expect(s.rest.banked == 0)
}

@Test func watchWarmupSequenceStartsWarmupTimersClaimsBodyPartAndWritesNoWorkingSets() {
    let firstPlan: [Workout.WarmupStep] = [
        .init(label: "10 reps @ 25%", seconds: 30),
        .init(label: "5 reps @ 50%", seconds: 60),
        .init(label: "3 reps @ 75%", seconds: 60),
    ]
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "50 lb", reps: 8) }
    var s = PhoneState(workout: Workout(category: "Back", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, bodyPart: "Back", warmups: firstPlan),
        .init(id: "a2", name: "Pulldown", groups: ["Back"], restSeconds: 150, sets: rows, bodyPart: "Back", warmups: firstPlan),
        .init(id: "b", name: "Curl", groups: ["Back"], restSeconds: 120, sets: rows, bodyPart: "Biceps", warmups: firstPlan),
    ]))

    s.apply(WatchEvent(at: t0, kind: .warmup, exercise: "a", set: 0))
    #expect(s.workout.exercises[0].warmups.map(\.done) == [true, false, false])
    #expect(s.workout.exercises[0].loggedCount == 0)
    #expect(s.rest.current?.key == "warmup:a:0")
    #expect(s.rest.current?.kind == .warmup)
    #expect(s.rest.current?.endsAt == at(30))
    // Warm-up 1 ("10 reps @ 25%") -> 10 + 4*10 = 50s allowance; enters amber allowance at 30s and red overtime at 80s
    #expect(s.rest.current?.allowanceSeconds == 50)
    #expect(s.rest.current?.allowanceReps == 10)
    #expect(s.rest.current?.phase(at: at(35)) == .allowance)
    #expect(s.rest.current?.phase(at: at(80)) == .overtime)
    #expect(s.rest.totalOvertime(at: at(100)) == 0) // warm-up overtime never counts toward session total
    // Same body-part sibling switches to 1x 60s warm-up (5 reps); different body part keeps 3
    #expect(s.workout.exercises[1].warmups.map(\.seconds) == [60])
    #expect(s.workout.exercises[1].warmups.map(\.effectiveReps) == [5])
    #expect(s.workout.exercises[2].warmups.map(\.seconds) == [30, 60, 60])

    s.apply(WatchEvent(at: at(45), kind: .warmup, exercise: "a", set: 1))
    #expect(s.rest.current?.key == "warmup:a:1")
    #expect(s.rest.current?.endsAt == at(105))
    #expect(s.rest.current?.allowanceSeconds == 30) // 5 reps -> 10 + 4*5 = 30s
    #expect(s.rest.banked == 0) // warm-up overtime never banks

    // Undo warm-up 2 restores warm-up 1's rest
    s.apply(WatchEvent(at: at(50), kind: .undoWarmup, exercise: "a", set: 1))
    #expect(s.workout.exercises[0].warmups.map(\.done) == [true, false, false])
    #expect(s.rest.current?.key == "warmup:a:0")
    #expect(s.rest.current?.allowanceSeconds == 50)

    // Re-complete warm-ups 2 and 3, then log Set 1
    s.apply(WatchEvent(at: at(55), kind: .warmup, exercise: "a", set: 1))
    s.apply(WatchEvent(at: at(120), kind: .warmup, exercise: "a", set: 2))
    #expect(s.workout.exercises[0].nextWarmupIndex == nil)
    #expect(s.workout.exercises[0].loggedCount == 0)
    #expect(s.rest.current?.endsAt == at(180))
    #expect(s.rest.current?.allowanceSeconds == 22) // 3 reps -> 10 + 4*3 = 22s

    // Set 1 logged with 10 reps while Set 2 is prefilled at 8 -> previous-set proxy = 10 reps (50s)
    s.apply(log("a", set: 0, reps: 10, at: at(200)))
    #expect(s.workout.exercises[0].loggedCount == 1)
    #expect(s.rest.current?.kind == .working)
    #expect(s.rest.current?.endsAt == at(350))
    #expect(s.rest.current?.allowanceSeconds == 50)
    #expect(s.rest.current?.allowanceReps == 10)
    #expect(s.rest.banked == 0)

    // Unilateral exercise warm-up sums both sides (10R + 10L = 20 -> 10 + 4*20 = 90s)
    let sidedRows = (0..<2).map { _ in Workout.SetRow(weight: "15 lb", reps: 8, repsL: 8) }
    var sided = PhoneState(workout: Workout(exercises: [
        .init(id: "u", name: "Single-arm row", groups: ["Back"], restSeconds: 120, sets: sidedRows, warmups: firstPlan),
    ]))
    sided.apply(WatchEvent(at: t0, kind: .warmup, exercise: "u", set: 0))
    #expect(sided.rest.current?.allowanceSeconds == 90)
    #expect(sided.rest.current?.allowanceReps == 20)
}

@Test func legacyExercisePayloadWithoutWarmupsDecodesCleanly() throws {
    let raw = #"{"id":"a","name":"Row","groups":["Back"],"restSeconds":150,"sets":[{"weight":"50 lb","reps":8,"logged":false}]}"#
    let decoded = try JSONDecoder().decode(Workout.Exercise.self, from: Data(raw.utf8))
    #expect(decoded.warmups.isEmpty)
    #expect(decoded.bodyPart == nil)
    #expect(decoded.nextWarmupIndex == nil)
}

@Test func watchSessionStartTracksFirstWarmupOrFallbackWorkingSetAndSurvivesReconnect() throws {
    let firstPlan: [Workout.WarmupStep] = [
        .init(label: "10 reps @ 25%", seconds: 30),
        .init(label: "5 reps @ 50%", seconds: 60),
    ]
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "50 lb", reps: 8) }
    var withWarmup = PhoneState(workout: Workout(category: "Back", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, bodyPart: "Back", warmups: firstPlan),
        .init(id: "b", name: "Curl", groups: ["Back"], restSeconds: 120, sets: rows, bodyPart: "Biceps", warmups: firstPlan),
    ]))

    // First warm-up logged at t0 starts the session clock; later warm-up and working sets keep t0.
    // Set b:0 logged at 120 + 150 (rest) + 58 (10 + 4*12 allowance) + 50 (overtime) = 378s -> 50s banked.
    withWarmup.apply(WatchEvent(at: t0, kind: .warmup, exercise: "a", set: 0))
    withWarmup.apply(WatchEvent(at: at(40), kind: .warmup, exercise: "a", set: 1))
    withWarmup.apply(log("a", set: 0, reps: 10, at: at(120)))
    withWarmup.apply(log("b", set: 0, reps: 12, at: at(378))) // 50s overtime banked after 58s allowance
    #expect(withWarmup.rest.sessionStartedAt == t0)
    #expect(withWarmup.rest.banked == 50)

    // Watch/Phone relaunch & WatchConnectivity round-trip restores exact timestamp.
    // Set b rest: 378 + 120 (rest) + 58 (12-rep proxy allowance) = 556s -> at 576s, 50 + 20 = 70s total overtime.
    let encoded = try #require(WatchMessage.encode(fitting: withWarmup))
    let restored = try #require(WatchMessage.decode(PhoneState.self, from: encoded))
    #expect(restored.rest.sessionStartedAt == t0)
    #expect(restored.rest.sessionElapsed(at: at(2530)) == 2530)
    #expect(clockText(restored.rest.sessionElapsed(at: at(2530)) ?? 0) == "42:10")
    #expect(restored.rest.totalOvertime(at: at(576)) == 70)

    // Fallback when no warm-up was logged: starts at first logged working set.
    var noWarmup = sample()
    noWarmup.apply(log("a", set: 0, reps: 8, at: at(200)))
    noWarmup.apply(log("a", set: 1, reps: 8, at: at(360)))
    #expect(noWarmup.rest.sessionStartedAt == at(200))
    #expect(noWarmup.rest.sessionElapsed(at: at(500)) == 300)

    // Late-delivered earlier Watch warm-up does not replace a newer phone rest, but preserves the earlier session start.
    var lateArrival = PhoneState(workout: Workout(category: "Back", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, bodyPart: "Back", warmups: firstPlan),
    ]))
    lateArrival.rest.start(key: "set:a:0", label: "Row", kind: .working, seconds: 150, at: at(100))
    lateArrival.apply(WatchEvent(at: at(10), kind: .warmup, exercise: "a", set: 0))
    #expect(lateArrival.rest.current?.key == "set:a:0")
    #expect(lateArrival.rest.sessionStartedAt == at(10))
}
