import Foundation

/// The set (or side, for R/L exercises) a "Log set" button outside the app would log.
public struct NextSet: Codable, Hashable, Sendable {
    public var exercise: String
    public var name: String
    public var set: Int
    /// Active side for R/L split exercises (`.right` or `.left`), nil for bilateral exercises.
    public var side: Side?
    public var weight: String
    public var reps: Int
    public var repsL: Int?

    public init(exercise: String, name: String, set: Int, side: Side? = nil, weight: String, reps: Int, repsL: Int? = nil) {
        self.exercise = exercise
        self.name = name
        self.set = set
        self.side = side
        self.weight = weight
        self.reps = reps
        self.repsL = repsL
    }

    /// Reps of the single step being logged next (active side for R/L, else `reps`).
    public var activeReps: Int {
        side == .left ? (repsL ?? reps) : reps
    }

    public var repsText: String {
        if let side { return "\(activeReps) \(side.rawValue)" }
        return "\(reps)"
    }

    /// "Set 3 · 135 lb" or "Set 3 R · 10 lb"
    public var title: String {
        let step = "Set \(set + 1)\(side.map { " \($0.rawValue)" } ?? "")"
        return [step, weight].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    fileprivate func isSameSet(as other: NextSet) -> Bool {
        exercise == other.exercise && set == other.set && side == other.side
    }
}

/// Logging from the Live Activity, the notification and Shortcuts. Starts at the planned reps; -/+ change
/// them for the next set/side only. The result is the same event as a tap on the Watch.
public struct QuickLog: Codable, Sendable {
    private var edited: NextSet?

    public init() {}

    public func next(in workout: Workout) -> NextSet? {
        guard let exercise = workout.currentExercise else { return nil }
        let (index, row) = exercise.next
        var next = NextSet(exercise: exercise.id, name: exercise.name, set: index, side: row.nextSide,
                           weight: row.weight, reps: row.reps, repsL: row.repsL)
        if let edited, edited.isSameSet(as: next) {
            next.reps = edited.reps
            next.repsL = edited.repsL
        }
        return next
    }

    /// True when the user has explicitly edited the current upcoming set/side's reps via QuickLog (`−`/`+`).
    public func hasEdit(in workout: Workout) -> Bool {
        guard let edited, let current = next(in: workout) else { return false }
        return edited.isSameSet(as: current)
    }

    /// Adjusts reps for the active side (for R/L exercises) or set (for bilateral exercises).
    public mutating func adjust(by change: Int, in workout: Workout) {
        guard var next = next(in: workout) else { return }
        if next.side == .left {
            let base = next.repsL ?? next.reps
            next.repsL = min(100, max(1, base + change))
        } else {
            next.reps = min(100, max(1, next.reps + change))
        }
        edited = next
    }

    /// An edit is for one set/side. Once that set/side is no longer the next one, forget it, or it would come back
    /// the next time this set number is due, even in another workout. Returns whether there was one to forget.
    public mutating func forgetOldEdit(in workout: Workout) -> Bool {
        guard let edited, next(in: workout)?.isSameSet(as: edited) != true else { return false }
        self.edited = nil
        return true
    }

    /// `exercise`, `set`, and `side` are what the tapped button was showing. If that step is no longer the next one,
    /// the tap was a repeat or came late, and nothing is logged. Shortcuts passes none.
    public func event(exercise: String? = nil, set: Int? = nil, side: Side? = nil, reps: Int? = nil,
                      in workout: Workout, at now: Date) -> WatchEvent? {
        guard let next = next(in: workout),
              exercise == nil || exercise == next.exercise,
              set == nil || set == next.set,
              side == nil || side == next.side else { return nil }
        if let activeSide = next.side {
            let value = reps ?? next.activeReps
            return WatchEvent(at: now, kind: .log, exercise: next.exercise, set: next.set, side: activeSide,
                              reps: activeSide == .right ? value : nil,
                              repsL: activeSide == .left ? value : nil)
        }
        return WatchEvent(at: now, kind: .log, exercise: next.exercise, set: next.set,
                          reps: reps ?? next.reps, repsL: nil)
    }
}
