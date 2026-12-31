import Foundation

/// A tap outside the web page: on the Watch, the Live Activity, the notification or in Shortcuts. The id makes delivery safe to repeat: each id is acted on once.
public struct WatchEvent: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case log, undo, pick, warmup, undoWarmup, togglePause

        /// Whether the web page must persist this event into workout data.
        /// Timer-only actions (pause/resume) live in Swift's `RestSession` and need no page confirmation.
        public var affectsWorkout: Bool { self != .togglePause }
    }

    public var id: UUID
    public var at: Date
    public var kind: Kind
    public var exercise: String
    /// Row the Watch was showing (log) or is undoing (undo).
    public var set: Int?
    public var reps: Int?
    public var repsL: Int?
    /// For undo: the log event being undone, if it came from the Watch.
    public var undoes: UUID?
    /// For togglePause: the rest timer key being toggled, so a delayed tap never toggles a newer rest.
    public var restKey: String?
    /// For togglePause: intended paused state (true = pause, false = resume), preventing simultaneous
    /// Watch + phone taps from cancelling each other out; nil toggles unconditionally.
    public var paused: Bool?

    public init(id: UUID = UUID(), at: Date, kind: Kind, exercise: String = "", set: Int? = nil, reps: Int? = nil,
                repsL: Int? = nil, undoes: UUID? = nil, restKey: String? = nil, paused: Bool? = nil) {
        self.id = id
        self.at = at
        self.kind = kind
        self.exercise = exercise
        self.set = set
        self.reps = reps
        self.repsL = repsL
        self.undoes = undoes
        self.restKey = restKey
        self.paused = paused
    }
}

/// On the phone: such events received, and those the web page has not saved into the workout data yet.
/// The page may be asleep when an event arrives, so they wait here (on disk) until it confirms them.
public struct WatchJournal: Codable, Sendable {
    public private(set) var handled: [UUID] = []
    public private(set) var pending: [WatchEvent] = []
    public static let kept = 200

    public init() {}

    /// Returns false for an event seen before.
    public mutating func accept(_ event: WatchEvent) -> Bool {
        guard !handled.contains(event.id) else { return false }
        handled.insert(event.id, at: 0)
        handled = Array(handled.prefix(Self.kept))
        if event.kind.affectsWorkout { pending.append(event) }
        return true
    }

    /// The page has these in the workout data.
    public mutating func confirm(_ ids: Set<UUID>) {
        pending.removeAll { ids.contains($0.id) }
    }
}

/// Keys and encoding of the WatchConnectivity messages.
public enum WatchMessage {
    public static let stateKey = "state"
    /// All events the phone has not confirmed, oldest first, so their order survives retries.
    public static let eventsKey = "events"
    public static let requestKey = "request"
    /// Whether the Watch may save workouts to Apple Health, so the phone knows if opening it for one is useful.
    public static let healthKey = "health"
    /// WatchConnectivity refuses messages over 65,536 bytes.
    static let maxBytes = 60_000

    public static func encode<T: Encodable>(_ value: T) -> Data? {
        try? JSONEncoder().encode(value)
    }

    /// Drops exercises from the end of the list (least recently used) in the unlikely case all do not fit.
    public static func encode(fitting state: PhoneState) -> Data? {
        var state = state
        var data = encode(state)
        while let size = data?.count, size > maxBytes, !state.workout.exercises.isEmpty {
            state.workout.exercises.removeLast(min(5, state.workout.exercises.count))
            data = encode(state)
        }
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from value: Any?) -> T? {
        guard let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

/// What the Watch complication shows. It reaches the complication through an App Group, which the signing
/// tool creates; its name contains the team ID, so it is worked out from the bundle ID at run time.
public struct ComplicationState: Codable, Hashable, Sendable {
    public var rest: RestTimer?
    public var exercise: String?

    public init(rest: RestTimer? = nil, exercise: String? = nil) {
        self.rest = rest
        self.exercise = exercise
    }

    public static func appGroup(bundleID: String) -> String {
        "group." + (bundleID.range(of: ".watchkitapp").map { String(bundleID[..<$0.lowerBound]) } ?? bundleID)
    }
}
