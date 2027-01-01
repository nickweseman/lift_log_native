import Foundation
import LiftLogCore
#if DEBUG
import os
#endif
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
    private var isActive = true
    private var retryTask: Task<Void, Never>?
    private var lastAlertID: String?
    #if DEBUG
    private let logger = Logger(subsystem: "com.nickweseman.liftlog", category: "watch")
    var confirmedState: PhoneState { phone }
    #endif

    private static let phoneKey = "phoneState", outboxKey = "outbox"

    func activate() {
        #if DEBUG
        if let demo = ProcessInfo.processInfo.environment["LIFTLOG_DEMO"] {
            isDemo = true
            state = .demo(demo)
            WorkoutRecorder.shared.showDemo(demo == "warmup" ? nil : 128)
            return
        }
        #endif
        let saved = { (key: String) in UserDefaults.standard.data(forKey: key) }
        phone = WatchMessage.decode(PhoneState.self, from: saved(Self.phoneKey)) ?? PhoneState()
        outbox = WatchMessage.decode([WatchEvent].self, from: saved(Self.outboxKey)) ?? []
        WorkoutRecorder.shared.onRunningChange = { [weak self] in
            guard let self else { return }
            haptics.update(state.rest, on: state.haptics)
        }
        WorkoutRecorder.shared.activate()
        refresh()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func becameActive() {
        guard !isDemo else { return }
        isActive = true
        WorkoutRecorder.shared.becameActive()
        haptics.update(state.rest, on: state.haptics)
        if WCSession.default.activationState == .activated {
            receive(WCSession.default.receivedApplicationContext)
            sync()
        }
    }

    /// The phone opened this app for a workout, perhaps with the screen off. Its state may already be here.
    func wakeForWorkout() {
        guard !isDemo else { return }
        WorkoutRecorder.shared.wake()
        guard WCSession.default.activationState == .activated else { return } // else activation does this
        receive(WCSession.default.receivedApplicationContext)
        sync()
    }

    func willResignActive() {
        isActive = false
        retryTask?.cancel()
        retryTask = nil
    }

    // MARK: Taps

    func log(_ exercise: Workout.Exercise, set: Int, reps: Int?, repsL: Int?, side: Side? = nil) {
        post(WatchEvent(at: .now, kind: .log, exercise: exercise.id, set: set, side: side, reps: reps, repsL: repsL), haptic: .success)
    }

    func warmup(_ exercise: Workout.Exercise, step: Int, side: Side? = nil) {
        post(WatchEvent(at: .now, kind: .warmup, exercise: exercise.id, set: step, side: side), haptic: .success)
    }

    func undoWarmup(_ exercise: Workout.Exercise, step: Int, side: Side? = nil) {
        post(WatchEvent(at: .now, kind: .undoWarmup, exercise: exercise.id, set: step, side: side), haptic: .click)
    }

    func undo(_ last: Workout.LoggedSet) {
        post(WatchEvent(at: .now, kind: .undo, exercise: last.exercise, set: last.set, side: last.side, undoes: last.event), haptic: .click)
    }

    func pick(_ exercise: Workout.Exercise) {
        guard state.workout.current != exercise.id else { return }
        post(WatchEvent(at: .now, kind: .pick, exercise: exercise.id), haptic: .click)
    }

    func dismissAlert(_ id: String) {
        post(WatchEvent(at: .now, kind: .dismissAlert, alertId: id), haptic: .click)
    }

    func togglePause() {
        guard let timer = state.rest.current else { return }
        post(
            WatchEvent(at: .now, kind: .togglePause, exercise: state.workout.current ?? "",
                       restKey: timer.key, paused: timer.pausedAt == nil),
            haptic: .click
        )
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
        guard WCSession.default.activationState == .activated else { return }
        let waiting = outbox
        var message: [String: Any] = [WatchMessage.requestKey: "state",
                                      WatchMessage.healthKey: WorkoutRecorder.shared.access == .allowed]
        message[WatchMessage.eventsKey] = waiting.isEmpty ? nil : WatchMessage.encode(waiting)
        #if DEBUG
        logger.info("sync reachable=\(WCSession.default.isReachable) outbox=\(waiting.count) exercises=\(self.state.workout.exercises.count)")
        #endif
        WCSession.default.sendMessage(message, replyHandler: { [weak self] reply in
            self?.receive(reply)
        }, errorHandler: { [weak self] error in
            #if DEBUG
            let errText = error.localizedDescription
            #endif
            Task { @MainActor in
                #if DEBUG
                self?.logger.info("sync failed: \(errText, privacy: .public)")
                #endif
                self?.handleSyncFailure()
            }
        })
    }

    /// Falls back to queued delivery and schedules a retry while the app is open and still waiting for state or confirmation.
    private func handleSyncFailure() {
        if !outbox.isEmpty {
            sendLater()
        } else if state.workout.exercises.isEmpty, WCSession.default.outstandingUserInfoTransfers.isEmpty {
            WCSession.default.transferUserInfo([WatchMessage.requestKey: "state"])
        }
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard isActive, retryTask == nil, state.workout.exercises.isEmpty || !outbox.isEmpty else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            guard self.isActive, !self.isDemo, self.state.workout.exercises.isEmpty || !self.outbox.isEmpty else { return }
            if WCSession.default.activationState == .activated {
                self.receive(WCSession.default.receivedApplicationContext)
                self.sync()
            }
        }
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
            #if DEBUG
            let cur = next.workout.currentExercise
            let wuDone = cur?.completedWarmups ?? 0
            let wuTotal = cur?.warmups.count ?? 0
            logger.info("received exercises=\(next.workout.exercises.count) handled=\(next.handled.count) outbox=\(self.outbox.count) wu=\(wuDone)/\(wuTotal) logged=\(cur?.loggedCount ?? 0)")
            #endif
            refresh()
            if !phone.workout.exercises.isEmpty && outbox.isEmpty {
                retryTask?.cancel()
                retryTask = nil
            } else {
                scheduleRetry()
            }
        }
    }

    private func refresh() {
        let next = isDemo ? state.applying(outbox) : phone.applying(outbox)
        if next != state { state = next }
        if let alert = state.workout.alert, alert.id != lastAlertID {
            lastAlertID = alert.id
            if state.haptics, !isDemo {
                WKInterfaceDevice.current().play(alert.tone == .positive ? .success : .directionDown)
            }
        } else if state.workout.alert == nil {
            lastAlertID = nil
        }
        guard !isDemo else { return }
        UserDefaults.standard.set(WatchMessage.encode(phone), forKey: Self.phoneKey)
        UserDefaults.standard.set(WatchMessage.encode(outbox), forKey: Self.outboxKey)
        WorkoutRecorder.shared.update(state.sessions ?? SessionLog())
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
        #if DEBUG
        let reachable = state == .activated && session.isReachable
        let errText = error?.localizedDescription ?? "none"
        #endif
        Task { @MainActor in
            #if DEBUG
            logger.info("activated state=\(state.rawValue) reachable=\(reachable) err=\(errText, privacy: .public)")
            #endif
            sync()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in sync() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) { receive(userInfo) }
}
