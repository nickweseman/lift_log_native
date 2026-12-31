import LiftLogCore
import UIKit

/// Owns the rest timer. Every change is saved, then sent to the Live Activity, the Watch and the web page.
@MainActor
final class RestController {
    static let shared = RestController()
    nonisolated static let didChange = Notification.Name("RestControllerDidChange")

    private(set) var session: RestSession
    private let activity = LiveActivityDriver()
    private let watch = WatchLink()
    private let notifier = RestNotifier()
    private var quick: QuickLog
    private var shownNext: NextSet?
    private var hapticTimer: Timer?

    private static let storeKey = "restSession", quickKey = "quickLog"

    private init() {
        session = UserDefaults.standard.data(forKey: Self.storeKey)
            .flatMap { try? JSONDecoder().decode(RestSession.self, from: $0) } ?? RestSession()
        quick = UserDefaults.standard.data(forKey: Self.quickKey)
            .flatMap { try? JSONDecoder().decode(QuickLog.self, from: $0) } ?? QuickLog()
    }

    func activate() {
        RestCommands.togglePause = { [weak self] in self?.change { $0.togglePause(at: .now) } }
        RestCommands.extend = { [weak self] in self?.change { $0.extend(at: .now) } }
        RestCommands.log = { [weak self] exercise, set in _ = self?.log(exercise: exercise, set: set) }
        RestCommands.adjust = { [weak self] in self?.adjustReps(by: $0) }
        RestCommands.settle = { [weak self] in await self?.activity.settled() }
        notifier.activate()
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
        showNext()
        watch.send(session)
        scheduleHaptic()
        notifyPage()
    }

    func setWorkout(_ workout: Workout, applied: Set<UUID>) {
        watch.setWorkout(workout, applied: applied)
        if next != shownNext { showNext() }
    }

    // MARK: Live Activity, notification and Shortcuts

    var next: NextSet? { quick.next(in: watch.shownWorkout) }

    /// A timer test logs nothing, so it offers no set.
    private func showNext() {
        if quick.forgetOldEdit(in: watch.shownWorkout) { saveQuick() }
        shownNext = next
        let offered = session.current?.kind == .test ? nil : shownNext
        activity.show(session, next: offered)
        notifier.schedule(session.current, next: offered)
    }

    /// Same path as a set logged on the Watch: starts the rest now, and the page saves the set.
    @discardableResult
    func log(exercise: String? = nil, set: Int? = nil, reps: Int? = nil) -> WatchEvent? {
        guard let event = quick.event(exercise: exercise, set: set, reps: reps, in: watch.shownWorkout, at: .now) else { return nil }
        watch.receive([event])
        return event
    }

    func adjustReps(by change: Int) {
        quick.adjust(by: change, in: watch.shownWorkout)
        saveQuick()
        showNext()
    }

    private func saveQuick() {
        if let data = try? JSONEncoder().encode(quick) { UserDefaults.standard.set(data, forKey: Self.quickKey) }
    }

    /// Rest for the current exercise, or the given seconds. Returns the exercise's name.
    func startRest(seconds: TimeInterval?) async -> RestTimer? {
        let exercise = watch.shownWorkout.currentExercise
        guard let seconds = seconds ?? exercise?.restSeconds else { return nil }
        change { $0.start(key: "shortcut", label: exercise?.name ?? "Rest", kind: .working, seconds: seconds, at: .now) }
        await activity.settled()
        return session.current
    }

    func setHaptics(_ on: Bool) {
        Settings.haptics = on
        showNext()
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
        state["lastWatchEvent"] = watch.lastFromWatch.map(ms)
        return state
    }
}
