import Foundation

public enum RestKind: String, Codable, Hashable, Sendable {
    /// Rest after a logged set. Its overtime counts toward the session total.
    case working
    /// Rest after a warm-up set. Overtime shows but is not added to the total.
    case warmup
    /// Timer test from Settings. Never counted.
    case test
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
}

/// The running rest plus the overtime added up over the workout.
public struct RestSession: Codable, Hashable, Sendable {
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

    public init() {}

    /// Session overtime including the running rest.
    public func totalOvertime(at now: Date) -> TimeInterval {
        banked + countedOvertime(at: now)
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

    private func countedOvertime(at now: Date, allowanceOverride: TimeInterval? = nil) -> TimeInterval {
        guard let current, current.kind == .working else { return 0 }
        if let allowanceOverride {
            let ref = current.pausedAt ?? now
            return max(0, ref.timeIntervalSince(current.endsAt.addingTimeInterval(max(0, allowanceOverride))))
        }
        return current.overtime(at: now)
    }

    /// Starting a rest ends the one before it and adds that one's overtime to the total.
    /// Both working and warm-up rests receive a set-time allowance (timer tests keep 0); only working rests bank overtime.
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

    /// Clears a rest forgotten long ago (left the gym without finishing), so it cannot count for hours.
    public mutating func dropIfAbandoned(at now: Date) {
        if let current {
            guard current.pausedAt == nil,
                  now.timeIntervalSince(current.overtimeStartsAt) > Self.abandonedAfter else { return }
            self = RestSession()
        } else if let sessionStartedAt, now.timeIntervalSince(sessionStartedAt) > Self.sessionAbandonedAfter {
            self = RestSession()
        }
    }

    /// Next moment worth a haptic: rest target zero (unchanged), then each full overtime minute past target + allowance.
    public func nextMark(after now: Date) -> Date? {
        guard let current, current.pausedAt == nil else { return nil }
        if now < current.endsAt { return current.endsAt }
        let base = current.overtimeStartsAt
        if now < base { return base.addingTimeInterval(60) }
        let minutes = (now.timeIntervalSince(base) / 60).rounded(.down) + 1
        return base.addingTimeInterval(minutes * 60)
    }
}

/// `1:05`, or `1:02:05` from an hour up. Same format as the web screens.
public func clockText(_ seconds: TimeInterval) -> String {
    let s = Int(max(0, seconds))
    let (h, m, r) = (s / 3600, s / 60 % 60, s % 60)
    let two = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
    return h > 0 ? "\(h):\(two(m)):\(two(r))" : "\(m):\(two(r))"
}
