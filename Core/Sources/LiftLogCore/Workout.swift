import Foundation

/// Compact set-progress summary for the current exercise (used by Dynamic Island compact leading).
/// For R/L exercises, dots reflect full sets (completed once both R and L are done), with `inProgress`
/// distinguishing a set where one side is logged and the other is pending.
public struct SetProgress: Codable, Hashable, Sendable {
    public enum DotState: Equatable, Hashable, Sendable {
        case done
        case currentPartial
        case current
        case remaining
    }

    public static let maxCompactDots = 6

    public var completed: Int
    public var total: Int
    public var inProgress: Bool

    public init(completed: Int, total: Int, inProgress: Bool = false) {
        let c = max(0, completed)
        let t = max(c, total)
        self.completed = c
        self.total = t
        self.inProgress = inProgress && c < t
    }

    public var showsCompactDots: Bool {
        total > 0 && total <= Self.maxCompactDots
    }

    public var dotStates: [DotState] {
        guard total > 0 else { return [] }
        return (0..<total).map { i in
            if i < completed { return .done }
            if i == completed { return inProgress ? .currentPartial : .current }
            return .remaining
        }
    }
}

/// PR celebration (weight/reps up) or regression alert (weight/reps down) synced between phone and Watch.
/// Dismissing on either device dismisses it on both.
public struct ProgressionAlert: Codable, Hashable, Sendable, Identifiable {
    public enum Tone: String, Codable, Hashable, Sendable {
        case positive
        case warning
    }

    public var id: String
    public var tone: Tone
    public var title: String
    public var headline: String
    public var exercise: String
    public var detail: String

    public init(id: String, tone: Tone, title: String, headline: String, exercise: String, detail: String) {
        self.id = id
        self.tone = tone
        self.title = title
        self.headline = headline
        self.exercise = exercise
        self.detail = detail
    }
}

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
        /// Per-side completion for R/L split exercises (nil for bilateral exercises).
        public var loggedR: Bool?
        public var loggedL: Bool?

        public init(weight: String, reps: Int, repsL: Int? = nil, logged: Bool = false,
                    loggedR: Bool? = nil, loggedL: Bool? = nil) {
            self.weight = weight
            self.reps = reps
            self.repsL = repsL
            self.logged = logged
            self.loggedR = loggedR
            self.loggedL = loggedL
        }

        public var isSided: Bool { repsL != nil }
        public var isRDone: Bool { isSided ? (loggedR ?? logged) : logged }
        public var isLDone: Bool { isSided ? (loggedL ?? logged) : logged }
        public var isComplete: Bool { isSided ? (isRDone && isLDone) : logged }

        /// Next uncompleted side for an R/L split row (`.right` then `.left`), or `nil` when complete or bilateral.
        public var nextSide: Side? {
            guard isSided else { return nil }
            if !isRDone { return .right }
            if !isLDone { return .left }
            return nil
        }
    }

    public struct WarmupStep: Codable, Hashable, Sendable {
        public var label: String
        public var seconds: TimeInterval
        public var reps: Int?
        public var done: Bool
        /// Per-side completion for R/L split exercises (nil for bilateral exercises).
        public var doneR: Bool?
        public var doneL: Bool?

        public init(label: String, seconds: TimeInterval, reps: Int? = nil, done: Bool = false,
                    doneR: Bool? = nil, doneL: Bool? = nil) {
            self.label = label
            self.seconds = seconds
            self.reps = reps
            self.done = done
            self.doneR = doneR
            self.doneL = doneL
        }

        /// Rep count for this warm-up step (explicit `reps`, else leading integer parsed from `label`).
        public var effectiveReps: Int {
            if let reps { return max(0, reps) }
            let digits = label.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
            return Int(digits) ?? 0
        }

        public func isRDone(sided: Bool) -> Bool { sided ? (doneR ?? done) : done }
        public func isLDone(sided: Bool) -> Bool { sided ? (doneL ?? done) : done }
        public func isComplete(sided: Bool) -> Bool { sided ? (isRDone(sided: true) && isLDone(sided: true)) : done }

        public func nextSide(sided: Bool) -> Side? {
            guard sided else { return nil }
            if !isRDone(sided: true) { return .right }
            if !isLDone(sided: true) { return .left }
            return nil
        }
    }

    public struct Exercise: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var groups: [String]
        /// Rest between sets (seconds).
        public var restSeconds: TimeInterval
        /// Rest between R and L for unilateral exercises (seconds; defaults to `restSeconds` when nil).
        public var restSidesSeconds: TimeInterval?
        public var sets: [SetRow]
        public var bodyPart: String?
        public var warmups: [WarmupStep]

        public init(id: String, name: String, groups: [String], restSeconds: TimeInterval, sets: [SetRow],
                    bodyPart: String? = nil, warmups: [WarmupStep] = [], restSidesSeconds: TimeInterval? = nil) {
            self.id = id
            self.name = name
            self.groups = groups
            self.restSeconds = restSeconds
            self.restSidesSeconds = restSidesSeconds
            self.sets = sets
            self.bodyPart = bodyPart
            self.warmups = warmups
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, groups, restSeconds, restSidesSeconds, sets, bodyPart, warmups
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            groups = try c.decode([String].self, forKey: .groups)
            restSeconds = try c.decode(TimeInterval.self, forKey: .restSeconds)
            restSidesSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .restSidesSeconds)
            sets = try c.decode([SetRow].self, forKey: .sets)
            bodyPart = try c.decodeIfPresent(String.self, forKey: .bodyPart)
            warmups = try c.decodeIfPresent([WarmupStep].self, forKey: .warmups) ?? []
        }

        public var isSided: Bool { sets.first?.repsL != nil }
        public var effectiveRestSidesSeconds: TimeInterval { restSidesSeconds ?? restSeconds }

        /// The set a new log goes to: the first incomplete row, else one more like the last.
        public var next: (index: Int, row: SetRow) {
            if let index = sets.firstIndex(where: { !$0.isComplete }) { return (index, sets[index]) }
            var row = sets.last ?? SetRow(weight: "", reps: 8)
            row.logged = false
            row.loggedR = row.isSided ? false : nil
            row.loggedL = row.isSided ? false : nil
            return (sets.count, row)
        }

        /// Next side to log on the upcoming set (nil for bilateral exercises).
        public var nextSide: Side? { next.row.nextSide }

        public var loggedCount: Int { sets.count { $0.isComplete } }
        public var hasPartialSides: Bool { sets.contains { $0.isSided && ($0.isRDone || $0.isLDone) } }

        public var nextWarmupTarget: (index: Int, side: Side?)? {
            for (i, step) in warmups.enumerated() {
                if isSided {
                    if let side = step.nextSide(sided: true) { return (i, side) }
                } else if !step.done {
                    return (i, nil)
                }
            }
            return nil
        }

        public var lastCompletedWarmupTarget: (index: Int, side: Side?)? {
            for i in warmups.indices.reversed() {
                let step = warmups[i]
                if isSided {
                    if step.isLDone(sided: true) { return (i, .left) }
                    if step.isRDone(sided: true) { return (i, .right) }
                } else if step.done {
                    return (i, nil)
                }
            }
            return nil
        }

        public var nextWarmupIndex: Int? { nextWarmupTarget?.index }
        public var completedWarmups: Int { warmups.count { $0.isComplete(sided: isSided) } }
        public var hasAnyCompletedWarmup: Bool {
            warmups.contains { isSided ? ($0.isRDone(sided: true) || $0.isLDone(sided: true)) : $0.done }
        }

        public var setProgress: SetProgress {
            let done = loggedCount
            let total = max(done, sets.count)
            let partial = sets.first(where: { !$0.isComplete }).map { $0.isSided && ($0.isRDone || $0.isLDone) } ?? false
            return SetProgress(completed: done, total: total, inProgress: partial)
        }
    }

    public struct LoggedSet: Codable, Hashable, Sendable {
        public var exercise: String
        public var set: Int
        /// Side logged for R/L split exercises; nil for bilateral exercises.
        public var side: Side?
        /// The Watch event that logged it, if it came from the Watch.
        public var event: UUID?

        public init(exercise: String, set: Int, side: Side? = nil, event: UUID? = nil) {
            self.exercise = exercise
            self.set = set
            self.side = side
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
    /// Sets (or sides) logged today on this phone or its Watch, oldest first.
    public var logged: [LoggedSet]
    /// Active PR or regression progression message to mirror on Watch (nil when dismissed).
    public var alert: ProgressionAlert?

    public init(category: String? = nil, current: String? = nil, exercises: [Exercise] = [],
                logged: [LoggedSet] = [], alert: ProgressionAlert? = nil) {
        self.category = category
        self.current = current
        self.exercises = exercises
        self.logged = logged
        self.alert = alert
    }

    /// Finished somewhere other than this page (the web app on another device): the logged sets went with it.
    public func wasFinishedElsewhere(comparedTo next: Workout) -> Bool {
        let hasWork = { (workout: Workout) in workout.exercises.contains { $0.loggedCount > 0 || $0.hasPartialSides } }
        guard let session, let newer = next.session, newer != session else { return false }
        return hasWork(self) && !hasWork(next)
    }

    public func exercise(_ id: String?) -> Exercise? { exercises.first { $0.id == id } }
    public var currentExercise: Exercise? { exercise(current) }

    /// True when at least one working set (or one side of an R/L working set) is logged in today's session.
    public var hasLoggedSets: Bool {
        !logged.isEmpty || exercises.contains { $0.loggedCount > 0 || $0.hasPartialSides }
    }

    /// True when at least one warm-up step (or side) is marked done today.
    public var hasCompletedWarmups: Bool {
        exercises.contains { $0.hasAnyCompletedWarmup }
    }

    /// Current display label for the open session (current exercise name, falling back to category).
    public var activeExerciseName: String? {
        if let name = currentExercise?.name, !name.isEmpty { return name }
        if let category, !category.isEmpty { return category }
        return nil
    }

    /// Set-progress summary for the current exercise (used by compact Dynamic Island dots).
    public var activeSetProgress: SetProgress? {
        currentExercise?.setProgress
    }

    enum Change: Equatable {
        case logged(key: String, label: String, seconds: TimeInterval, nextAllowanceReps: Int, previousReps: Int)
        case loggedFinal(key: String, previousReps: Int)
        case warmedUp(key: String, label: String, seconds: TimeInterval, allowanceReps: Int)
        case undone(key: String)
        case picked
        case dismissedAlert
    }

    /// Mirrors claimFirst() in web/native/rest-rules.js: once one exercise for a body part starts,
    /// other untouched exercises for the same body part switch from 3 warm-ups (30/60/60) to 1 (60s).
    private mutating func claimBodyPart(_ index: Int) {
        guard let part = exercises[index].bodyPart, !part.isEmpty else { return }
        for j in exercises.indices where j != index && exercises[j].bodyPart == part {
            if exercises[j].warmups.count > 1 && !exercises[j].hasAnyCompletedWarmup && exercises[j].loggedCount == 0 && !exercises[j].hasPartialSides {
                exercises[j].warmups = [WarmupStep(label: "5 reps @ 50%", seconds: 60, reps: 5, done: false)]
            }
        }
    }

    /// Same rules as applyWatchEvent() in web/native/watch-sync.js. Returns nil if nothing changed.
    mutating func apply(_ event: WatchEvent) -> Change? {
        if event.kind == .dismissAlert {
            guard let currentAlert = alert, event.alertId == nil || currentAlert.id == event.alertId else { return nil }
            alert = nil
            return .dismissedAlert
        }
        guard let e = exercises.firstIndex(where: { $0.id == event.exercise }) else { return nil }
        let sided = exercises[e].isSided
        switch event.kind {
        case .pick:
            current = event.exercise
            return .picked
        case .togglePause, .dismissAlert:
            return nil
        case .warmup:
            let fallbackTarget = exercises[e].nextWarmupTarget
            guard let index = event.set ?? fallbackTarget?.index,
                  exercises[e].warmups.indices.contains(index) else { return nil }
            if sided {
                let side = event.side ?? exercises[e].warmups[index].nextSide(sided: true)
                guard let side else { return nil }
                if side == .right {
                    guard !exercises[e].warmups[index].isRDone(sided: true) else { return nil }
                    exercises[e].warmups[index].doneR = true
                    if exercises[e].warmups[index].doneL == nil { exercises[e].warmups[index].doneL = false }
                } else {
                    guard !exercises[e].warmups[index].isLDone(sided: true) else { return nil }
                    exercises[e].warmups[index].doneL = true
                    if exercises[e].warmups[index].doneR == nil { exercises[e].warmups[index].doneR = false }
                }
                let doneBoth = exercises[e].warmups[index].isRDone(sided: true) && exercises[e].warmups[index].isLDone(sided: true)
                exercises[e].warmups[index].done = doneBoth
                claimBodyPart(e)
                current = event.exercise
                let step = exercises[e].warmups[index]
                let restSecs = doneBoth ? step.seconds : min(step.seconds, exercises[e].effectiveRestSidesSeconds)
                let allowanceReps: Int
                if exercises[e].nextWarmupTarget == nil {
                    // Last warm-up finished: upcoming step is working Set 1 R -> use Set 1's pre-populated reps.
                    let nextSetRow = exercises[e].next.row
                    let upcomingSide = nextSetRow.nextSide ?? .right
                    allowanceReps = upcomingSide == .left ? (nextSetRow.repsL ?? nextSetRow.reps) : nextSetRow.reps
                } else {
                    // Another warm-up step/side follows: keep using this warm-up step's own single-side reps.
                    allowanceReps = step.effectiveReps
                }
                return .warmedUp(key: Self.warmupKey(event.exercise, index, side: side),
                                 label: exercises[e].name, seconds: restSecs, allowanceReps: allowanceReps)
            } else {
                guard !exercises[e].warmups[index].done else { return nil }
                exercises[e].warmups[index].done = true
                claimBodyPart(e)
                current = event.exercise
                let step = exercises[e].warmups[index]
                let allowanceReps: Int
                if exercises[e].nextWarmupTarget == nil {
                    // Last warm-up finished: upcoming step is Set 1 -> use Set 1's pre-populated default reps.
                    allowanceReps = exercises[e].next.row.reps
                } else {
                    allowanceReps = step.effectiveReps
                }
                return .warmedUp(key: Self.warmupKey(event.exercise, index),
                                 label: exercises[e].name, seconds: step.seconds, allowanceReps: allowanceReps)
            }
        case .undoWarmup:
            guard let index = event.set, exercises[e].warmups.indices.contains(index) else { return nil }
            if sided {
                let side: Side? = event.side
                    ?? (exercises[e].warmups[index].isLDone(sided: true) ? .left
                        : (exercises[e].warmups[index].isRDone(sided: true) ? .right : nil))
                guard let side else { return nil }
                if side == .right {
                    guard exercises[e].warmups[index].isRDone(sided: true) else { return nil }
                    exercises[e].warmups[index].doneR = false
                    if exercises[e].warmups[index].doneL == nil { exercises[e].warmups[index].doneL = exercises[e].warmups[index].done }
                } else {
                    guard exercises[e].warmups[index].isLDone(sided: true) else { return nil }
                    exercises[e].warmups[index].doneL = false
                    if exercises[e].warmups[index].doneR == nil { exercises[e].warmups[index].doneR = exercises[e].warmups[index].done }
                }
                exercises[e].warmups[index].done = false
                return .undone(key: Self.warmupKey(event.exercise, index, side: side))
            } else {
                guard exercises[e].warmups[index].done else { return nil }
                exercises[e].warmups[index].done = false
                return .undone(key: Self.warmupKey(event.exercise, index))
            }
        case .log:
            if sided {
                let next = exercises[e].next
                var index = next.index
                var side: Side
                if let asked = event.set, exercises[e].sets.indices.contains(asked) {
                    let row = exercises[e].sets[asked]
                    if let askedSide = event.side {
                        let alreadyDone = askedSide == .right ? row.isRDone : row.isLDone
                        if !alreadyDone {
                            index = asked
                            side = askedSide
                        } else {
                            side = next.row.nextSide ?? .right
                        }
                    } else if let openSide = row.nextSide {
                        index = asked
                        side = openSide
                    } else {
                        side = next.row.nextSide ?? .right
                    }
                } else {
                    side = event.side ?? next.row.nextSide ?? .right
                }
                if index == exercises[e].sets.count {
                    exercises[e].sets.append(next.row)
                }
                let loggedSideReps: Int
                if side == .right {
                    exercises[e].sets[index].reps = event.reps ?? exercises[e].sets[index].reps
                    exercises[e].sets[index].loggedR = true
                    if exercises[e].sets[index].loggedL == nil { exercises[e].sets[index].loggedL = exercises[e].sets[index].logged }
                    loggedSideReps = exercises[e].sets[index].reps
                } else {
                    let leftValue = event.repsL ?? event.reps ?? exercises[e].sets[index].repsL ?? exercises[e].sets[index].reps
                    exercises[e].sets[index].repsL = leftValue
                    exercises[e].sets[index].loggedL = true
                    if exercises[e].sets[index].loggedR == nil { exercises[e].sets[index].loggedR = exercises[e].sets[index].logged }
                    loggedSideReps = leftValue
                }
                let setComplete = exercises[e].sets[index].isRDone && exercises[e].sets[index].isLDone
                exercises[e].sets[index].logged = setComplete
                logged.append(LoggedSet(exercise: event.exercise, set: index, side: side, event: event.id))
                claimBodyPart(e)
                current = event.exercise
                let key = Self.restKey(event.exercise, index, side: side)
                if !setComplete {
                    // Other side of the same set is next -> use R<->L rest and that side's prefilled reps.
                    let otherSideReps = exercises[e].sets[index].isRDone
                        ? (exercises[e].sets[index].repsL ?? exercises[e].sets[index].reps)
                        : exercises[e].sets[index].reps
                    return .logged(key: key, label: exercises[e].name,
                                   seconds: exercises[e].effectiveRestSidesSeconds,
                                   nextAllowanceReps: otherSideReps,
                                   previousReps: loggedSideReps)
                }
                if exercises[e].sets.contains(where: { !$0.isComplete }) {
                    // Full set complete and more sets remain -> between-sets rest with logged side's reps proxy.
                    return .logged(key: key, label: exercises[e].name,
                                   seconds: exercises[e].restSeconds,
                                   nextAllowanceReps: loggedSideReps,
                                   previousReps: loggedSideReps)
                }
                return .loggedFinal(key: key, previousReps: loggedSideReps)
            } else {
                let next = exercises[e].next
                var index = next.index
                if let asked = event.set, exercises[e].sets.indices.contains(asked), !exercises[e].sets[asked].logged { index = asked }
                if index == exercises[e].sets.count { exercises[e].sets.append(next.row) }
                exercises[e].sets[index].reps = event.reps ?? exercises[e].sets[index].reps
                exercises[e].sets[index].logged = true
                let loggedReps = exercises[e].sets[index].reps
                logged.append(LoggedSet(exercise: event.exercise, set: index, event: event.id))
                claimBodyPart(e)
                current = event.exercise
                let key = Self.restKey(event.exercise, index)
                if exercises[e].sets.contains(where: { !$0.logged }) {
                    return .logged(key: key, label: exercises[e].name, seconds: exercises[e].restSeconds,
                                   nextAllowanceReps: loggedReps, previousReps: loggedReps)
                }
                return .loggedFinal(key: key, previousReps: loggedReps)
            }
        case .undo:
            let target = event.undoes.flatMap { id in logged.last { $0.event == id } }
            guard let index = target?.set ?? event.set, exercises[e].sets.indices.contains(index) else { return nil }
            if sided {
                let side: Side? = target?.side ?? event.side
                    ?? (exercises[e].sets[index].isLDone ? .left
                        : (exercises[e].sets[index].isRDone ? .right : nil))
                guard let side else { return nil }
                if side == .right {
                    guard exercises[e].sets[index].isRDone else { return nil }
                    exercises[e].sets[index].loggedR = false
                    if exercises[e].sets[index].loggedL == nil { exercises[e].sets[index].loggedL = exercises[e].sets[index].logged }
                } else {
                    guard exercises[e].sets[index].isLDone else { return nil }
                    exercises[e].sets[index].loggedL = false
                    if exercises[e].sets[index].loggedR == nil { exercises[e].sets[index].loggedR = exercises[e].sets[index].logged }
                }
                exercises[e].sets[index].logged = false
                if let undoId = event.undoes {
                    logged.removeAll { $0.event == undoId }
                } else {
                    logged.removeAll { $0.exercise == event.exercise && $0.set == index && $0.side == side }
                }
                return .undone(key: Self.restKey(event.exercise, index, side: side))
            } else {
                guard exercises[e].sets[index].logged else { return nil }
                exercises[e].sets[index].logged = false
                logged.removeAll { $0.exercise == event.exercise && $0.set == index }
                return .undone(key: Self.restKey(event.exercise, index))
            }
        }
    }

    public static func restKey(_ exercise: String, _ set: Int, side: Side? = nil) -> String {
        side.map { "set:\(exercise):\(set):\($0.rawValue)" } ?? "set:\(exercise):\(set)"
    }

    public static func warmupKey(_ exercise: String, _ step: Int, side: Side? = nil) -> String {
        side.map { "warmup:\(exercise):\(step):\($0.rawValue)" } ?? "warmup:\(exercise):\(step)"
    }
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
        case let .logged(key, label, seconds, nextAllowanceReps, previousReps):
            // Counted from the tap, not from delivery. A late one never replaces a newer rest.
            if let running = rest.current, running.startedAt > event.at {
                rest.recordSessionStart(at: event.at)
                return
            }
            let nextAllowance = allowance.seconds(forReps: nextAllowanceReps)
            let prevAllowance = allowance.seconds(forReps: previousReps)
            rest.start(key: key, label: label, kind: .working, seconds: seconds,
                       allowanceSeconds: nextAllowance, allowanceReps: nextAllowanceReps,
                       previousAllowance: prevAllowance, at: event.at)
        case let .loggedFinal(key, previousReps):
            if let running = rest.current, running.startedAt > event.at {
                rest.recordSessionStart(at: event.at)
                return
            }
            let prevAllowance = allowance.seconds(forReps: previousReps)
            rest.stopForFinalSet(key: key, previousAllowance: prevAllowance, at: event.at)
        case let .warmedUp(key, label, seconds, allowanceReps):
            if let running = rest.current, running.startedAt > event.at {
                rest.recordSessionStart(at: event.at)
                return
            }
            let warmupAllowance = allowance.seconds(forReps: allowanceReps)
            rest.start(key: key, label: label, kind: .warmup, seconds: seconds,
                       allowanceSeconds: warmupAllowance, allowanceReps: allowanceReps, at: event.at)
        case let .undone(key): rest.undoStart(key: key)
        case .picked, .dismissedAlert, nil: break
        }
    }

    private mutating func noteSession(_ change: Workout.Change?, _ event: WatchEvent) {
        var log = sessions ?? SessionLog()
        switch change {
        case let .logged(key, _, _, _, _), let .loggedFinal(key, _), let .warmedUp(key, _, _, _):
            log.logged(key, id: event.id, at: event.at)
        case let .undone(key): log.undone(key, at: event.at)
        case .picked, .dismissedAlert, nil: return
        }
        sessions = log
    }

    public func applying(_ events: [WatchEvent]) -> PhoneState {
        events.reduce(into: self) { $0.apply($1) }
    }
}
