import Foundation

/// Which Lift Log session is running and which ones ended, so the Watch records each as exactly one Apple Health
/// workout. A session opens with its first logged warm-up (or working set) and ends when the workout is finished.
/// Phone and Watch apply the same taps and get the same ids: a session takes the id of the tap that opened it.
public struct SessionLog: Codable, Hashable, Sendable {
    public struct Open: Codable, Hashable, Sendable {
        public var id: UUID
        public var startedAt: Date
        public var lastAt: Date
        /// Warm-ups and sets logged in it (`set:<exercise>:<row>`). Undoing the only one cancels the session.
        public var keys: Set<String>
    }

    public struct Ended: Codable, Hashable, Sendable {
        public var id: UUID
        public var at: Date
        /// Everything in it was undone: there is nothing to save.
        public var cancelled: Bool
    }

    public private(set) var open: Open?
    /// Newest first.
    public private(set) var ended: [Ended] = []

    /// A session forgotten this long after its last set is over, and ended at that set.
    public static let abandonedAfter: TimeInterval = 4 * 3600
    static let kept = 10

    public init() {}

    /// A warm-up or working set was logged. `id` is used only if this opens a session.
    public mutating func logged(_ key: String, id: UUID, at: Date) {
        dropIfAbandoned(at: at)
        if var session = open {
            session.keys.insert(key)
            session.startedAt = min(session.startedAt, at)
            session.lastAt = max(session.lastAt, at)
            open = session
        } else if at > ended.first?.at ?? .distantPast { // not a late delivery from the session before
            open = Open(id: id, startedAt: at, lastAt: at, keys: [key])
        }
    }

    public mutating func undone(_ key: String, at: Date) {
        guard open?.keys.remove(key) != nil, open?.keys.isEmpty == true else { return }
        end(at: at, cancelled: true)
    }

    /// Finishing twice changes nothing.
    public mutating func finish(at: Date) {
        dropIfAbandoned(at: at)
        end(at: at, cancelled: false)
    }

    public mutating func dropIfAbandoned(at now: Date) {
        guard let last = open?.lastAt, now.timeIntervalSince(last) > Self.abandonedAfter else { return }
        end(at: last, cancelled: false)
    }

    private mutating func end(at: Date, cancelled: Bool) {
        guard let session = open else { return }
        ended.insert(Ended(id: session.id, at: max(at, session.lastAt), cancelled: cancelled), at: 0)
        ended = Array(ended.prefix(Self.kept))
        open = nil
    }

    /// Timer tests and Shortcuts rests are not sets.
    public static func isSet(_ key: String) -> Bool { key.hasPrefix("set:") || key.hasPrefix("warmup:") }
}

/// Decides, on the Watch, when to start, save or discard the Apple Health workout. Kept on disk, so a relaunch or
/// a repeated message can never record the same session twice.
public struct WorkoutTracker: Codable, Hashable, Sendable {
    public struct Running: Codable, Hashable, Sendable {
        public var id: UUID
        /// Set just before saving starts.
        public var ending = false
    }

    public enum Step: Equatable, Sendable {
        case start(id: UUID, at: Date)
        case save(at: Date)
        case discard
    }

    public private(set) var running: Running?
    /// Sessions already saved or discarded, newest first.
    public private(set) var closed: [UUID] = []

    public init() {}

    public mutating func step(_ log: SessionLog, now: Date) -> Step? {
        var log = log
        log.dropIfAbandoned(at: now)
        guard let running else {
            guard let open = log.open, !closed.contains(open.id) else { return nil }
            return .start(id: open.id, at: open.startedAt)
        }
        guard !running.ending else { return nil }
        if let end = log.ended.first(where: { $0.id == running.id }) { return end.cancelled ? .discard : .save(at: end.at) }
        guard let open = log.open else { return .save(at: now) } // the phone no longer knows it, e.g. reinstalled
        // Phone and Watch both opened the session before hearing of each other; the phone's id wins.
        if open.id != running.id { self.running?.id = open.id }
        return nil
    }

    public mutating func started(_ id: UUID) { running = Running(id: id) }

    public mutating func ending() { running?.ending = true }

    /// The workout was saved, discarded, or ended by watchOS (another workout app took over).
    public mutating func close() {
        guard let id = running?.id else { return }
        closed = Array(([id] + closed).prefix(20))
        running = nil
    }

    /// It never started, so it may be tried again.
    public mutating func startFailed() { running = nil }

    /// After a relaunch. With no workout to reconnect to, one that was being saved counts as saved, and one that was
    /// still recording is gone: a new one covers the same session.
    public mutating func relaunched(recovered: Bool) {
        guard running != nil else { return }
        if recovered { running?.ending = false } else if running?.ending == true { close() } else { running = nil }
    }
}

/// The latest reading, shown only while it is recent.
public struct HeartRate: Hashable, Sendable {
    public var bpm: Double
    public var at: Date
    public static let freshFor: TimeInterval = 30

    public init(bpm: Double, at: Date) {
        self.bpm = bpm
        self.at = at
    }

    public static func text(_ reading: HeartRate?, at now: Date) -> String {
        guard let reading, reading.bpm > 0, now.timeIntervalSince(reading.at) <= freshFor else { return "--" }
        return String(Int(reading.bpm.rounded()))
    }
}
