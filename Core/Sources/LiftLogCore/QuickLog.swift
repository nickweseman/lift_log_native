import Foundation

/// The set a "Log set" button outside the app would log.
public struct NextSet: Codable, Hashable, Sendable {
    public var exercise: String
    public var name: String
    public var set: Int
    public var weight: String
    public var reps: Int
    public var repsL: Int?

    public var repsText: String { repsL.map { "\(reps)/\($0)" } ?? "\(reps)" }
    /// "Set 3 · 135 lb"
    public var title: String { ["Set \(set + 1)", weight].filter { !$0.isEmpty }.joined(separator: " · ") }

    fileprivate func isSameSet(as other: NextSet) -> Bool { exercise == other.exercise && set == other.set }
}

/// Logging from the Live Activity, the notification and Shortcuts. Starts at the planned reps; -/+ change
/// them for the next set only. The result is the same event as a tap on the Watch.
public struct QuickLog: Codable, Sendable {
    private var edited: NextSet?

    public init() {}

    public func next(in workout: Workout) -> NextSet? {
        guard let exercise = workout.currentExercise else { return nil }
        let (index, row) = exercise.next
        var next = NextSet(exercise: exercise.id, name: exercise.name, set: index, weight: row.weight, reps: row.reps, repsL: row.repsL)
        if let edited, edited.isSameSet(as: next) {
            next.reps = edited.reps
            next.repsL = edited.repsL
        }
        return next
    }

    /// True when the user has explicitly edited the current upcoming set's reps via QuickLog (`−`/`+`).
    public func hasEdit(in workout: Workout) -> Bool {
        guard let edited, let current = next(in: workout) else { return false }
        return edited.isSameSet(as: current)
    }

    /// Exercises counted per side change both sides together.
    public mutating func adjust(by change: Int, in workout: Workout) {
        guard var next = next(in: workout) else { return }
        next.reps = min(100, max(1, next.reps + change))
        next.repsL = next.repsL.map { min(100, max(1, $0 + change)) }
        edited = next
    }

    /// An edit is for one set. Once that set is no longer the next one, forget it, or it would come back the next
    /// time this set number is due, even in another workout. Returns whether there was one to forget.
    public mutating func forgetOldEdit(in workout: Workout) -> Bool {
        guard let edited, next(in: workout)?.isSameSet(as: edited) != true else { return false }
        self.edited = nil
        return true
    }

    /// `exercise` and `set` are what the tapped button was showing. If that set is no longer the next one, the
    /// tap was a repeat or came late, and nothing is logged. Shortcuts passes neither.
    public func event(exercise: String? = nil, set: Int? = nil, reps: Int? = nil, in workout: Workout, at now: Date) -> WatchEvent? {
        guard let next = next(in: workout), exercise == nil || exercise == next.exercise, set == nil || set == next.set else { return nil }
        return WatchEvent(at: now, kind: .log, exercise: next.exercise, set: next.set, reps: reps ?? next.reps,
                          repsL: next.repsL.map { reps ?? $0 })
    }
}
