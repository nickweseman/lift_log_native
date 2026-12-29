import Foundation
import LiftLogCore
import WatchConnectivity

/// Sends the timer to the Watch and receives its events. Phase 0: events are tests and are only listed.
@MainActor
final class WatchLink: NSObject {
    var onChange: () -> Void = {}
    var currentSession: () -> RestSession = { RestSession() }
    private(set) var log: EventLog

    private static let storeKey = "watchEvents"

    override init() {
        log = UserDefaults.standard.data(forKey: Self.storeKey)
            .flatMap { try? JSONDecoder().decode(EventLog.self, from: $0) } ?? EventLog()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    var status: [String: Any] {
        let ready = WCSession.isSupported() && WCSession.default.activationState == .activated
        return [
            "paired": ready && WCSession.default.isPaired,
            "installed": ready && WCSession.default.isWatchAppInstalled,
            "reachable": ready && WCSession.default.isReachable,
        ]
    }

    /// The application context always reaches the Watch eventually; the message makes it immediate when open.
    func send(_ session: RestSession) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled, let data = WatchMessage.encode(session) else { return }
        let message = [WatchMessage.sessionKey: data]
        try? WCSession.default.updateApplicationContext(message)
        if WCSession.default.isReachable { WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: { _ in }) }
    }

    private func accept(_ event: WatchEvent) {
        guard log.accept(event) else { return }
        if let data = try? JSONEncoder().encode(log) { UserDefaults.standard.set(data, forKey: Self.storeKey) }
        onChange()
    }

    private func refresh() {
        send(currentSession())
        onChange()
    }

    nonisolated private func receive(_ message: [String: Any]) -> WatchEvent? {
        guard let event = WatchMessage.decode(WatchEvent.self, from: message[WatchMessage.eventKey]) else { return nil }
        Task { @MainActor in accept(event) }
        return event
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in refresh() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in refresh() } }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { Task { @MainActor in refresh() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        if let event = receive(message) { return replyHandler([WatchMessage.ackKey: event.id.uuidString]) }
        let reply = UncheckedReply(handler: replyHandler)
        Task { @MainActor in
            reply.handler(WatchMessage.encode(currentSession()).map { [WatchMessage.sessionKey: $0] } ?? [:])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) { _ = receive(info) }
}

private struct UncheckedReply: @unchecked Sendable {
    let handler: ([String: Any]) -> Void
}
