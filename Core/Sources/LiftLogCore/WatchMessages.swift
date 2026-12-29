import Foundation

/// A tap on the Watch. The id makes delivery safe to repeat: the phone acts on each id once.
public struct WatchEvent: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var at: Date

    public init(id: UUID = UUID(), at: Date) {
        self.id = id
        self.at = at
    }
}

/// Events already handled, newest first.
public struct EventLog: Codable, Sendable {
    public private(set) var events: [WatchEvent] = []
    public static let kept = 200

    public init() {}

    /// Returns false for an event seen before.
    public mutating func accept(_ event: WatchEvent) -> Bool {
        guard !events.contains(where: { $0.id == event.id }) else { return false }
        events.insert(event, at: 0)
        events = Array(events.prefix(Self.kept))
        return true
    }
}

/// Keys and encoding of the WatchConnectivity messages (no App Group: free signing may drop it).
public enum WatchMessage {
    public static let sessionKey = "session"
    public static let eventKey = "event"
    public static let ackKey = "ack"
    public static let requestKey = "request"

    public static func encode<T: Encodable>(_ value: T) -> Data? {
        try? JSONEncoder().encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from value: Any?) -> T? {
        guard let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
