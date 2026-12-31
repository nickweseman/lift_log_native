import Foundation

public enum RestKind: String, Codable, Hashable, Sendable {
    /// Rest after a logged set. Its overtime counts toward the session total.
    case working
    /// Rest after a warm-up set. Overtime shows but is not added to the total.
    case warmup
    /// Timer test from Settings. Never counted.
    case test
}

/// One rest. Everything derives from dates, so it stays right while the app is suspended.
public struct RestTimer: Codable, Hashable, Sendable {
    /// What started it (`set:<exercise>:<row>`), so unchecking that set can cancel it.
    public var key: String
    public var label: String
    public var kind: RestKind
    public var startedAt: Date
    /// When the countdown reaches zero; overtime counts up from here.
    public var endsAt: Date
    public var pausedAt: Date?

    public init(key: String, label: String, kind: RestKind, startedAt: Date, endsAt: Date, pausedAt: Date? = nil) {
        self.key = key
        self.label = label
        self.kind = kind
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.pausedAt = pausedAt
    }

    public func remaining(at now: Date) -> TimeInterval {
        max(0, endsAt.timeIntervalSince(pausedAt ?? now))
    }

    public func overtime(at now: Date) -> TimeInterval {
        max(0, (pausedAt ?? now).timeIntervalSince(endsAt))
    }

    public func isOver(at now: Date) -> Bool {
        (pausedAt ?? now) >= endsAt
    }

    /// Closed date range for watchOS `Text(timerInterval:pauseTime:countsDown:showsHours:)` surfaces
    /// (Smart Stack Live Activity and Watch complication).
    ///
    /// - `isOver == false`: `min(startedAt, endsAt)...endsAt` (countdown to zero).
    /// - `isOver == true`: `endsAt...(endsAt + RestSession.abandonedAfter)` (count-up from zero).
    ///
    /// The two ranges meet at `endsAt` with no gap, so a Smart Stack resting view that renders both can
    /// continue counting overtime from zero via the system clock even when the phone app is suspended.
    /// Replacing legacy `Text(_:style: .timer)` is expected to avoid watchOS relative-prose fallbacks
    /// ("<1 min...", "1 minute"), subject to confirmation on physical hardware.
    public func watchTimerInterval(isOver: Bool) -> ClosedRange<Date> {
        if isOver {
            return endsAt...endsAt.addingTimeInterval(RestSession.abandonedAfter)
        }
        return min(startedAt, endsAt)...endsAt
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

    private func countedOvertime(at now: Date) -> TimeInterval {
        guard let current, current.kind == .working else { return 0 }
        return current.overtime(at: now)
    }

    /// Starting a rest ends the one before it and adds that one's overtime to the total.
    public mutating func start(key: String, label: String, kind: RestKind, seconds: TimeInterval, at now: Date) {
        undo = UndoPoint(current: current, banked: banked, sessionStartedAt: sessionStartedAt)
        banked += countedOvertime(at: now)
        if kind == .warmup || kind == .working {
            recordSessionStart(at: now)
        }
        current = RestTimer(key: key, label: label, kind: kind, startedAt: now, endsAt: now.addingTimeInterval(seconds))
    }

    /// Final working set of an exercise: banks any overtime from the previous rest and stops timing
    /// (no rest runs between exercises). Unchecking that set restores the rest that was running before it.
    public mutating func stopForFinalSet(key: String, at now: Date) {
        undo = UndoPoint(current: current, banked: banked, sessionStartedAt: sessionStartedAt, stoppedKey: key)
        banked += countedOvertime(at: now)
        recordSessionStart(at: now)
        current = nil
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
            timer.endsAt.addTimeInterval(now.timeIntervalSince(pausedAt))
            timer.pausedAt = nil
        } else {
            timer.pausedAt = now
        }
        current = timer
    }

    /// +30s. In overtime this erases what this rest accrued and counts down again (by design, see SPEC).
    public mutating func extend(at now: Date) {
        guard var timer = current else { return }
        timer.endsAt = max(timer.endsAt, timer.pausedAt ?? now).addingTimeInterval(Self.extendBy)
        current = timer
    }

    /// -30s. Subtracts 30s from remaining countdown, clamping at zero (never invents overtime).
    /// When already in overtime, this is a no-op (use +30s to erase overtime or Stop to end the rest).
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
                  now.timeIntervalSince(current.endsAt) > Self.abandonedAfter else { return }
            self = RestSession()
        } else if let sessionStartedAt, now.timeIntervalSince(sessionStartedAt) > Self.sessionAbandonedAfter {
            self = RestSession()
        }
    }

    /// Next moment worth a haptic: zero, then each full overtime minute.
    public func nextMark(after now: Date) -> Date? {
        guard let current, current.pausedAt == nil else { return nil }
        if now < current.endsAt { return current.endsAt }
        let minutes = (now.timeIntervalSince(current.endsAt) / 60).rounded(.down) + 1
        return current.endsAt.addingTimeInterval(minutes * 60)
    }
}

/// `1:05`, or `1:02:05` from an hour up. Same format as the web screens.
public func clockText(_ seconds: TimeInterval) -> String {
    let s = Int(max(0, seconds))
    let (h, m, r) = (s / 3600, s / 60 % 60, s % 60)
    let two = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
    return h > 0 ? "\(h):\(two(m)):\(two(r))" : "\(m):\(two(r))"
}
