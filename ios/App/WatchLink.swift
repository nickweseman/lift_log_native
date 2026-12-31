import Foundation
import HealthKit
import LiftLogCore
#if DEBUG
import os
#endif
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
    var settleActivity: @MainActor () async -> Void = {}

    private(set) var journal: WatchJournal
    /// As last sent by the page, without pending events.
    private var workout: Workout
    /// Which session is open, for the Apple Health workout on the Watch.
    private(set) var sessions: SessionLog {
        didSet { if oldValue.open == nil, sessions.open != nil { opensWorkout = true } }
    }
    private var opensWorkout = false
    private let health = HKHealthStore()
    private var lastSent: PhoneState?
    private(set) var lastFromWatch: Date?
    private var background = UIBackgroundTaskIdentifier.invalid
    #if DEBUG
    private let logger = Logger(subsystem: "com.nickweseman.liftlog", category: "phone")
    #endif

    private static let journalKey = "watchJournal", workoutKey = "workout", sessionsKey = "sessions", healthKey = "watchHealth"

    override init() {
        journal = Self.load(Self.journalKey) ?? WatchJournal()
        workout = Self.load(Self.workoutKey) ?? Workout()
        sessions = Self.load(Self.sessionsKey) ?? SessionLog()
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save() {
        UserDefaults.standard.set(WatchMessage.encode(journal), forKey: Self.journalKey)
        UserDefaults.standard.set(WatchMessage.encode(workout), forKey: Self.workoutKey)
        UserDefaults.standard.set(WatchMessage.encode(sessions), forKey: Self.sessionsKey)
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
        let shown = PhoneState(workout: workout, allowance: Settings.allowance).applying(journal.pending)
        return PhoneState(workout: shown.workout, rest: rest, handled: journal.handled,
                          haptics: Settings.haptics, allowance: Settings.allowance, sessions: sessions)
    }

    // MARK: To the Watch

    /// The application context always reaches the Watch eventually; the message makes it immediate when open.
    func send(_ rest: RestSession) {
        let next = state(rest: rest)
        guard next != lastSent, let message = message(next), WCSession.isSupported(),
              WCSession.default.activationState == .activated, WCSession.default.isWatchAppInstalled else {
            #if DEBUG
            if next != lastSent {
                let active = WCSession.isSupported() && WCSession.default.activationState == .activated
                let paired = active && WCSession.default.isPaired
                let installed = active && WCSession.default.isWatchAppInstalled
                let reachable = active && WCSession.default.isReachable
                logger.info("send skipped active=\(active) paired=\(paired) installed=\(installed) reachable=\(reachable) exercises=\(next.workout.exercises.count)")
            }
            #endif
            return
        }
        do {
            try WCSession.default.updateApplicationContext(message)
            lastSent = next
            openWorkoutOnWatch()
            #if DEBUG
            logger.info("updateApplicationContext ok exercises=\(next.workout.exercises.count) reachable=\(WCSession.default.isReachable)")
            #endif
        } catch {
            #if DEBUG
            logger.info("updateApplicationContext failed: \(error.localizedDescription, privacy: .public)")
            #endif
        }
        if WCSession.default.isReachable { WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: { _ in }) }
    }

    /// A session that began with this app: wakes the Watch app, which may not start a workout from the background
    /// by itself. Does nothing there if it is already recording.
    private func openWorkoutOnWatch() {
        guard opensWorkout else { return }
        opensWorkout = false
        guard sessions.open != nil, HKHealthStore.isHealthDataAvailable(),
              UserDefaults.standard.bool(forKey: Self.healthKey) else { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        health.startWatchApp(with: configuration) { _, _ in }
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
        if self.workout.wasFinishedElsewhere(comparedTo: workout) { sessions.finish(at: .now) }
        self.workout = workout
        journal.confirm(applied)
        save()
        send(currentRest())
        if journal.pending.isEmpty { endBackground() }
    }

    /// A set or warm-up checked or unchecked on the page. Call before changing the timer, which sends the state.
    func noteLogged(_ key: String) {
        guard SessionLog.isSet(key) else { return }
        sessions.logged(key, id: UUID(), at: .now)
        save()
    }

    func noteUndone(_ key: String) {
        sessions.undone(key, at: .now)
        save()
    }

    func finishSession() {
        sessions.finish(at: .now)
        save()
    }

    /// Today's workout including events the page has not saved yet.
    var shownWorkout: Workout { state(rest: RestSession()).workout }

    // MARK: From the Watch, or the same kind of event from the Live Activity, notification or Shortcuts

    func receive(_ events: [WatchEvent]) {
        var next = state(rest: currentRest())
        let new = events.filter { journal.accept($0) }
        guard !new.isEmpty else { return }
        new.forEach { next.apply($0) }
        sessions = next.sessions ?? sessions
        save()
        if new.contains(where: { $0.kind.affectsWorkout }) {
            beginBackground()
            PageHost.load() // the app may have been started just for this, with no screen
        }
        setRest(next.rest) // also tells the page, which then saves any pending workout events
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

    private func handle(_ message: ReceivedMessage) async {
        let events = WatchMessage.decode([WatchEvent].self, from: message.values[WatchMessage.eventsKey]) ?? []
        #if DEBUG
        logger.info("handle watch msg hasReply=\(message.reply != nil) hasReq=\(message.values[WatchMessage.requestKey] != nil) events=\(events.count)")
        #endif
        lastFromWatch = events.last?.at ?? lastFromWatch
        if let health = message.values[WatchMessage.healthKey] as? Bool { UserDefaults.standard.set(health, forKey: Self.healthKey) }
        receive(events)
        if !events.isEmpty { await settleActivity() }
        if let reply = message.reply {
            reply(self.message(state(rest: currentRest())) ?? [:])
        } else if !events.isEmpty || message.values[WatchMessage.requestKey] != nil {
            resend()
        }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        #if DEBUG
        let active = state == .activated
        let paired = active && session.isPaired
        let installed = active && session.isWatchAppInstalled
        let reachable = active && session.isReachable
        let errText = error?.localizedDescription ?? "none"
        #endif
        Task { @MainActor in
            #if DEBUG
            logger.info("activated state=\(state.rawValue) paired=\(paired) installed=\(installed) reachable=\(reachable) err=\(errText, privacy: .public)")
            #endif
            resend()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in resend() } }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { Task { @MainActor in resend() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let received = ReceivedMessage(values: message, reply: replyHandler)
        Task { @MainActor in await handle(received) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let received = ReceivedMessage(values: message, reply: nil)
        Task { @MainActor in await handle(received) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
        let received = ReceivedMessage(values: info, reply: nil)
        Task { @MainActor in await handle(received) }
    }
}

/// Carries a message from WatchConnectivity's queue to the main actor; used once, there.
private struct ReceivedMessage: @unchecked Sendable {
    let values: [String: Any]
    let reply: (([String: Any]) -> Void)?
}
