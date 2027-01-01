import Foundation

public enum RestKind: String, Codable, Hashable, Sendable {
    /// Rest after a logged set. Its overtime counts toward the session total.
    case working
    /// Rest after a warm-up set. Its overtime counts toward the session total (including warm-up -> set 1).
    case warmup
    /// Timer test from Settings. Never counted.
    case test

    /// Whether overtime accrued in this rest counts toward the session total.
    public var countsOvertime: Bool { self != .test }
}

/// Visual and accounting state of a running rest timer.
public enum RestPhase: String, Codable, Hashable, Sendable, Comparable {
    case resting
    case allowance
    case overtime

    private var rank: Int {
        switch self {
        case .resting: 0
        case .allowance: 1
        case .overtime: 2
        }
    }

    public static func < (lhs: RestPhase, rhs: RestPhase) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Formula constants for the set-time allowance (grace window) after the rest target:
/// `allowance = setupSeconds + perRepSeconds * reps`.
public struct SetAllowance: Codable, Hashable, Sendable {
    public static let defaultSetup: TimeInterval = 10
    public static let defaultPerRep: TimeInterval = 4
    public static let maxSetup: TimeInterval = 60
    public static let maxPerRep: TimeInterval = 15

    public var setupSeconds: TimeInterval
    public var perRepSeconds: TimeInterval

    public init(setupSeconds: TimeInterval = defaultSetup, perRepSeconds: TimeInterval = defaultPerRep) {
        self.setupSeconds = min(Self.maxSetup, max(0, setupSeconds))
        self.perRepSeconds = min(Self.maxPerRep, max(0, perRepSeconds))
    }

    public static let `default` = SetAllowance()

    /// Total reps performed in a set (`reps`, plus `repsL` for unilateral per-side exercises).
    public static func totalReps(reps: Int, repsL: Int? = nil) -> Int {
        max(0, reps) + (repsL.map { max(0, $0) } ?? 0)
    }

    /// Allowance duration in seconds for a set of `reps` (plus `repsL` for unilateral per-side exercises).
    public func seconds(forReps reps: Int, repsL: Int? = nil) -> TimeInterval {
        let total = Self.totalReps(reps: reps, repsL: repsL)
        return setupSeconds + perRepSeconds * TimeInterval(total)
    }
}

/// One rest. Everything derives from dates, so it stays right while the app is suspended.
public struct RestTimer: Codable, Hashable, Sendable {
    /// What started it (`set:<exercise>:<row>`), so unchecking that set can cancel it.
    public var key: String
    public var label: String
    public var kind: RestKind
    public var startedAt: Date
    /// When the rest target countdown reaches zero (buzz/notification moment).
    public var endsAt: Date
    /// Set-time grace window after `endsAt` before overtime begins (applies to working and warm-up rests; 0 for tests).
    public var allowanceSeconds: TimeInterval
    /// Total rep count that produced `allowanceSeconds` (previous-set proxy by default, or user-edited next-set reps),
    /// so changing allowance Settings recomputes using the same rep basis without switching to unedited prefilled reps.
    public var allowanceReps: Int?
    public var pausedAt: Date?

    public init(key: String, label: String, kind: RestKind, startedAt: Date, endsAt: Date,
                allowanceSeconds: TimeInterval = 0, allowanceReps: Int? = nil, pausedAt: Date? = nil) {
        self.key = key
        self.label = label
        self.kind = kind
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.allowanceSeconds = max(0, allowanceSeconds)
        self.allowanceReps = allowanceReps.map { max(0, $0) }
        self.pausedAt = pausedAt
    }

    private enum CodingKeys: String, CodingKey {
        case key, label, kind, startedAt, endsAt, allowanceSeconds, allowanceReps, pausedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        label = try c.decode(String.self, forKey: .label)
        kind = try c.decode(RestKind.self, forKey: .kind)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endsAt = try c.decode(Date.self, forKey: .endsAt)
        allowanceSeconds = max(0, try c.decodeIfPresent(TimeInterval.self, forKey: .allowanceSeconds) ?? 0)
        allowanceReps = try c.decodeIfPresent(Int.self, forKey: .allowanceReps).map { max(0, $0) }
        pausedAt = try c.decodeIfPresent(Date.self, forKey: .pausedAt)
    }

    /// When overtime actually starts: `endsAt + allowanceSeconds`.
    public var overtimeStartsAt: Date {
        endsAt.addingTimeInterval(allowanceSeconds)
    }

    public func phase(at now: Date) -> RestPhase {
        let ref = pausedAt ?? now
        if ref < endsAt { return .resting }
        if allowanceSeconds > 0 && ref < overtimeStartsAt { return .allowance }
        return .overtime
    }

    public func remaining(at now: Date) -> TimeInterval {
        max(0, endsAt.timeIntervalSince(pausedAt ?? now))
    }

    /// Remaining seconds inside the set-time allowance window.
    public func allowanceRemaining(at now: Date) -> TimeInterval {
        let ref = pausedAt ?? now
        return max(0, overtimeStartsAt.timeIntervalSince(max(endsAt, ref)))
    }

    /// Elapsed seconds inside the set-time allowance window.
    public func allowanceElapsed(at now: Date) -> TimeInterval {
        let ref = pausedAt ?? now
        return min(allowanceSeconds, max(0, ref.timeIntervalSince(endsAt)))
    }

    /// Overtime counted from `endsAt + allowanceSeconds` (excludes set-time allowance).
    public func overtime(at now: Date) -> TimeInterval {
        max(0, (pausedAt ?? now).timeIntervalSince(overtimeStartsAt))
    }

    /// True once the timer is past `endsAt + allowanceSeconds` (in overtime).
    public func isOver(at now: Date) -> Bool {
        phase(at: now) == .overtime
    }

    /// True once the rest target (`endsAt`) has been reached (either allowance or overtime).
    public func hasReachedTarget(at now: Date) -> Bool {
        (pausedAt ?? now) >= endsAt
    }

    /// Next phase boundary (`endsAt`, then `overtimeStartsAt`), or nil when paused or already in overtime.
    public func nextPhaseTransition(after now: Date) -> Date? {
        guard pausedAt == nil else { return nil }
        if now < endsAt { return endsAt }
        if allowanceSeconds > 0 && now < overtimeStartsAt { return overtimeStartsAt }
        return nil
    }

    /// Closed date range for watchOS `Text(timerInterval:pauseTime:countsDown:showsHours:)` surfaces
    /// (Smart Stack Live Activity and Watch complication) and Lock Screen allowance continuity.
    /// The three ranges meet at `endsAt` and `overtimeStartsAt` with zero gaps so inline phase
    /// intervals keep ticking exact `m:ss` / `+m:ss` even while the phone app is suspended.
    /// Replacing legacy `Text(_:style: .timer)` on watchOS is expected to avoid relative-prose
    /// fallbacks ("<1 min...", "1 minute"), subject to confirmation on physical Watch hardware.
    public func watchTimerInterval(for phase: RestPhase) -> ClosedRange<Date> {
        switch phase {
        case .resting:
            return min(startedAt, endsAt)...endsAt
        case .allowance:
            return min(endsAt, overtimeStartsAt)...overtimeStartsAt
        case .overtime:
            return overtimeStartsAt...overtimeStartsAt.addingTimeInterval(RestSession.abandonedAfter)
        }
    }

    /// ActivityKit `ActivityContent.relevanceScore` for an active timer.
    /// Held at maximum (`100`) across countdown, allowance, overtime, and paused states (N1).
    public var activityRelevanceScore: Double {
        RestSession.ActivityRelevance.activeSession
    }
}

/// The running rest plus the overtime added up over the workout.
public struct RestSession: Codable, Hashable, Sendable {
    /// Explicit ActivityKit `relevanceScore` values (0...100 documented scale).
    /// Rule (N1): hold maximum relevance (`100`) for the entire time Lift Log has an open,
    /// unfinished session (or active timer), dropping back to `0` only when finished/closed.
    /// Note: Apple documents `relevanceScore` as ordering multiple Live Activities from the same app
    /// (Dynamic Island and Lock Screen); cross-app priority over Apple's native Workout card on Watch
    /// Smart Stack or iPhone Dynamic Island is undocumented and requires on-device verification.
    public enum ActivityRelevance: Sendable {
        /// Maximum relevance held across the entire open, unfinished session (countdown, allowance,
        /// overtime, paused, and between sets/exercises with no timer running).
        public static let activeSession: Double = 100
        /// Baseline relevance when the session is finished or closed (Live Activity is ended).
        public static let closed: Double = 0
    }

    public private(set) var current: RestTimer?
    /// Overtime of finished rests this workout, in seconds.
    public private(set) var banked: TimeInterval = 0
    /// When the session started: first logged warm-up timestamp, or first logged working set if no warm-up was logged.
    public private(set) var sessionStartedAt: Date?
    private var undo: UndoPoint?

    private struct UndoPoint: Codable, Hashable, Sendable {
        var current: RestTimer?
        var banked: TimeInterval
        var sessionStartedAt: Date? = nil
        /// Set when the final working set stopped the rest instead of starting a new one.
        var stoppedKey: String? = nil
    }

    public static let extendBy: TimeInterval = 30
    public static let abandonedAfter: TimeInterval = 4 * 3600
    public static let sessionAbandonedAfter: TimeInterval = 12 * 3600
    public static let overtimeHapticInterval: TimeInterval = 30

    /// One scheduled haptic moment on Watch and foreground iPhone.
    public struct HapticMark: Equatable, Hashable, Sendable {
        public enum Kind: String, Equatable, Hashable, Sendable {
            /// Rest target reached (green -> yellow, or green -> red when allowance is 0).
            case targetReached
            /// Set-time allowance exhausted (yellow -> red).
            case overtimeStarted
            /// Recurring reminder every 30s while in red overtime.
            case overtimeRepeat
        }

        public var at: Date
        public var kind: Kind

        public init(at: Date, kind: Kind) {
            self.at = at
            self.kind = kind
        }
    }

    public init() {}

    /// Session overtime including the running rest.
    public func totalOvertime(at now: Date) -> TimeInterval {
        banked + countedOvertime(at: now)
    }

    /// True while a workout session is open and unfinished (started by the first logged warm-up or
    /// working set, kept across rest/overtime/pauses/Stop/final-set gaps between exercises, and
    /// cleared on `finish()`, undoing the sole first tap, external PWA finish, or abandonment expiry).
    public var hasOpenSession: Bool {
        sessionStartedAt != nil
    }

    /// Elapsed session time since the first logged warm-up (or fallback first logged working set).
    /// Keeps counting through rest, overtime, pauses, and exercise changes.
    public func sessionElapsed(at now: Date) -> TimeInterval? {
        guard let sessionStartedAt else { return nil }
        return max(0, now.timeIntervalSince(sessionStartedAt))
    }

    /// Records the earliest logged warm-up or working-set timestamp for the session.
    /// Never moves the session start forward once set.
    public mutating func recordSessionStart(at now: Date) {
        if let existing = sessionStartedAt {
            if now < existing { sessionStartedAt = now }
        } else {
            sessionStartedAt = now
        }
    }

    /// Restores persisted in-progress session timer metadata (e.g. after relaunch or cloud sync)
    /// without discarding an active rest, moving `sessionStartedAt` forward, or reviving an abandoned session.
    public mutating func restore(startedAt: Date?, banked restoredBanked: TimeInterval?, at now: Date = .now) {
        if let startedAt, current == nil, now.timeIntervalSince(startedAt) > Self.sessionAbandonedAfter {
            return
        }
        if let startedAt {
            recordSessionStart(at: startedAt)
        }
        if let restoredBanked, restoredBanked.isFinite, restoredBanked > 0, current == nil, restoredBanked > banked {
            banked = restoredBanked
        }
    }

    private func countedOvertime(at now: Date, allowanceOverride: TimeInterval? = nil) -> TimeInterval {
        guard let current, current.kind.countsOvertime else { return 0 }
        if let allowanceOverride {
            let ref = current.pausedAt ?? now
            return max(0, ref.timeIntervalSince(current.endsAt.addingTimeInterval(max(0, allowanceOverride))))
        }
        return current.overtime(at: now)
    }

    /// Starting a rest ends the one before it and adds that one's overtime to the total.
    /// Both working and warm-up rests receive a set-time allowance and bank overtime (timer tests keep 0 and never bank).
    /// `previousAllowance` overrides the ended rest's allowance using the reps actually logged at the checkmark.
    public mutating func start(key: String, label: String, kind: RestKind, seconds: TimeInterval,
                               allowanceSeconds: TimeInterval = 0, allowanceReps: Int? = nil,
                               previousAllowance: TimeInterval? = nil, at now: Date) {
        undo = UndoPoint(current: current, banked: banked, sessionStartedAt: sessionStartedAt)
        banked += countedOvertime(at: now, allowanceOverride: previousAllowance)
        if kind == .warmup || kind == .working {
            recordSessionStart(at: now)
        }
        let appliedAllowance = kind == .test ? 0 : max(0, allowanceSeconds)
        let appliedReps = kind == .test ? nil : allowanceReps.map { max(0, $0) }
        current = RestTimer(key: key, label: label, kind: kind, startedAt: now,
                            endsAt: now.addingTimeInterval(seconds),
                            allowanceSeconds: appliedAllowance, allowanceReps: appliedReps)
    }

    /// Final working set of an exercise: banks any overtime from the previous rest and stops timing
    /// (no rest runs between exercises). Unchecking that set restores the rest that was running before it.
    public mutating func stopForFinalSet(key: String, previousAllowance: TimeInterval? = nil, at now: Date) {
        undo = UndoPoint(current: current, banked: banked, sessionStartedAt: sessionStartedAt, stoppedKey: key)
        banked += countedOvertime(at: now, allowanceOverride: previousAllowance)
        recordSessionStart(at: now)
        current = nil
    }

    /// Updates the running working or warm-up rest's set-time allowance (e.g. when reps or allowance settings change).
    public mutating func setAllowance(_ seconds: TimeInterval, reps: Int? = nil) {
        guard var timer = current, timer.kind != .test else { return }
        timer.allowanceSeconds = max(0, seconds)
        if let reps { timer.allowanceReps = max(0, reps) }
        current = timer
    }

    /// A set checked by mistake: puts back the rest that was running before it, with its overtime.
    /// Does nothing if that set's rest is no longer the running one (or the final set that just stopped it).
    public mutating func undoStart(key: String) {
        guard current?.key == key || (current == nil && undo?.stoppedKey == key) else { return }
        if let undo {
            current = undo.current
            banked = undo.banked
            sessionStartedAt = undo.sessionStartedAt
        } else {
            current = nil
        }
        undo = nil
    }

    public mutating func togglePause(at now: Date) {
        guard var timer = current else { return }
        if let pausedAt = timer.pausedAt {
            timer.endsAt.addTimeInterval(max(0, now.timeIntervalSince(pausedAt)))
            timer.pausedAt = nil
        } else {
            timer.pausedAt = max(timer.startedAt, now)
        }
        current = timer
    }

    /// +30s. In resting adds 30s to countdown; in allowance or overtime exits to a fresh 30s rest countdown
    /// (followed by the full set-time allowance window), erasing any accrued overtime by design (see SPEC).
    public mutating func extend(at now: Date) {
        guard var timer = current else { return }
        timer.endsAt = max(timer.endsAt, timer.pausedAt ?? now).addingTimeInterval(Self.extendBy)
        current = timer
    }

    /// -30s. Subtracts 30s from remaining countdown, clamping at target zero (never invents overtime).
    /// When already in allowance or overtime, this is a no-op (use +30s to add rest/erase overtime or Stop to end).
    public mutating func shorten(at now: Date) {
        guard var timer = current else { return }
        let ref = timer.pausedAt ?? now
        guard timer.endsAt > ref else { return }
        timer.endsAt = max(ref, timer.endsAt.addingTimeInterval(-Self.extendBy))
        current = timer
    }

    /// Ends the rest early or late; overtime so far still counts.
    public mutating func stop(at now: Date) {
        banked += countedOvertime(at: now)
        current = nil
        undo = nil
    }

    /// Workout saved. The rest still running has no set after it, so its overtime is not counted.
    public mutating func finish() -> TimeInterval {
        let total = banked
        self = RestSession()
        return total
    }

    /// Captures the Watch-displayed total overtime (`totalOvertime(at:)`, allowance-adjusted and including
    /// any running working-set overtime) plus `sessionStartedAt`, then resets the session on workout finish.
    public mutating func finishSummary(at now: Date) -> (overtime: TimeInterval, startedAt: Date?) {
        let total = totalOvertime(at: now)
        let startedAt = sessionStartedAt
        self = RestSession()
        return (total, startedAt)
    }

    /// Clears prior-session timer state (e.g. when a cloud pull replaces the session after a PWA finish).
    /// When `keepingStartedAt` is provided (pending Watch `warmup`/`log` event(s) already belong to the new
    /// session), keeps that start timestamp and any running rest started at or after it while discarding the
    /// prior session's start, banked overage, and undo history.
    public mutating func reset(keepingStartedAt newStart: Date? = nil) {
        guard let newStart else {
            self = RestSession()
            return
        }
        let keptCurrent = current.flatMap { $0.startedAt >= newStart ? $0 : nil }
        self = RestSession()
        sessionStartedAt = newStart
        current = keptCurrent
    }

    /// Clears a rest or open session forgotten long ago (left the gym without finishing),
    /// so it cannot count or keep a Live Activity open indefinitely.
    /// Returns true if an abandoned session was cleared.
    @discardableResult
    public mutating func dropIfAbandoned(at now: Date) -> Bool {
        if let current {
            if let pausedAt = current.pausedAt {
                guard now.timeIntervalSince(pausedAt) > Self.sessionAbandonedAfter else { return false }
                self = RestSession()
                return true
            } else {
                guard now.timeIntervalSince(current.overtimeStartsAt) > Self.abandonedAfter else { return false }
                self = RestSession()
                return true
            }
        } else if let sessionStartedAt, now.timeIntervalSince(sessionStartedAt) > Self.sessionAbandonedAfter {
            self = RestSession()
            return true
        }
        return false
    }

    /// Reconciles local session state against a workout snapshot from the web page / cloud pull:
    /// - Drops any abandoned rest or idle session past its expiry window.
    /// - Ends the local session when the workout was finished externally (e.g. in the PWA, which
    ///   clears logged sets and `category` on cloud pull without calling `finishSession`; note that
    ///   on a same-day PWA finish, `todayRecord().current` in localStorage may still be non-nil).
    /// - Also ends an idle session (`current == nil`) if all logged working sets and warm-ups were
    ///   unchecked after stopping the timer, so no unclosable Live Activity can remain.
    public mutating func reconcileWorkout(previous: Workout, current nextWorkout: Workout, at now: Date) {
        dropIfAbandoned(at: now)
        guard hasOpenSession else { return }
        let clearedWorkingSets = previous.hasLoggedSets && !nextWorkout.hasLoggedSets
        let clearedWarmups = previous.hasCompletedWarmups && !nextWorkout.hasCompletedWarmups
        let finishedExternally = previous.wasFinishedElsewhere(comparedTo: nextWorkout)
            || (clearedWorkingSets
                && nextWorkout.category == nil
                && (previous.category != nil || nextWorkout.current == nil))
        let nothingLeft = (clearedWorkingSets || clearedWarmups)
            && !nextWorkout.hasLoggedSets
            && !nextWorkout.hasCompletedWarmups
            && current == nil
        if finishedExternally || nothingLeft {
            _ = finish()
        }
    }

    /// Next moment worth a haptic:
    /// 1. Green -> yellow at rest target (`endsAt`)
    /// 2. Yellow -> red when allowance is exhausted (`overtimeStartsAt`, if allowance > 0)
    /// 3. Every 30 seconds while in red overtime until logged, paused, or stopped.
    public func nextHapticMark(after now: Date) -> HapticMark? {
        guard let current, current.pausedAt == nil else { return nil }
        if now < current.endsAt {
            return HapticMark(at: current.endsAt, kind: .targetReached)
        }
        let base = current.overtimeStartsAt
        if current.allowanceSeconds > 0 && now < base {
            return HapticMark(at: base, kind: .overtimeStarted)
        }
        let steps = floor(now.timeIntervalSince(base) / Self.overtimeHapticInterval) + 1
        return HapticMark(at: base.addingTimeInterval(steps * Self.overtimeHapticInterval), kind: .overtimeRepeat)
    }

    /// Next moment worth a haptic (convenience wrapper over `nextHapticMark(after:)`).
    public func nextMark(after now: Date) -> Date? {
        nextHapticMark(after: now)?.at
    }

    /// ActivityKit `ActivityContent.relevanceScore`: maximum (`100`) while Lift Log has an open,
    /// unfinished session (`sessionStartedAt != nil`) or an active timer (`current != nil`, e.g.
    /// standalone timer test); drops back to `0` when finished, closed, or expired.
    public var activityRelevanceScore: Double {
        (hasOpenSession || current != nil) ? ActivityRelevance.activeSession : ActivityRelevance.closed
    }
}

/// `1:05`, or `1:02:05` from an hour up. Same format as the web screens.
public func clockText(_ seconds: TimeInterval) -> String {
    let s = Int(max(0, seconds))
    let (h, m, r) = (s / 3600, s / 60 % 60, s % 60)
    let two = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
    return h > 0 ? "\(h):\(two(m)):\(two(r))" : "\(m):\(two(r))"
}
