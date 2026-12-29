import Foundation
import LiftLogCore
import UIKit
import WatchConnectivity

/// Sends today's workout and the timer to the Watch, and takes in what is tapped there. A tap changes the
/// timer at once; the web page then saves it into the workout data (web/native/watch-sync.js). Until the
/// page confirms, the event stays on disk in `journal`.
@MainActor
final class WatchLink: NSObject {
    var onChange: () -> Void = {}
    /// Reads or replaces the rest timer owned by RestController.
    var currentRest: () -> RestSession = { RestSession() }
    var setRest: (RestSession) -> Void = { _ in }

    private(set) var journal: WatchJournal
    /// As last sent by the page, without pending events.
    private var workout: Workout
    private var lastSent: PhoneState?
    private(set) var lastFromWatch: Date?
    private var background = UIBackgroundTaskIdentifier.invalid

    private static let journalKey = "watchJournal", workoutKey = "workout"

    override init() {
        journal = Self.load(Self.journalKey) ?? WatchJournal()
        workout = Self.load(Self.workoutKey) ?? Workout()
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save() {
        UserDefaults.standard.set(WatchMessage.encode(journal), forKey: Self.journalKey)
        UserDefaults.standard.set(WatchMessage.encode(workout), forKey: Self.workoutKey)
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

    private func state(rest: RestSession) -> PhoneState {
        let shown = PhoneState(workout: workout).applying(journal.pending)
        return PhoneState(workout: shown.workout, rest: rest, handled: journal.handled, haptics: Settings.haptics)
    }

    // MARK: To the Watch

    /// The application context always reaches the Watch eventually; the message makes it immediate when open.
    func send(_ rest: RestSession) {
        let next = state(rest: rest)
        guard next != lastSent, let message = message(next), WCSession.isSupported(),
              WCSession.default.activationState == .activated, WCSession.default.isWatchAppInstalled else { return }
        lastSent = next
        try? WCSession.default.updateApplicationContext(message)
        if WCSession.default.isReachable { WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: { _ in }) }
    }

    private func message(_ state: PhoneState) -> [String: Any]? {
        var state = state
        state.sentAt = .now
        return WatchMessage.encode(fitting: state).map { [WatchMessage.stateKey: $0] }
    }

    private func resend() {
        lastSent = nil
        send(currentRest())
        onChange()
    }

    // MARK: From the web page

    func setWorkout(_ workout: Workout, applied: Set<UUID>) {
        self.workout = workout
        journal.confirm(applied)
        save()
        send(currentRest())
        if journal.pending.isEmpty { endBackground() }
    }

    /// Today's workout including events the page has not saved yet.
    var shownWorkout: Workout { state(rest: RestSession()).workout }

    // MARK: From the Watch, or the same kind of event from the Live Activity, notification or Shortcuts

    func receive(_ events: [WatchEvent]) {
        var next = state(rest: currentRest())
        let new = events.filter { journal.accept($0) }
        guard !new.isEmpty else { return }
        new.forEach { next.apply($0) }
        save()
        beginBackground()
        PageHost.load() // the app may have been started just for this, with no screen
        setRest(next.rest) // also tells the page, which then saves the events
    }

    /// Time for the page to save when the phone is locked in a pocket. If iOS ends it early, the events are
    /// still in the journal and are saved the next time the page runs.
    private func beginBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "watch") { [weak self] in
            MainActor.assumeIsolated { self?.endBackground() }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func handle(_ message: ReceivedMessage) {
        let events = WatchMessage.decode([WatchEvent].self, from: message.values[WatchMessage.eventsKey]) ?? []
        lastFromWatch = events.last?.at ?? lastFromWatch
        receive(events)
        message.reply?(self.message(state(rest: currentRest())) ?? [:])
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in resend() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in resend() } }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { Task { @MainActor in resend() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let received = ReceivedMessage(values: message, reply: replyHandler)
        Task { @MainActor in handle(received) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
        let received = ReceivedMessage(values: info, reply: nil)
        Task { @MainActor in handle(received) }
    }
}

/// Carries a message from WatchConnectivity's queue to the main actor; used once, there.
private struct ReceivedMessage: @unchecked Sendable {
    let values: [String: Any]
    let reply: (([String: Any]) -> Void)?
}
