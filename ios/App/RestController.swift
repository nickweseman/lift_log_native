import LiftLogCore
import UIKit

/// Owns the rest timer. Every change is saved, then sent to the Live Activity, the Watch and the web page.
@MainActor
final class RestController {
    static let shared = RestController()
    static let didChange = Notification.Name("RestControllerDidChange")

    private(set) var session: RestSession
    private let activity = LiveActivityDriver()
    private let watch = WatchLink()
    private var hapticTimer: Timer?

    private static let storeKey = "restSession"

    private init() {
        session = UserDefaults.standard.data(forKey: Self.storeKey)
            .flatMap { try? JSONDecoder().decode(RestSession.self, from: $0) } ?? RestSession()
    }

    func activate() {
        RestCommands.togglePause = { [weak self] in self?.change { $0.togglePause(at: .now) } }
        RestCommands.extend = { [weak self] in self?.change { $0.extend(at: .now) } }
        watch.onChange = { [weak self] in self?.notifyPage() }
        watch.currentRest = { [weak self] in self?.session ?? RestSession() }
        watch.setRest = { [weak self] rest in self?.change { $0 = rest } }
        watch.activate()
        activity.onChange = { [weak self] in self?.notifyPage() }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.change { $0.dropIfAbandoned(at: .now) } }
        }
        change { $0.dropIfAbandoned(at: .now) }
        #if DEBUG
        logFromWatchForTest()
        #endif
    }

    #if DEBUG
    /// UI test: a set logged on the Watch while this app is in the background.
    private func logFromWatchForTest() {
        guard let exercise = ProcessInfo.processInfo.environment["LIFTLOG_TEST_WATCH_LOG"] else { return }
        let time = UIApplication.shared.beginBackgroundTask()
        Task {
            try? await Task.sleep(for: .seconds(12))
            watch.receive([WatchEvent(at: .now, kind: .log, exercise: exercise, set: 0, reps: 13)])
            UIApplication.shared.endBackgroundTask(time)
        }
    }
    #endif

    func change(_ body: (inout RestSession) -> Void) {
        body(&session)
        if let data = try? JSONEncoder().encode(session) { UserDefaults.standard.set(data, forKey: Self.storeKey) }
        activity.show(session)
        watch.send(session)
        scheduleHaptic()
        notifyPage()
    }

    func setWorkout(_ workout: Workout, applied: Set<UUID>) {
        watch.setWorkout(workout, applied: applied)
    }

    func setHaptics(_ on: Bool) {
        Settings.haptics = on
        watch.send(session)
    }

    func finish() -> TimeInterval {
        var total: TimeInterval = 0
        change { total = $0.finish() }
        return total
    }

    // MARK: Haptics (iOS allows them only while the app is open)

    func tap() {
        if Settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    }

    private func scheduleHaptic() {
        hapticTimer?.invalidate()
        guard let mark = session.nextMark(after: .now) else { return }
        let timer = Timer(fire: mark, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                // Late means the app was suspended at the mark: skip it.
                if Settings.haptics, UIApplication.shared.applicationState == .active, Date.now.timeIntervalSince(mark) < 2 {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
                self?.scheduleHaptic()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hapticTimer = timer
    }

    // MARK: State for the web page (see web/native/native-ui.js)

    private func notifyPage() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    var webState: [String: Any] {
        let ms = { (date: Date) in (date.timeIntervalSince1970 * 1000).rounded() }
        var timer: Any = NSNull()
        if let current = session.current {
            var values: [String: Any] = [
                "key": current.key, "label": current.label, "kind": current.kind.rawValue, "endsAt": ms(current.endsAt),
            ]
            if let pausedAt = current.pausedAt { values["pausedAt"] = ms(pausedAt) }
            timer = values
        }
        var state: [String: Any] = [
            "timer": timer,
            "banked": session.banked,
            "haptics": Settings.haptics,
            "activityError": activity.problem ?? "",
            "watch": watch.status,
            "pending": watch.journal.pending.map { event in
                var values: [String: Any] = [
                    "id": event.id.uuidString, "at": ms(event.at), "kind": event.kind.rawValue, "exercise": event.exercise,
                ]
                values["set"] = event.set
                values["reps"] = event.reps
                values["repsL"] = event.repsL
                values["undoes"] = event.undoes?.uuidString
                return values
            },
        ]
        state["lastWatchEvent"] = watch.journal.lastAt.map(ms)
        return state
    }
}
