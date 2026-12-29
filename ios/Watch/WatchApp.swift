import LiftLogCore
import SwiftUI
import WatchConnectivity
import WatchKit

@main
struct LiftLogWatchApp: App {
    @StateObject private var phone = PhoneLink()

    var body: some Scene {
        WindowGroup { RestScreen().environmentObject(phone) }
    }
}

struct RestScreen: View {
    @EnvironmentObject private var phone: PhoneLink

    var body: some View {
        VStack(spacing: 6) {
            if let timer = phone.session.current {
                Text(timer.label).font(.headline).lineLimit(1)
                TimelineView(.periodic(from: timer.endsAt, by: 1)) { context in
                    let over = timer.isOver(at: context.date)
                    VStack(spacing: 2) {
                        Text(over ? "+" + clockText(timer.overtime(at: context.date))
                            : clockText(timer.remaining(at: context.date).rounded(.up)))
                            .font(.system(size: 46, weight: .bold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.5)
                            .foregroundStyle(over ? .red : .green)
                            .accessibilityIdentifier("time")
                        Text(timer.pausedAt == nil
                            ? "Session overtime \(clockText(phone.session.totalOvertime(at: context.date)))" : "Paused")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No rest running").foregroundStyle(.secondary)
            }
            Button("Log Set (test)") { phone.sendTest() }
                .tint(.green)
            Text(phone.status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Phase 0: shows the phone's timer and sends a test event. The timer belongs to the phone.
@MainActor
final class PhoneLink: NSObject, ObservableObject {
    @Published private(set) var session = RestSession()
    @Published private(set) var status = "Connecting…"

    override init() {
        super.init()
        #if DEBUG
        // Simulator screenshots: `demoRest` is the seconds left on a made-up rest (negative = overtime).
        if let text = ProcessInfo.processInfo.environment["LIFTLOG_DEMO_REST"], let left = TimeInterval(text) {
            session.start(key: "demo", label: "Test row", kind: .working, seconds: left, at: .now)
            status = "Demo"
            return
        }
        #endif
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func sendTest() {
        guard let data = WatchMessage.encode(WatchEvent(at: .now)) else { return }
        let message = [WatchMessage.eventKey: data]
        status = "Sending…"
        WKInterfaceDevice.current().play(.click)
        // Sending wakes the phone app if needed. If it fails, the system queues and retries it; the event's
        // id stops a double count when both arrive.
        WCSession.default.sendMessage(message, replyHandler: { [weak self] reply in
            let acknowledged = reply[WatchMessage.ackKey] != nil
            Task { @MainActor in self?.status = acknowledged ? "Phone got it ✓" : "Phone did not understand" }
        }, errorHandler: { [weak self] _ in
            WCSession.default.transferUserInfo([WatchMessage.eventKey: data])
            Task { @MainActor in self?.status = "Queued for the phone" }
        })
    }

    private func requestState() {
        WCSession.default.sendMessage([WatchMessage.requestKey: "state"], replyHandler: { [weak self] reply in
            self?.receive(reply)
        }, errorHandler: { _ in })
    }

    nonisolated private func receive(_ message: [String: Any]) {
        guard let next = WatchMessage.decode(RestSession.self, from: message[WatchMessage.sessionKey]) else { return }
        Task { @MainActor in
            session = next
            if status == "Connecting…" { status = "Connected" }
        }
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        receive(session.receivedApplicationContext)
        Task { @MainActor in requestState() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in requestState() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
}
