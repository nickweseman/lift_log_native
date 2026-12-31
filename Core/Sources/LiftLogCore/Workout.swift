import Foundation

/// Today's workout as the Watch needs it. The web page builds it from the workout data
/// (web/native/watch-sync.js); this is a copy to show, never the source of truth.
public struct Workout: Codable, Hashable, Sendable {
    public struct SetRow: Codable, Hashable, Sendable {
        /// Ready to show: "135 lb", "45 + 25 / side", or empty for bodyweight.
        public var weight: String
        public var reps: Int
        /// Left side, for exercises counted per side (`reps` is then the right side).
        public var repsL: Int?
        public var logged: Bool

        public init(weight: String, reps: Int, repsL: Int? = nil, logged: Bool = false) {
            self.weight = weight
            self.reps = reps
            self.repsL = repsL
            self.logged = logged
        }
    }

    public struct WarmupStep: Codable, Hashable, Sendable {
        public var label: String
        public var seconds: TimeInterval
        public var reps: Int?
        public var done: Bool

        public init(label: String, seconds: TimeInterval, reps: Int? = nil, done: Bool = false) {
            self.label = label
            self.seconds = seconds
            self.reps = reps
            self.done = done
        }

        /// Rep count for this warm-up step (explicit `reps`, else leading integer parsed from `label`).
        public var effectiveReps: Int {
            if let reps { return max(0, reps) }
            let digits = label.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
    }

    public struct Exercise: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var groups: [String]
        public var restSeconds: TimeInterval
        public var sets: [SetRow]
        public var bodyPart: String?
        public var warmups: [WarmupStep]

        public init(id: String, name: String, groups: [String], restSeconds: TimeInterval, sets: [SetRow],
                    bodyPart: String? = nil, warmups: [WarmupStep] = []) {
            self.id = id
            self.name = name
            self.groups = groups
            self.restSeconds = restSeconds
            self.sets = sets
            self.bodyPart = bodyPart
            self.warmups = warmups
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, groups, restSeconds, sets, bodyPart, warmups
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            groups = try c.decode([String].self, forKey: .groups)
            restSeconds = try c.decode(TimeInterval.self, forKey: .restSeconds)
            sets = try c.decode([SetRow].self, forKey: .sets)
            bodyPart = try c.decodeIfPresent(String.self, forKey: .bodyPart)
            warmups = try c.decodeIfPresent([WarmupStep].self, forKey: .warmups) ?? []
        }

        /// The set a new log goes to: the first unchecked row, else one more like the last.
        public var next: (index: Int, row: SetRow) {
            if let index = sets.firstIndex(where: { !$0.logged }) { return (index, sets[index]) }
            var row = sets.last ?? SetRow(weight: "", reps: 8)
            row.logged = false
            return (sets.count, row)
        }

        public var loggedCount: Int { sets.count { $0.logged } }
        public var nextWarmupIndex: Int? { warmups.firstIndex(where: { !$0.done }) }
        public var completedWarmups: Int { warmups.count { $0.done } }
    }

    public struct LoggedSet: Codable, Hashable, Sendable {
        public var exercise: String
        public var set: Int
        /// The Watch event that logged it, if it came from the Watch.
        public var event: UUID?

        public init(exercise: String, set: Int, event: UUID? = nil) {
            self.exercise = exercise
            self.set = set
            self.event = event
        }
    }

    /// When the web page began this session. A new value after sets were logged means it was finished.
    public var session: String?
    /// Body-part group chosen for today, if any.
    public var category: String?
    /// The exercise last opened on the phone or picked on the Watch.
    public var current: String?
    /// In the order the phone lists them.
    public var exercises: [Exercise]
    /// Sets logged today on this phone or its Watch, oldest first.
    public var logged: [LoggedSet]

    public init(category: String? = nil, current: String? = nil, exercises: [Exercise] = [], logged: [LoggedSet] = []) {
        self.category = category
        self.current = current
        self.exercises = exercises
        self.logged = logged
    }

    /// Finished somewhere other than this page (the web app on another device): the logged sets went with it.
    public func wasFinishedElsewhere(comparedTo next: Workout) -> Bool {
        let logged = { (workout: Workout) in workout.exercises.contains { $0.loggedCount > 0 } }
        guard let session, let newer = next.session, newer != session else { return false }
        return logged(self) && !logged(next)
    }

    public func exercise(_ id: String?) -> Exercise? { exercises.first { $0.id == id } }
    public var currentExercise: Exercise? { exercise(current) }

    /// True when at least one working set is logged in today's session.
    public var hasLoggedSets: Bool {
        !logged.isEmpty || exercises.contains { $0.loggedCount > 0 }
    }

    /// True when at least one warm-up step is marked done today.
    public var hasCompletedWarmups: Bool {
        exercises.contains { $0.completedWarmups > 0 }
    }

    /// Current display label for the open session (current exercise name, falling back to category).
    public var activeExerciseName: String? {
        if let name = currentExercise?.name, !name.isEmpty { return name }
        if let category, !category.isEmpty { return category }
        return nil
    }

    enum Change: Equatable {
        case logged(key: String, label: String, seconds: TimeInterval, loggedReps: Int, loggedRepsL: Int?)
        case loggedFinal(key: String, loggedReps: Int, loggedRepsL: Int?)
        case warmedUp(key: String, label: String, seconds: TimeInterval, reps: Int, repsL: Int?)
        case undone(key: String)
        case picked
    }

    /// Mirrors claimFirst() in web/native/rest-rules.js: once one exercise for a body part starts,
    /// other untouched exercises for the same body part switch from 3 warm-ups (30/60/60) to 1 (60s).
    private mutating func claimBodyPart(_ index: Int) {
        guard let part = exercises[index].bodyPart, !part.isEmpty else { return }
        for j in exercises.indices where j != index && exercises[j].bodyPart == part {
            if exercises[j].warmups.count > 1 && exercises[j].completedWarmups == 0 && exercises[j].loggedCount == 0 {
                exercises[j].warmups = [WarmupStep(label: "5 reps @ 50%", seconds: 60, reps: 5, done: false)]
            }
        }
    }

    /// Same rules as applyWatchEvent() in web/native/watch-sync.js. Returns nil if nothing changed.
    mutating func apply(_ event: WatchEvent) -> Change? {
        guard let e = exercises.firstIndex(where: { $0.id == event.exercise }) else { return nil }
        switch event.kind {
        case .pick:
            current = event.exercise
            return .picked
        case .togglePause:
            return nil
        case .warmup:
            let idx = event.set ?? exercises[e].nextWarmupIndex
            guard let index = idx, exercises[e].warmups.indices.contains(index),
                  !exercises[e].warmups[index].done else { return nil }
            exercises[e].warmups[index].done = true
            claimBodyPart(e)
            current = event.exercise
            let step = exercises[e].warmups[index]
            let reps = step.effectiveReps
            let repsL = exercises[e].sets.first?.repsL != nil ? reps : nil
            return .warmedUp(key: Self.warmupKey(event.exercise, index), label: exercises[e].name,
                             seconds: step.seconds, reps: reps, repsL: repsL)
        case .undoWarmup:
            guard let index = event.set, exercises[e].warmups.indices.contains(index),
                  exercises[e].warmups[index].done else { return nil }
            exercises[e].warmups[index].done = false
            return .undone(key: Self.warmupKey(event.exercise, index))
        case .log:
            let next = exercises[e].next
            var index = next.index
            if let asked = event.set, exercises[e].sets.indices.contains(asked), !exercises[e].sets[asked].logged { index = asked }
            if index == exercises[e].sets.count { exercises[e].sets.append(next.row) }
            exercises[e].sets[index].reps = event.reps ?? exercises[e].sets[index].reps
            if exercises[e].sets[index].repsL != nil, let left = event.repsL { exercises[e].sets[index].repsL = left }
            exercises[e].sets[index].logged = true
            let loggedReps = exercises[e].sets[index].reps
            let loggedRepsL = exercises[e].sets[index].repsL
            logged.append(LoggedSet(exercise: event.exercise, set: index, event: event.id))
            claimBodyPart(e)
            current = event.exercise
            let key = Self.restKey(event.exercise, index)
            if exercises[e].sets.contains(where: { !$0.logged }) {
                return .logged(key: key, label: exercises[e].name, seconds: exercises[e].restSeconds,
                               loggedReps: loggedReps, loggedRepsL: loggedRepsL)
            }
            return .loggedFinal(key: key, loggedReps: loggedReps, loggedRepsL: loggedRepsL)
        case .undo:
            let target = event.undoes.flatMap { id in logged.last { $0.event == id } }
            guard let index = target?.set ?? event.set, exercises[e].sets.indices.contains(index),
                  exercises[e].sets[index].logged else { return nil }
            exercises[e].sets[index].logged = false
            logged.removeAll { $0.exercise == event.exercise && $0.set == index }
            return .undone(key: Self.restKey(event.exercise, index))
        }
    }

    static func restKey(_ exercise: String, _ set: Int) -> String { "set:\(exercise):\(set)" }
    static func warmupKey(_ exercise: String, _ step: Int) -> String { "warmup:\(exercise):\(step)" }
}

/// Everything the Watch shows. The phone sends it after every change.
public struct PhoneState: Codable, Hashable, Sendable {
    public var workout: Workout
    public var rest: RestSession
    /// Watch events already included, newest first. The Watch drops these from its outbox.
    public var handled: [UUID]
    public var haptics: Bool
    /// Set-time allowance formula constants synced from phone Settings.
    public var allowance: SetAllowance
    /// For the Apple Health workout on the Watch. Missing in state saved by older versions.
    public var sessions: SessionLog?
    /// Messages can overtake each other; the Watch ignores one older than what it has.
    public var sentAt = Date.distantPast

    public init(workout: Workout = Workout(), rest: RestSession = RestSession(), handled: [UUID] = [],
                haptics: Bool = true, allowance: SetAllowance = .default, sessions: SessionLog? = nil) {
        self.workout = workout
        self.rest = rest
        self.handled = handled
        self.haptics = haptics
        self.allowance = allowance
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case workout, rest, handled, haptics, allowance, sessions, sentAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workout = try c.decode(Workout.self, forKey: .workout)
        rest = try c.decode(RestSession.self, forKey: .rest)
        handled = try c.decode([UUID].self, forKey: .handled)
        haptics = try c.decode(Bool.self, forKey: .haptics)
        allowance = try c.decodeIfPresent(SetAllowance.self, forKey: .allowance) ?? .default
        sessions = try c.decodeIfPresent(SessionLog.self, forKey: .sessions)
        sentAt = try c.decodeIfPresent(Date.self, forKey: .sentAt) ?? .distantPast
    }

    /// Used on both sides: on the phone when an event arrives, on the Watch to show it at once.
    public mutating func apply(_ event: WatchEvent) {
        guard !handled.contains(event.id) else { return }
        handled.insert(event.id, at: 0)
        if event.kind == .togglePause {
            guard let running = rest.current else { return }
            if let targetKey = event.restKey, running.key != targetKey { return }
            if let wantPaused = event.paused, (running.pausedAt != nil) == wantPaused { return }
            rest.togglePause(at: event.at)
            return
        }
        let change = workout.apply(event)
        noteSession(change, event)
        switch change {
        case let .logged(key, label, seconds, loggedReps, loggedRepsL):
            // Counted from the tap, not from delivery. A late one never replaces a newer rest.
            if let running = rest.current, running.startedAt > event.at {
                rest.recordSessionStart(at: event.at)
                return
            }
            let totalReps = SetAllowance.totalReps(reps: loggedReps, repsL: loggedRepsL)
            let loggedAllowance = allowance.seconds(forReps: loggedReps, repsL: loggedRepsL)
            // Previous set's reps are the default proxy for the displayed allowance; recorded overtime
            // also banks with the actual logged reps at the checkmark.
            rest.start(key: key, label: label, kind: .working, seconds: seconds,
                       allowanceSeconds: loggedAllowance, allowanceReps: totalReps,
                       previousAllowance: loggedAllowance, at: event.at)
        case let .loggedFinal(key, loggedReps, loggedRepsL):
            if let running = rest.current, running.startedAt > event.at {
                rest.recordSessionStart(at: event.at)
                return
            }
            let prevAllowance = allowance.seconds(forReps: loggedReps, repsL: loggedRepsL)
            rest.stopForFinalSet(key: key, previousAllowance: prevAllowance, at: event.at)
        case let .warmedUp(key, label, seconds, reps, repsL):
            if let running = rest.current, running.startedAt > event.at {
                rest.recordSessionStart(at: event.at)
                return
            }
            let totalReps = SetAllowance.totalReps(reps: reps, repsL: repsL)
            let warmupAllowance = allowance.seconds(forReps: reps, repsL: repsL)
            rest.start(key: key, label: label, kind: .warmup, seconds: seconds,
                       allowanceSeconds: warmupAllowance, allowanceReps: totalReps, at: event.at)
        case let .undone(key): rest.undoStart(key: key)
        case .picked, nil: break
        }
    }

    private mutating func noteSession(_ change: Workout.Change?, _ event: WatchEvent) {
        var log = sessions ?? SessionLog()
        switch change {
        case let .logged(key, _, _, _, _), let .loggedFinal(key, _, _), let .warmedUp(key, _, _, _, _):
            log.logged(key, id: event.id, at: event.at)
        case let .undone(key): log.undone(key, at: event.at)
        case .picked, nil: return
        }
        sessions = log
    }

    public func applying(_ events: [WatchEvent]) -> PhoneState {
        events.reduce(into: self) { $0.apply($1) }
    }
}
