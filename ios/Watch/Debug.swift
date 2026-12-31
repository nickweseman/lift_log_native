#if DEBUG
import LiftLogCore
import SwiftUI
import WidgetKit

// Simulator only: invented data for screenshots, and a scripted workout for the paired-simulator test.

extension PhoneState {
    /// `rest:<seconds left>` (negative = overtime), `warmup`, `sides`, `longname`, `picker` or `none`.
    static func demo(_ name: String) -> PhoneState {
        func rows(_ weight: String, left: Int? = nil) -> [Workout.SetRow] {
            (0..<3).map { _ in Workout.SetRow(weight: weight, reps: 8, repsL: left) }
        }
        let demoWarmups: [Workout.WarmupStep] = name == "warmup" ? [
            .init(label: "10 reps @ 25%", seconds: 30, done: true),
            .init(label: "5 reps @ 50%", seconds: 60, done: false),
            .init(label: "3 reps @ 75%", seconds: 60, done: false),
        ] : []
        var state = PhoneState(workout: Workout(category: "Back", exercises: [
            .init(id: "a", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows("135 lb"), bodyPart: "Back", warmups: demoWarmups),
            .init(id: "b", name: "Test side raise · Cable tower", groups: ["Shoulders & Legs"], restSeconds: 120, sets: rows("12.5 lb", left: 9)),
            .init(id: "c", name: "Test press", groups: ["Chest & Abs"], restSeconds: 150, sets: rows("45 + 25 / side")),
            .init(id: "d", name: "Abdominal Noodles · Matrix Abdominal Crunch", groups: ["Chest & Abs"], restSeconds: 150, sets: rows("70 lb")),
        ]))
        let parts = name.split(separator: ":")
        if parts.first == "picker" { return state }
        if name == "warmup" {
            state.workout.current = "a"
            state.rest.start(key: "warmup:a:0", label: "Test row", kind: .warmup, seconds: 30,
                             allowanceSeconds: SetAllowance.default.seconds(forReps: 10), allowanceReps: 10,
                             at: .now.addingTimeInterval(-8))
            return state
        }
        let exercise = name == "sides" ? "b" : name == "longname" ? "d" : "a"
        let left = parts.count > 1 ? Double(parts[1]) ?? 0 : 75
        state.apply(WatchEvent(at: .now.addingTimeInterval(left - (exercise == "b" ? 120 : 150)), kind: .log, exercise: exercise, set: 0))
        return state
    }
}

/// LIFTLOG_SCRIPT=1: ticks warm-ups 1..3 in sequence, waits for phone confirmation (0 working sets),
/// then logs two sets on Test row and undoes the second, through the real phone app.
@MainActor
enum TestScript {
    private static var started = false

    static func step(_ phone: PhoneLink) {
        guard !started, ProcessInfo.processInfo.environment["LIFTLOG_SCRIPT"] == "1",
              let exercise = phone.state.workout.exercise("t1"), exercise.warmups.count == 3 else { return }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            phone.pick(exercise)
            for stepIndex in 0..<exercise.warmups.count {
                phone.warmup(exercise, step: stepIndex)
                try? await Task.sleep(for: .seconds(3))
            }
            // Wait for the phone to confirm all warm-ups before logging Set 1 (verifies phone/Watch agreement).
            let expectedWarmups = exercise.warmups.count
            for _ in 0..<25 {
                if let confirmed = phone.confirmedState.workout.exercise("t1"),
                   confirmed.completedWarmups == expectedWarmups, confirmed.loggedCount == 0 {
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let confirmed = phone.confirmedState.workout.exercise("t1"),
                  confirmed.completedWarmups == expectedWarmups, confirmed.loggedCount == 0 else { return }
            phone.log(exercise, set: 0, reps: 11, repsL: nil)
            try? await Task.sleep(for: .seconds(8))
            phone.log(exercise, set: 1, reps: 12, repsL: nil)
            try? await Task.sleep(for: .seconds(8))
            if let last = phone.state.workout.logged.last { phone.undo(last) }
        }
    }
}

/// The complication's own views at their real sizes. The watch face itself cannot be set up from a script.
struct ComplicationGallery: View {
    private let entries = [
        ComplicationEntry(date: .now, state: ComplicationState(rest: PhoneState.demo("rest:75").rest.current, exercise: "Test row")),
        ComplicationEntry(date: .now, state: ComplicationState(rest: PhoneState.demo("rest:-15").rest.current, exercise: "Test row")),
        ComplicationEntry(date: .now, state: ComplicationState(rest: PhoneState.demo("rest:-85").rest.current, exercise: "Test row")),
        ComplicationEntry(date: .now, state: nil),
    ]

    var body: some View {
        VStack(spacing: 6) {
            HStack { ForEach(entries.indices, id: \.self) { ComplicationView.Circular(entry: entries[$0]).frame(width: 44, height: 44).background(.gray.opacity(0.25), in: .circle) } }
            ForEach(entries.indices, id: \.self) { ComplicationView.Rectangular(entry: entries[$0]).frame(width: 150, height: 44) }
        }
    }
}
#endif
