import Foundation
import LiftLogCore
import WatchConnectivity
import WatchKit

/// The Watch's copy of the phone's state plus taps the phone has not confirmed yet. The phone owns the data;
/// taps show here at once and are sent again until the phone says it has them.
@MainActor
final class PhoneLink: NSObject, ObservableObject {
    static let shared = PhoneLink()

    @Published private(set) var state = PhoneState()
    /// Shown only when something is wrong.
    @Published private(set) var note: String?

    private var phone = PhoneState()
    private var outbox: [WatchEvent] = []
    private let haptics = RestHaptics()
    private var isDemo = false

    private static let phoneKey = "phoneState", outboxKey = "outbox"

    func activate() {
        #if DEBUG
        if let demo = ProcessInfo.processInfo.environment["LIFTLOG_DEMO"] {
            isDemo = true
            state = .demo(demo)
            return
        }
        #endif
        let saved = { (key: String) in UserDefaults.standard.data(forKey: key) }
        phone = WatchMessage.decode(PhoneState.self, from: saved(Self.phoneKey)) ?? PhoneState()
        outbox = WatchMessage.decode([WatchEvent].self, from: saved(Self.outboxKey)) ?? []
        refresh()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func becameActive() {
        guard !isDemo else { return }
        haptics.update(state.rest, on: state.haptics)
        if WCSession.default.activationState == .activated { sync() }
    }

    // MARK: Taps

    func log(_ exercise: Workout.Exercise, set: Int, reps: Int, repsL: Int?) {
        post(WatchEvent(at: .now, kind: .log, exercise: exercise.id, set: set, reps: reps, repsL: repsL), haptic: .success)
    }

    func undo(_ last: Workout.LoggedSet) {
        post(WatchEvent(at: .now, kind: .undo, exercise: last.exercise, set: last.set, undoes: last.event), haptic: .click)
    }

    func pick(_ exercise: Workout.Exercise) {
        guard state.workout.current != exercise.id else { return }
        post(WatchEvent(at: .now, kind: .pick, exercise: exercise.id), haptic: .click)
    }

    private func post(_ event: WatchEvent, haptic: WKHapticType) {
        if state.haptics { WKInterfaceDevice.current().play(haptic) }
        outbox.append(event)
        refresh()
        if !isDemo { sync() }
    }

    // MARK: Phone

    /// Sends every unconfirmed tap in order, or asks for the current state. Sending wakes the phone app.
    private func sync() {
        let waiting = outbox
        var message: [String: Any] = [WatchMessage.requestKey: "state"]
        message[WatchMessage.eventsKey] = waiting.isEmpty ? nil : WatchMessage.encode(waiting)
        WCSession.default.sendMessage(message, replyHandler: { [weak self] reply in
            self?.receive(reply)
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.sendLater() }
        })
    }

    /// The system keeps these and retries them, even if this app is closed. Repeats are harmless.
    private func sendLater() {
        guard !outbox.isEmpty, let data = WatchMessage.encode(outbox) else { return }
        for transfer in WCSession.default.outstandingUserInfoTransfers { transfer.cancel() }
        WCSession.default.transferUserInfo([WatchMessage.eventsKey: data])
        note = "Waiting for iPhone (\(outbox.count))"
    }

    nonisolated private func receive(_ message: [String: Any]) {
        guard let next = WatchMessage.decode(PhoneState.self, from: message[WatchMessage.stateKey]) else { return }
        Task { @MainActor in
            guard next.sentAt >= phone.sentAt else { return }
            phone = next
            outbox.removeAll { next.handled.contains($0.id) }
            if outbox.isEmpty { note = nil }
            refresh()
        }
    }

    private func refresh() {
        let next = isDemo ? state.applying(outbox) : phone.applying(outbox)
        if next != state { state = next }
        guard !isDemo else { return }
        UserDefaults.standard.set(WatchMessage.encode(phone), forKey: Self.phoneKey)
        UserDefaults.standard.set(WatchMessage.encode(outbox), forKey: Self.outboxKey)
        haptics.update(state.rest, on: state.haptics)
        ComplicationStore.save(ComplicationState(rest: state.rest.current, exercise: state.workout.currentExercise?.name))
        #if DEBUG
        TestScript.step(self)
        #endif
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        receive(session.receivedApplicationContext)
        Task { @MainActor in sync() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in sync() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
}
