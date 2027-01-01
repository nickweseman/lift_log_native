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

private func log(_ exercise: String, set: Int? = nil, side: Side? = nil, reps: Int = 7, repsL: Int? = nil, at: Date = t0) -> WatchEvent {
    WatchEvent(at: at, kind: .log, exercise: exercise, set: set, side: side, reps: reps, repsL: repsL)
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
    // Logging R side of sided exercise b with 6 reps (while L is prefilled at 9):
    // Banks a's rest using actual logged 6 reps (10 + 4*6 = 34s -> at t = 234, 150 + 34 + 50 -> 50s banked),
    // and starts R->L rest with L's prefilled 9 reps allowance (10 + 4*9 = 46s).
    s.apply(log("b", side: .right, reps: 6, at: at(234)))
    #expect(s.workout.exercises[1].sets[0].reps == 6)
    #expect(s.workout.exercises[1].sets[0].isRDone)
    #expect(!s.workout.exercises[1].sets[0].isLDone)
    #expect(!s.workout.exercises[1].sets[0].logged)
    #expect(s.rest.current?.key == "set:b:0:R")
    #expect(s.rest.current?.endsAt == at(354))
    #expect(s.rest.current?.allowanceSeconds == 46)
    #expect(s.rest.current?.allowanceReps == 9)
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
    let outbox = [
        WatchEvent(at: t0, kind: .pick, exercise: "b"),
        log("b", side: .right),
        log("b", side: .left, at: at(1)),
        log("b", side: .right, at: at(2)),
        log("b", side: .left, at: at(3)),
    ]
    let shown = phone.applying(outbox)
    #expect(shown.workout.exercises[1].loggedCount == 2)
    // The phone handled all taps before its answer arrived: nothing doubles.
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
    #expect(s.rest.totalOvertime(at: at(100)) == 20) // warm-up overtime counts toward session total
    // Same body-part sibling switches to 1x 60s warm-up (5 reps); different body part keeps 3
    #expect(s.workout.exercises[1].warmups.map(\.seconds) == [60])
    #expect(s.workout.exercises[1].warmups.map(\.effectiveReps) == [5])
    #expect(s.workout.exercises[2].warmups.map(\.seconds) == [30, 60, 60])

    s.apply(WatchEvent(at: at(45), kind: .warmup, exercise: "a", set: 1))
    #expect(s.rest.current?.key == "warmup:a:1")
    #expect(s.rest.current?.endsAt == at(105))
    #expect(s.rest.current?.allowanceSeconds == 30) // 5 reps -> 10 + 4*5 = 30s
    #expect(s.rest.banked == 0) // within allowance (45 < 80)

    // Undo warm-up 2 restores warm-up 1's rest
    s.apply(WatchEvent(at: at(50), kind: .undoWarmup, exercise: "a", set: 1))
    #expect(s.workout.exercises[0].warmups.map(\.done) == [true, false, false])
    #expect(s.rest.current?.key == "warmup:a:0")
    #expect(s.rest.current?.allowanceSeconds == 50)

    // Re-complete warm-ups 2 and 3, then log Set 1:
    // Warm-up 3 (3 reps) is the LAST warm-up before Set 1 -> uses Set 1's pre-populated 8 reps (42s), NOT 3 reps (22s)!
    s.apply(WatchEvent(at: at(55), kind: .warmup, exercise: "a", set: 1))
    s.apply(WatchEvent(at: at(120), kind: .warmup, exercise: "a", set: 2))
    #expect(s.workout.exercises[0].nextWarmupIndex == nil)
    #expect(s.workout.exercises[0].loggedCount == 0)
    #expect(s.rest.current?.endsAt == at(180))
    #expect(s.rest.current?.allowanceSeconds == 42) // A1: Set 1 default 8 reps -> 10 + 4*8 = 42s
    #expect(s.rest.current?.allowanceReps == 8)

    // Set 1 logged with 10 reps at t=200 (within 60s rest + 50s actual allowance = 230s) -> 0s banked;
    // Set 1 -> Set 2 uses previous-set proxy = 10 reps (50s).
    s.apply(log("a", set: 0, reps: 10, at: at(200)))
    #expect(s.workout.exercises[0].loggedCount == 1)
    #expect(s.rest.current?.kind == .working)
    #expect(s.rest.current?.endsAt == at(350))
    #expect(s.rest.current?.allowanceSeconds == 50)
    #expect(s.rest.current?.allowanceReps == 10)
    #expect(s.rest.banked == 0)

    // Unilateral exercise warm-up 1 R uses single-side reps (10 reps -> 10 + 4*10 = 50s), NOT 20 reps
    let sidedRows = (0..<2).map { _ in Workout.SetRow(weight: "15 lb", reps: 8, repsL: 8) }
    var sided = PhoneState(workout: Workout(exercises: [
        .init(id: "u", name: "Single-arm row", groups: ["Back"], restSeconds: 120, sets: sidedRows, warmups: firstPlan, restSidesSeconds: 45),
    ]))
    sided.apply(WatchEvent(at: t0, kind: .warmup, exercise: "u", set: 0, side: .right))
    #expect(sided.rest.current?.key == "warmup:u:0:R")
    #expect(sided.rest.current?.endsAt == at(30)) // min(30, 45)
    #expect(sided.rest.current?.allowanceSeconds == 50)
    #expect(sided.rest.current?.allowanceReps == 10)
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

@Test func watchTogglePauseFreezesRestingAllowanceOvertimeAndResumesWithoutJump() {
    var s = sample()
    // 150s rest + 38s allowance (10 + 4*7 reps) -> endsAt = at(150), overtimeStartsAt = at(188)
    s.apply(log("a", set: 0, reps: 7, at: t0))
    #expect(s.rest.current?.key == "set:a:0")
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.allowanceSeconds == 38)

    // 1. Pause on Watch during resting countdown at t+100 (50s left)
    s.apply(WatchEvent(at: at(100), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true))
    #expect(s.rest.current?.pausedAt == at(100))
    #expect(s.rest.current?.phase(at: at(500)) == .resting)
    #expect(s.rest.current?.remaining(at: at(500)) == 50)
    #expect(s.rest.current?.overtime(at: at(500)) == 0)
    #expect(s.rest.totalOvertime(at: at(500)) == 0)
    #expect(s.rest.sessionElapsed(at: at(500)) == 500)

    // Resume on Watch at t+500: continues from 50s remaining without jump (endsAt = at(550), overtimeStartsAt = at(588))
    s.apply(WatchEvent(at: at(500), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: false))
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.endsAt == at(550))
    #expect(s.rest.current?.remaining(at: at(500)) == 50)
    #expect(s.rest.current?.remaining(at: at(520)) == 30)

    // 2. Enter allowance at t+550; pause at t+565 (15s elapsed, 23s allowance remaining)
    s.apply(WatchEvent(at: at(565), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true))
    #expect(s.rest.current?.pausedAt == at(565))
    #expect(s.rest.current?.phase(at: at(800)) == .allowance)
    #expect(s.rest.current?.allowanceRemaining(at: at(800)) == 23)
    #expect(s.rest.current?.overtime(at: at(800)) == 0)
    #expect(s.rest.totalOvertime(at: at(800)) == 0)

    // Resume at t+800: continues from 23s allowance remaining (endsAt = at(785), overtimeStartsAt = at(823))
    s.apply(WatchEvent(at: at(800), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: false))
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.phase(at: at(800)) == .allowance)
    #expect(s.rest.current?.allowanceRemaining(at: at(800)) == 23)
    #expect(s.rest.current?.allowanceRemaining(at: at(810)) == 13)

    // 3. Cross into overtime at t+823; pause at t+838 (+15s overtime)
    s.apply(WatchEvent(at: at(838), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true))
    #expect(s.rest.current?.pausedAt == at(838))
    #expect(s.rest.current?.phase(at: at(1200)) == .overtime)
    #expect(s.rest.current?.overtime(at: at(1200)) == 15)
    #expect(s.rest.totalOvertime(at: at(1200)) == 15)

    // Resume at t+1200: continues from +15s overtime without jump
    s.apply(WatchEvent(at: at(1200), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: false))
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.overtime(at: at(1200)) == 15)
    #expect(s.rest.current?.overtime(at: at(1210)) == 25)
    #expect(s.rest.totalOvertime(at: at(1210)) == 25)
}

@Test func watchTogglePauseIsIdempotentIgnoresStaleRestAndSkipsPendingJournal() {
    var s = sample()
    // No rest running: safe no-op
    s.apply(WatchEvent(at: t0, kind: .togglePause, restKey: "set:a:0", paused: true))
    #expect(s.rest.current == nil)

    // Start rest on set:a:0
    s.apply(log("a", set: 0, at: t0))
    let pauseEvent = WatchEvent(at: at(30), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true)
    s.apply(pauseEvent)
    s.apply(pauseEvent) // duplicate delivery counts once
    #expect(s.rest.current?.pausedAt == at(30))

    // Simultaneous pause from another surface (already paused) does not accidentally resume
    s.apply(WatchEvent(at: at(32), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true))
    #expect(s.rest.current?.pausedAt == at(30))

    // Resume from phone, then Watch simultaneous resume does not accidentally pause
    s.rest.togglePause(at: at(60))
    #expect(s.rest.current?.pausedAt == nil)
    s.apply(WatchEvent(at: at(62), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: false))
    #expect(s.rest.current?.pausedAt == nil)

    // Advance to set:a:1; a delayed togglePause for set:a:0 must not pause the new rest
    s.apply(log("a", set: 1, at: at(100)))
    #expect(s.rest.current?.key == "set:a:1")
    s.apply(WatchEvent(at: at(95), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true))
    #expect(s.rest.current?.pausedAt == nil)

    // Warm-up and timer-test rests can also be paused from Watch even without an exercise match
    var testRest = sample()
    testRest.rest.start(key: "test", label: "Timer test", kind: .test, seconds: 60, at: t0)
    testRest.apply(WatchEvent(at: at(15), kind: .togglePause, restKey: "test", paused: true))
    #expect(testRest.rest.current?.pausedAt == at(15))
    #expect(testRest.rest.current?.remaining(at: at(200)) == 45)

    // WatchJournal deduplicates togglePause in handled without queuing it into pending workout writes
    var journal = WatchJournal()
    let firstAccept = journal.accept(pauseEvent)
    let secondAccept = journal.accept(pauseEvent)
    #expect(firstAccept)
    #expect(!secondAccept)
    #expect(journal.handled.contains(pauseEvent.id))
    #expect(journal.pending.isEmpty)
}

@Test func watchPauseSyncsBidirectionallyAndLoggingWhilePausedStartsNextRestUnpaused() {
    // 1. Phone pauses, Watch resumes via WatchEvent (no time jump)
    var s = sample()
    s.apply(log("a", set: 0, reps: 7, at: t0)) // 150s rest + 38s allowance -> endsAt = at(150), overtimeStartsAt = at(188)
    s.rest.togglePause(at: at(50)) // phone pauses with 100s left
    s.apply(WatchEvent(at: at(110), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: false))
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.remaining(at: at(110)) == 100)

    // 2. Watch pauses during countdown; logging set 1 much later banks 0 and starts next rest unpaused
    s.apply(WatchEvent(at: at(130), kind: .togglePause, exercise: "a", restKey: "set:a:0", paused: true))
    #expect(s.rest.current?.remaining(at: at(600)) == 80)
    s.apply(log("a", set: 1, reps: 7, at: at(600))) // 150s rest + 38s allowance -> endsAt = at(750), overtimeStartsAt = at(788)
    #expect(s.rest.banked == 0)
    #expect(s.rest.current?.key == "set:a:1")
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.remaining(at: at(600)) == 150)

    // 3. Watch pauses during overtime (+25s past target+allowance); waiting 500s does not grow overage;
    //    logging next set (b R, 7 reps -> 38s allowance) banks only 25s and starts R->L rest unpaused (9L -> 46s allowance)
    s.apply(WatchEvent(at: at(813), kind: .togglePause, exercise: "a", restKey: "set:a:1", paused: true))
    #expect(s.rest.current?.phase(at: at(1313)) == .overtime)
    #expect(s.rest.totalOvertime(at: at(1313)) == 25)
    s.apply(log("b", set: 0, side: .right, reps: 7, at: at(1313))) // 120s rest + 46s (9L) allowance -> endsAt = 1433, overtimeStartsAt = 1479
    #expect(s.rest.banked == 25)
    #expect(s.rest.current?.key == "set:b:0:R")
    #expect(s.rest.current?.pausedAt == nil)
    #expect(s.rest.current?.remaining(at: at(1313)) == 120)
    #expect(s.rest.totalOvertime(at: at(1313)) == 25)

    // 4. Watch pauses in overtime (+10s at 1489) then logs final working set on a (7 reps -> 38s allowance):
    //    banks 1489 - (1433 + 38) = 18s (wait: actual logged 7 reps gives 38s allowance for the ended rest -> 1489 - 1471 = 18s -> total 43s)
    s.apply(WatchEvent(at: at(1489), kind: .togglePause, exercise: "b", restKey: "set:b:0:R", paused: true))
    #expect(s.rest.totalOvertime(at: at(1900)) == 35) // 25 banked + 10 frozen (display uses 46s allowance)
    let finalLog = log("a", set: 2, reps: 9, at: at(1900)) // 9 reps -> 46s allowance -> banks exact 10s
    s.apply(finalLog)
    #expect(s.rest.current == nil)
    #expect(s.rest.banked == 35)
    #expect(s.rest.totalOvertime(at: at(2500)) == 35)

    // 5. Undoing that final set restores the prior paused rest and prior banked total
    s.apply(WatchEvent(at: at(1905), kind: .undo, exercise: "a", set: 2, undoes: finalLog.id))
    #expect(s.rest.current?.key == "set:b:0:R")
    #expect(s.rest.current?.pausedAt == at(1489))
    #expect(s.rest.banked == 25)
}

@Test func openSessionLifecycleAndExerciseSwitchWithoutResettingTimer() {
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "50 lb", reps: 8) }
    let warmups = [Workout.WarmupStep(label: "10 reps @ 25%", seconds: 30, done: true)]

    // Before logging anything: even picking a category and opening an exercise (or having prior day warmups)
    // does NOT open a session or raise relevanceScore — avoids unclosable Live Activities while browsing.
    var browsing = PhoneState(workout: Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: warmups),
        .init(id: "b", name: "Chest Dips", groups: ["Chest & Abs"], restSeconds: 150, sets: rows),
    ]))
    #expect(!browsing.rest.hasOpenSession)
    #expect(browsing.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)
    #expect(browsing.workout.activeExerciseName == "Row")

    // Picking another exercise while still having nothing logged keeps the session closed.
    browsing.apply(WatchEvent(at: t0, kind: .pick, exercise: "b"))
    #expect(!browsing.rest.hasOpenSession)
    #expect(browsing.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)
    #expect(browsing.workout.activeExerciseName == "Chest Dips")

    // Logging Set 1 opens the session and starts a 150s rest timer + 42s allowance (8 reps) at max relevance (100).
    var state = browsing
    state.apply(log("a", set: 0, reps: 8, at: t0))
    let originalStart = state.rest.current?.startedAt
    let originalEnd = state.rest.current?.endsAt
    let originalOvertimeStart = state.rest.current?.overtimeStartsAt
    #expect(state.rest.hasOpenSession)
    #expect(state.rest.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)
    #expect(originalStart == t0)
    #expect(originalEnd == at(150))
    #expect(originalOvertimeStart == at(192))

    // Switching current exercise updates activeExerciseName without resetting startedAt/endsAt/overtimeStartsAt.
    state.apply(WatchEvent(at: at(40), kind: .pick, exercise: "b"))
    #expect(state.workout.activeExerciseName == "Chest Dips")
    #expect(state.rest.current?.startedAt == originalStart)
    #expect(state.rest.current?.endsAt == originalEnd)
    #expect(state.rest.current?.overtimeStartsAt == originalOvertimeStart)

    // Completing final set stops the timer (no countdown/overtime), yet the real workout's
    // no-timer gap stays open at max relevance (100).
    state.apply(log("a", set: 1, reps: 8, at: at(100)))
    state.apply(log("a", set: 2, reps: 8, at: at(270)))
    #expect(state.rest.current == nil)
    #expect(state.rest.hasOpenSession)
    #expect(state.rest.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

    // Finishing ends the session -> relevance drops to 0.
    _ = state.rest.finish()
    state.workout.category = nil
    state.workout.current = nil
    state.workout.logged = []
    for i in state.workout.exercises.indices {
        for j in state.workout.exercises[i].sets.indices {
            state.workout.exercises[i].sets[j].logged = false
        }
    }
    #expect(!state.rest.hasOpenSession)
    #expect(state.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // Looking at an exercise right after finishing does NOT reopen the session.
    state.apply(WatchEvent(at: at(400), kind: .pick, exercise: "b"))
    #expect(state.workout.activeExerciseName == "Chest Dips")
    #expect(!state.rest.hasOpenSession)
    #expect(state.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)
}

@Test func externalPwaFinishAndAbandonedWorkoutsCloseOpenSession() {
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "50 lb", reps: 8) }
    let doneWarmups = [Workout.WarmupStep(label: "10 reps @ 25%", seconds: 30, done: true)]
    let undoneWarmups = [Workout.WarmupStep(label: "10 reps @ 25%", seconds: 30, done: false)]

    // 1. Workout finished in the PWA on the SAME DAY (never calls native finishSession): cloud pull
    //    clears logged sets and resets category=nil, while localStorage still retains current="a"
    //    and same-day warm-ups remain marked done.
    var active = PhoneState(workout: Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: doneWarmups),
    ]))
    active.apply(log("a", set: 0, reps: 8, at: t0))
    #expect(active.workout.hasLoggedSets)
    #expect(active.rest.hasOpenSession)
    #expect(active.rest.current != nil)

    let afterSameDayPwaFinish = Workout(category: nil, current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: doneWarmups),
    ])
    active.rest.reconcileWorkout(previous: active.workout, current: afterSameDayPwaFinish, at: at(300))
    #expect(!active.rest.hasOpenSession)
    #expect(active.rest.current == nil)
    #expect(active.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // 2. Workout finished in the PWA on a new day (category=nil, current=nil) during a no-timer gap
    //    (after final working set) also closes.
    let afterPwaFinish = Workout(category: nil, current: nil, exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: doneWarmups),
    ])
    var betweenSets = PhoneState(workout: Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: [rows[0]]),
    ]))
    betweenSets.apply(log("a", set: 0, reps: 8, at: t0))
    #expect(betweenSets.rest.current == nil)
    #expect(betweenSets.rest.hasOpenSession)
    betweenSets.rest.reconcileWorkout(previous: betweenSets.workout, current: afterPwaFinish, at: at(600))
    #expect(!betweenSets.rest.hasOpenSession)
    #expect(betweenSets.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // 3. Warm-up logged before any working set stays open across setWorkout updates.
    var warmupOnly = PhoneState(workout: Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: undoneWarmups),
    ]))
    warmupOnly.apply(WatchEvent(at: t0, kind: .warmup, exercise: "a", set: 0))
    #expect(warmupOnly.rest.hasOpenSession)
    warmupOnly.rest.stop(at: at(20))
    #expect(warmupOnly.rest.current == nil)
    #expect(warmupOnly.rest.hasOpenSession)
    warmupOnly.rest.reconcileWorkout(previous: warmupOnly.workout, current: warmupOnly.workout, at: at(30))
    #expect(warmupOnly.rest.hasOpenSession)
    #expect(warmupOnly.rest.activityRelevanceScore == RestSession.ActivityRelevance.activeSession)

    // 4. Stopping timer then unchecking the sole working set (with no warm-ups) closes the session
    //    so the user is not stuck with an unclosable card when "Save & finish" refuses 0 sets.
    var stoppedThenUnchecked = PhoneState(workout: Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: undoneWarmups),
    ]))
    stoppedThenUnchecked.apply(log("a", set: 0, reps: 8, at: t0))
    stoppedThenUnchecked.rest.stop(at: at(20))
    let uncheckedWorkout = Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows, warmups: undoneWarmups),
    ])
    stoppedThenUnchecked.rest.reconcileWorkout(previous: stoppedThenUnchecked.workout, current: uncheckedWorkout, at: at(30))
    #expect(!stoppedThenUnchecked.rest.hasOpenSession)
    #expect(stoppedThenUnchecked.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // 5. Abandoned idle workout (>12h) expires on reconcileWorkout even if logged sets remain on disk.
    var abandoned = PhoneState(workout: Workout(category: "Back", current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: [rows[0]]),
    ]))
    abandoned.apply(log("a", set: 0, reps: 8, at: t0))
    #expect(abandoned.rest.hasOpenSession)
    abandoned.rest.reconcileWorkout(previous: abandoned.workout, current: abandoned.workout, at: at(12 * 3600 + 1))
    #expect(!abandoned.rest.hasOpenSession)
    #expect(abandoned.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)

    // 6. Session date change (Workout.wasFinishedElsewhere from #24) closes RestSession even if category was nil.
    var prevWithSession = Workout(category: nil, current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows),
    ])
    prevWithSession.session = "2026-12-31T09:00:00Z"
    var sessionEnded = PhoneState(workout: prevWithSession)
    sessionEnded.apply(log("a", set: 0, reps: 8, at: t0))
    #expect(sessionEnded.rest.hasOpenSession)
    var nextWithSession = Workout(category: nil, current: "a", exercises: [
        .init(id: "a", name: "Row", groups: ["Back"], restSeconds: 150, sets: rows),
    ])
    nextWithSession.session = "2026-12-31T10:30:00Z"
    sessionEnded.rest.reconcileWorkout(previous: sessionEnded.workout, current: nextWithSession, at: at(600))
    #expect(!sessionEnded.rest.hasOpenSession)
    #expect(sessionEnded.rest.current == nil)
    #expect(sessionEnded.rest.activityRelevanceScore == RestSession.ActivityRelevance.closed)
}

@Test func set1AllowanceUsesPrefilledDefaultRepsAfter3Or5RepLastWarmup() {
    let rows = (0..<3).map { _ in Workout.SetRow(weight: "90 lb", reps: 8) }

    // First exercise of body part: 3 warm-ups (10 / 5 / 3 reps), default Set 1 reps = 8 -> allowance uses 8 (42s), NOT 3 (22s).
    let threeWarmups: [Workout.WarmupStep] = [
        .init(label: "10 reps @ 25%", seconds: 30, reps: 10),
        .init(label: "5 reps @ 50%", seconds: 60, reps: 5),
        .init(label: "3 reps @ 75%", seconds: 60, reps: 3),
    ]
    var first = PhoneState(workout: Workout(category: "Shoulders & Legs", exercises: [
        .init(id: "sp", name: "Shoulder press", groups: ["Shoulders & Legs"], restSeconds: 150, sets: rows, bodyPart: "Shoulders", warmups: threeWarmups),
    ]))
    first.apply(WatchEvent(at: t0, kind: .warmup, exercise: "sp", set: 0))
    #expect(first.rest.current?.allowanceReps == 10)
    #expect(first.rest.current?.allowanceSeconds == 50) // warm-up interval keeps its own 10 reps
    first.apply(WatchEvent(at: at(40), kind: .warmup, exercise: "sp", set: 1))
    #expect(first.rest.current?.allowanceReps == 5)
    #expect(first.rest.current?.allowanceSeconds == 30) // warm-up interval keeps its own 5 reps
    first.apply(WatchEvent(at: at(110), kind: .warmup, exercise: "sp", set: 2))
    #expect(first.rest.current?.allowanceReps == 8)
    #expect(first.rest.current?.allowanceSeconds == 42) // A1: Set 1 uses default 8 reps (10 + 4*8 = 42s)

    // Subsequent exercise of body part: 1 warm-up (5 reps), default Set 1 reps = 8 -> allowance uses 8 (42s), NOT 5 (30s).
    let oneWarmup: [Workout.WarmupStep] = [
        .init(label: "5 reps @ 50%", seconds: 60, reps: 5),
    ]
    var second = PhoneState(workout: Workout(category: "Shoulders & Legs", exercises: [
        .init(id: "rd", name: "Rear delt", groups: ["Shoulders & Legs"], restSeconds: 120, sets: rows, bodyPart: "Shoulders", warmups: oneWarmup),
    ]))
    second.apply(WatchEvent(at: t0, kind: .warmup, exercise: "rd", set: 0))
    #expect(second.rest.current?.allowanceReps == 8)
    #expect(second.rest.current?.allowanceSeconds == 42)
}

@Test func rlSplitSequenceUsesSeparateSideAndSetRestsAndKeepsPhoneAndWatchIdentical() {
    // A3 & A6: Rear delt Pec deck (One Arm) with 45s R<->L rest and 120s between-sets rest.
    let oneWarmup: [Workout.WarmupStep] = [
        .init(label: "5 reps @ 50%", seconds: 60, reps: 5),
    ]
    let rows = (0..<2).map { _ in Workout.SetRow(weight: "40 lb", reps: 9, repsL: 8) }
    let initial = PhoneState(workout: Workout(category: "Shoulders & Legs", current: "rd", exercises: [
        .init(id: "rd", name: "Rear delt · Pec deck", groups: ["Shoulders & Legs"], restSeconds: 120,
              sets: rows, bodyPart: "Shoulders", warmups: oneWarmup, restSidesSeconds: 45),
    ]))
    var watch = initial
    var phone = initial

    func sendFromWatch(_ event: WatchEvent) {
        watch.apply(event)
        phone.apply(event)
        #expect(watch == phone)
    }

    // 1. Warm-up R -> rest min(60, 45) = 45s, allowance = 5 reps (30s) for warm-up L
    sendFromWatch(WatchEvent(at: t0, kind: .warmup, exercise: "rd", set: 0, side: .right))
    #expect(watch.workout.exercises[0].warmups[0].isRDone(sided: true))
    #expect(!watch.workout.exercises[0].warmups[0].isLDone(sided: true))
    #expect(watch.workout.exercises[0].nextWarmupTarget?.side == .left)
    #expect(watch.rest.current?.key == "warmup:rd:0:R")
    #expect(watch.rest.current?.endsAt == at(45))
    #expect(watch.rest.current?.allowanceReps == 5)
    #expect(watch.rest.current?.allowanceSeconds == 30)

    // 2. Warm-up L at t+85 (10s past 45+30=75 -> 10s banked!) -> rest 60s, Set 1 R allowance = 9 reps (46s)
    sendFromWatch(WatchEvent(at: at(85), kind: .warmup, exercise: "rd", set: 0, side: .left))
    #expect(watch.workout.exercises[0].warmups[0].done)
    #expect(watch.workout.exercises[0].nextWarmupTarget == nil)
    #expect(watch.rest.banked == 10)
    #expect(watch.rest.current?.key == "warmup:rd:0:L")
    #expect(watch.rest.current?.endsAt == at(145))
    #expect(watch.rest.current?.allowanceReps == 9)
    #expect(watch.rest.current?.allowanceSeconds == 46)

    // 3. Set 1 R at t+221 (30s past 145+46=191 -> 40s banked!) -> R<->L rest = 45s, Set 1 L allowance = 8 reps (42s)
    let set1R = log("rd", set: 0, side: .right, reps: 9, at: at(221))
    sendFromWatch(set1R)
    #expect(watch.workout.exercises[0].sets[0].isRDone)
    #expect(!watch.workout.exercises[0].sets[0].isLDone)
    #expect(!watch.workout.exercises[0].sets[0].logged)
    #expect(watch.workout.exercises[0].nextSide == .left)
    #expect(watch.workout.exercises[0].setProgress == SetProgress(completed: 0, total: 2, inProgress: true))
    #expect(watch.rest.banked == 40)
    #expect(watch.rest.current?.key == "set:rd:0:R")
    #expect(watch.rest.current?.endsAt == at(266))
    #expect(watch.rest.current?.allowanceReps == 8)
    #expect(watch.rest.current?.allowanceSeconds == 42)

    // 4. Set 1 L at t+308 (exact 266+42=308 -> 0 extra overtime) -> between-sets rest = 120s, proxy 8 reps (42s)
    let set1L = log("rd", set: 0, side: .left, reps: 9, repsL: 8, at: at(308))
    sendFromWatch(set1L)
    #expect(watch.workout.exercises[0].sets[0].logged)
    #expect(watch.workout.exercises[0].loggedCount == 1)
    #expect(watch.workout.exercises[0].setProgress == SetProgress(completed: 1, total: 2, inProgress: false))
    #expect(watch.rest.banked == 40)
    #expect(watch.rest.current?.key == "set:rd:0:L")
    #expect(watch.rest.current?.endsAt == at(428))

    // 5. Undo Set 1 L restores R->L rest and keeps Set 1 R done
    sendFromWatch(WatchEvent(at: at(315), kind: .undo, exercise: "rd", set: 0, side: .left, undoes: set1L.id))
    #expect(watch.workout.exercises[0].sets[0].isRDone)
    #expect(!watch.workout.exercises[0].sets[0].isLDone)
    #expect(!watch.workout.exercises[0].sets[0].logged)
    #expect(watch.rest.current?.key == "set:rd:0:R")

    // 6. Complete Set 1 L, Set 2 R, and final Set 2 L -> final side stops rest timer!
    sendFromWatch(log("rd", set: 0, side: .left, reps: 9, repsL: 8, at: at(320)))
    #expect(watch.rest.current?.key == "set:rd:0:L")
    sendFromWatch(log("rd", set: 1, side: .right, reps: 9, at: at(450)))
    #expect(watch.rest.current?.key == "set:rd:1:R")
    #expect(watch.rest.current?.endsAt == at(495)) // still runs R<->L rest before final L!
    sendFromWatch(log("rd", set: 1, side: .left, reps: 9, repsL: 8, at: at(500)))
    #expect(watch.workout.exercises[0].loggedCount == 2)
    #expect(watch.rest.current == nil) // final side stops timer
}

@Test func setProgressDotStatesAndProgressionAlertSyncAndDismiss() throws {
    // A7: SetProgress dots (done, current, currentPartial, remaining, and >6 cap)
    let p0 = SetProgress(completed: 0, total: 3)
    #expect(p0.dotStates == [.current, .remaining, .remaining])
    let p1 = SetProgress(completed: 1, total: 3, inProgress: true)
    #expect(p1.dotStates == [.done, .currentPartial, .remaining])
    let p2 = SetProgress(completed: 2, total: 3)
    #expect(p2.dotStates == [.done, .done, .current])
    let p3 = SetProgress(completed: 3, total: 3)
    #expect(p3.dotStates == [.done, .done, .done])
    #expect(SetProgress(completed: 2, total: 6).showsCompactDots)
    #expect(!SetProgress(completed: 2, total: 7).showsCompactDots)

    // A8: Progression alert round-trips via WatchMessage and dismisses idempotently by alertId
    let alert = ProgressionAlert(
        id: "alert-1",
        tone: .positive,
        title: "NEW WEIGHT PR!",
        headline: "140 lb · +5 lb",
        exercise: "Shoulder press · Hammer Strength",
        detail: "You leveled up. Keep going!"
    )
    var s = sample()
    s.workout.alert = alert
    let encoded = try #require(WatchMessage.encode(fitting: s))
    var watch = try #require(WatchMessage.decode(PhoneState.self, from: encoded))
    #expect(watch.workout.alert == alert)

    // Stale dismiss for another alertId does not clear current alert
    watch.apply(WatchEvent(at: t0, kind: .dismissAlert, alertId: "old-alert"))
    #expect(watch.workout.alert == alert)

    // Matching dismiss clears alert without altering rest timer or sets
    let dismiss = WatchEvent(at: at(1), kind: .dismissAlert, alertId: "alert-1")
    watch.apply(dismiss)
    #expect(watch.workout.alert == nil)
    s.apply(dismiss)
    #expect(s.workout.alert == nil)

    // WatchJournal queues dismissAlert so the web page dismisses the phone overlay too
    var journal = WatchJournal()
    let accepted = journal.accept(dismiss)
    #expect(accepted)
    #expect(journal.pending == [dismiss])
}
