#if DEBUG
import LiftLogCore
import SwiftUI
import WidgetKit

// Simulator only: invented data for screenshots, and a scripted workout for the paired-simulator test.

extension PhoneState {
    /// `rest:<seconds left>` (negative = overtime), `sides`, `picker` or `none`.
    static func demo(_ name: String) -> PhoneState {
        func rows(_ weight: String, left: Int? = nil) -> [Workout.SetRow] {
            (0..<3).map { _ in Workout.SetRow(weight: weight, reps: 8, repsL: left) }
        }
        var state = PhoneState(workout: Workout(category: "Back", exercises: [
            .init(id: "a", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows("135 lb")),
            .init(id: "b", name: "Test side raise · Cable tower", groups: ["Shoulders & Legs"], restSeconds: 120, sets: rows("12.5 lb", left: 9)),
            .init(id: "c", name: "Test press", groups: ["Chest & Abs"], restSeconds: 150, sets: rows("45 + 25 / side")),
        ]))
        let parts = name.split(separator: ":")
        if parts.first == "picker" { return state }
        let exercise = name == "sides" ? "b" : "a"
        let left = parts.count > 1 ? Double(parts[1]) ?? 0 : 75
        state.apply(WatchEvent(at: .now.addingTimeInterval(left - (exercise == "b" ? 120 : 150)), kind: .log, exercise: exercise, set: 0))
        return state
    }
}

/// LIFTLOG_SCRIPT=1: logs two sets on Test row and undoes the second, through the real phone app.
@MainActor
enum TestScript {
    private static var started = false

    static func step(_ phone: PhoneLink) {
        guard !started, ProcessInfo.processInfo.environment["LIFTLOG_SCRIPT"] == "1",
              let exercise = phone.state.workout.exercise("t1") else { return }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            phone.pick(exercise)
            phone.log(exercise, set: 0, reps: 11, repsL: nil)
            try? await Task.sleep(for: .seconds(6))
            phone.log(exercise, set: 1, reps: 12, repsL: nil)
            try? await Task.sleep(for: .seconds(6))
            if let last = phone.state.workout.logged.last { phone.undo(last) }
        }
    }
}

/// The complication's own views at their real sizes. The watch face itself cannot be set up from a script.
struct ComplicationGallery: View {
    private let entries = [
        ComplicationEntry(date: .now, state: ComplicationState(rest: PhoneState.demo("rest:75").rest.current, exercise: "Test row")),
        ComplicationEntry(date: .now, state: ComplicationState(rest: PhoneState.demo("rest:-42").rest.current, exercise: "Test row")),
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
