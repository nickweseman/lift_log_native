import LiftLogCore
import UIKit

/// Owns the rest timer. Every change is saved, then sent to the Live Activity, the Watch and the web page.
@MainActor
final class RestController {
    static let shared = RestController()
    nonisolated static let didChange = Notification.Name("RestControllerDidChange")

    private(set) var session: RestSession
    private var droppedAbandonedSession = false
    private let activity = LiveActivityDriver()
    private let watch = WatchLink()
    private let notifier = RestNotifier()
    private var quick: QuickLog
    private var shownNext: NextSet?
    private var shownExerciseName: String?
    private var shownSetProgress: SetProgress?
    private var hapticTimer: Timer?
    private var zeroTimer: Timer?
    private var zeroBackgroundTask = UIBackgroundTaskIdentifier.invalid

    /// Testable hooks (default to UIApplication.shared) so IntentTests can verify background zero-crossing tasks.
    var isAppBackgrounded: () -> Bool = { UIApplication.shared.applicationState != .active }
    var beginZeroTask: (String, @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier = { name, expiration in
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expiration)
    }
    var endZeroTask: (UIBackgroundTaskIdentifier) -> Void = { UIApplication.shared.endBackgroundTask($0) }
    var hasZeroBackgroundTask: Bool { zeroBackgroundTask != .invalid }

    private static let storeKey = "restSession", quickKey = "quickLog"
    /// iOS grants ~25-30s of background task time; request it when entering background near zero so the
    /// Live Activity flips to `isOvertime = true` (red) right at 0:00 without waiting for lazy `staleDate`.
    private static let backgroundZeroWindow: TimeInterval = 35

    private init() {
        session = UserDefaults.standard.data(forKey: Self.storeKey)
            .flatMap { try? JSONDecoder().decode(RestSession.self, from: $0) } ?? RestSession()
        quick = UserDefaults.standard.data(forKey: Self.quickKey)
            .flatMap { try? JSONDecoder().decode(QuickLog.self, from: $0) } ?? QuickLog()
    }

    func activate() {
        RestCommands.togglePause = { [weak self] in self?.change { $0.togglePause(at: .now) } }
        RestCommands.extend = { [weak self] in self?.change { $0.extend(at: .now) } }
        RestCommands.log = { [weak self] exercise, set, side in _ = self?.log(exercise: exercise, set: set, side: side) }
        RestCommands.adjust = { [weak self] in self?.adjustReps(by: $0) }
        RestCommands.settle = { [weak self] in await self?.activity.settled() }
        notifier.activate()
        watch.onChange = { [weak self] in self?.notifyPage() }
        watch.currentRest = { [weak self] in self?.session ?? RestSession() }
        watch.setRest = { [weak self] rest in self?.change { $0 = rest } }
        watch.settleActivity = { [weak self] in await self?.activity.settled() }
        watch.activate()
        activity.onChange = { [weak self] in self?.notifyPage() }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endZeroBackgroundTask()
                self?.dropAbandonedIfNeeded()
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidEnterBackground() }
        }
        dropAbandonedIfNeeded()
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

    private func dropAbandonedIfNeeded() {
        change {
            if $0.dropIfAbandoned(at: .now) {
                self.droppedAbandonedSession = true
            }
        }
    }

    func change(_ body: (inout RestSession) -> Void) {
        body(&session)
        if session.current != nil || session.sessionStartedAt != nil || session.banked > 0 {
            droppedAbandonedSession = false
        }
        if let data = try? JSONEncoder().encode(session) { UserDefaults.standard.set(data, forKey: Self.storeKey) }
        showNext()
        watch.send(session)
        schedulePhaseUpdate()
        scheduleHaptic()
        notifyPage()
    }

    func setWorkout(_ workout: Workout, applied: Set<UUID>) {
        let previous = watch.shownWorkout
        watch.setWorkout(workout, applied: applied)
        let nextShown = watch.shownWorkout
        var reconciled = session
        let abandoned = reconciled.dropIfAbandoned(at: .now)
        let hasPendingStart = watch.journal.pending.contains { $0.kind == .log || $0.kind == .warmup }
        if !hasPendingStart {
            reconciled.reconcileWorkout(previous: previous, current: nextShown, at: .now)
        }
        if reconciled != session {
            change {
                if abandoned { self.droppedAbandonedSession = true }
                $0 = reconciled
            }
            return
        }
        if next != shownNext || currentExerciseName != shownExerciseName || currentSetProgress != shownSetProgress {
            showNext()
        }
    }

    func receiveWatchEvents(_ events: [WatchEvent]) {
        watch.receive(events)
    }

    // MARK: Live Activity, notification and Shortcuts

    var next: NextSet? { quick.next(in: watch.shownWorkout) }
    var hasOpenSession: Bool { session.hasOpenSession }
    var currentExerciseName: String? { watch.shownWorkout.activeExerciseName }
    var currentSetProgress: SetProgress? { watch.shownWorkout.activeSetProgress }

    /// A timer test logs nothing, so it offers no set.
    private func showNext() {
        if quick.forgetOldEdit(in: watch.shownWorkout) { saveQuick() }
        shownNext = next
        shownExerciseName = currentExerciseName
        shownSetProgress = currentSetProgress
        let isTest = session.current?.kind == .test
        let offered = isTest ? nil : shownNext
        let exerciseName = isTest ? nil : shownExerciseName
        let progress = isTest ? nil : shownSetProgress
        activity.show(session, next: offered, exerciseName: exerciseName, setProgress: progress)
        notifier.schedule(session.current, next: offered)
    }

    /// Same path as a set logged on the Watch: starts the rest now, and the page saves the set.
    @discardableResult
    func log(exercise: String? = nil, set: Int? = nil, side: Side? = nil, reps: Int? = nil) -> WatchEvent? {
        guard let event = quick.event(exercise: exercise, set: set, side: side, reps: reps, in: watch.shownWorkout, at: .now) else { return nil }
        watch.receive([event])
        return event
    }

    func adjustReps(by change: Int) {
        quick.adjust(by: change, in: watch.shownWorkout)
        saveQuick()
        if let (allowance, reps) = editedAllowanceForRunningRest() {
            self.change { $0.setAllowance(allowance, reps: reps) }
        } else {
            showNext()
        }
    }

    func setAllowanceConfig(setup: TimeInterval, perRep: TimeInterval) {
        Settings.allowanceSetup = setup
        Settings.allowancePerRep = perRep
        if let timer = session.current, timer.kind != .test,
           let reps = timer.allowanceReps ?? fallbackAllowanceReps(for: timer) {
            let seconds = Settings.allowance.seconds(forReps: reps)
            change { $0.setAllowance(seconds, reps: reps) }
        } else {
            showNext()
            watch.send(session)
            notifyPage()
        }
    }

    private func editedAllowanceForRunningRest() -> (TimeInterval, Int)? {
        guard let timer = session.current, timer.kind != .test else { return nil }
        let exerciseID: String?
        if timer.key.hasPrefix("set:") || timer.key.hasPrefix("warmup:") {
            let parts = timer.key.split(separator: ":")
            exerciseID = parts.count >= 2 ? String(parts[1]) : nil
        } else {
            exerciseID = watch.shownWorkout.current
        }
        if let next = self.next, exerciseID == nil || next.exercise == exerciseID {
            let reps = next.activeReps
            return (Settings.allowance.seconds(forReps: reps), reps)
        }
        return nil
    }

    /// Fallback rep basis for legacy timers persisted without `allowanceReps` (never switches an unedited rest to the next row).
    private func fallbackAllowanceReps(for timer: RestTimer) -> Int? {
        let parts = timer.key.split(separator: ":")
        if parts.count >= 3, let idx = Int(parts[2]), let ex = watch.shownWorkout.exercise(String(parts[1])) {
            let side = parts.count >= 4 ? Side(rawValue: String(parts[3])) : nil
            if parts[0] == "set", ex.sets.indices.contains(idx) {
                let row = ex.sets[idx]
                if let side { return side == .left ? (row.repsL ?? row.reps) : row.reps }
                return row.reps
            }
            if parts[0] == "warmup", ex.warmups.indices.contains(idx) {
                if ex.nextWarmupTarget == nil {
                    let firstSet = ex.next.row
                    let upcomingSide = firstSet.nextSide
                    return upcomingSide == .left ? (firstSet.repsL ?? firstSet.reps) : firstSet.reps
                }
                return ex.warmups[idx].effectiveReps
            }
        }
        return previousSetReps(for: watch.shownWorkout.currentExercise)
    }

    /// Previous-set proxy reps for an exercise (last logged working set, else Set 1 prefilled reps once warm-ups finish).
    private func previousSetReps(for exercise: Workout.Exercise?) -> Int? {
        guard let exercise else { return nil }
        if let last = exercise.sets.last(where: { $0.isComplete }) {
            return exercise.isSided ? (last.repsL ?? last.reps) : last.reps
        }
        if exercise.isSided, let partial = exercise.sets.first(where: { !$0.isComplete && ($0.isRDone || $0.isLDone) }) {
            return partial.isRDone ? (partial.repsL ?? partial.reps) : partial.reps
        }
        if exercise.nextWarmupTarget == nil {
            let firstSet = exercise.next.row
            return firstSet.nextSide == .left ? (firstSet.repsL ?? firstSet.reps) : firstSet.reps
        }
        if let lastWarmup = exercise.warmups.last(where: { $0.done || ($0.doneR == true) || ($0.doneL == true) }) {
            return lastWarmup.effectiveReps
        }
        return nil
    }

    private func saveQuick() {
        if let data = try? JSONEncoder().encode(quick) { UserDefaults.standard.set(data, forKey: Self.quickKey) }
    }

    /// Rest for the current exercise, or the given seconds. Returns the exercise's name.
    func startRest(seconds: TimeInterval?) async -> RestTimer? {
        let exercise = watch.shownWorkout.currentExercise
        guard let seconds = seconds ?? exercise?.restSeconds else { return nil }
        let reps: Int? = {
            if quick.hasEdit(in: watch.shownWorkout), let next = self.next,
               exercise == nil || next.exercise == exercise?.id {
                return next.activeReps
            }
            if let prev = previousSetReps(for: exercise) { return prev }
            if let next = self.next, exercise == nil || next.exercise == exercise?.id {
                return next.activeReps
            }
            return nil
        }()
        let allowance = reps.map { Settings.allowance.seconds(forReps: $0) } ?? 0
        change { $0.start(key: "shortcut", label: exercise?.name ?? "Rest", kind: .working,
                          seconds: seconds, allowanceSeconds: allowance, allowanceReps: reps, at: .now) }
        await activity.settled()
        return session.current
    }

    func setHaptics(_ on: Bool) {
        Settings.haptics = on
        showNext()
        watch.send(session)
    }

    /// Which session is open, for the Apple Health workout the Watch records.
    var sessions: SessionLog { watch.sessions }
    func noteLogged(_ key: String) { watch.noteLogged(key) }
    func noteUndone(_ key: String) { watch.noteUndone(key) }

    func finish() -> TimeInterval {
        finishSummary().overtime
    }

    func finishSummary(at now: Date = .now) -> (overtime: TimeInterval, startedAt: Date?) {
        watch.finishSession()
        droppedAbandonedSession = false
        var summary: (overtime: TimeInterval, startedAt: Date?) = (0, nil)
        change { summary = $0.finishSummary(at: now) }
        return summary
    }

    func resetSession(keepingStartedAt newStart: Date? = nil) {
        droppedAbandonedSession = false
        change { $0.reset(keepingStartedAt: newStart) }
    }

    // MARK: Phase-crossing Live Activity updates & Haptics (iOS allows haptics only while the app is open)

    /// Fires just after each phase boundary (`endsAt` for resting->allowance/overtime, then `overtimeStartsAt`
    /// for allowance->overtime) so ActivityKit receives a distinct `phase` ContentState and re-renders.
    /// Also requests background time when already in the background and the next boundary is within window.
    private func schedulePhaseUpdate() {
        zeroTimer?.invalidate()
        zeroTimer = nil
        guard let timer = session.current, let transition = timer.nextPhaseTransition(after: .now) else {
            endZeroBackgroundTask()
            return
        }
        let wait = transition.timeIntervalSinceNow
        guard wait > 0 else {
            endZeroBackgroundTask()
            return
        }
        let fireAt = transition.addingTimeInterval(0.05)
        let scheduled = Timer(fire: fireAt, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.showNext()
                Task { @MainActor [weak self] in
                    await self?.activity.settled()
                    self?.schedulePhaseUpdate()
                }
            }
        }
        RunLoop.main.add(scheduled, forMode: .common)
        zeroTimer = scheduled
        ensureZeroBackgroundTask(for: wait)
    }

    private func handleDidEnterBackground() {
        guard let timer = session.current, timer.pausedAt == nil else {
            endZeroBackgroundTask()
            return
        }
        guard let transition = timer.nextPhaseTransition(after: .now) else {
            showNext()
            endZeroBackgroundTask()
            return
        }
        let wait = transition.timeIntervalSinceNow
        if wait <= 0 {
            showNext()
            schedulePhaseUpdate()
            return
        }
        ensureZeroBackgroundTask(for: wait, forceBackground: true)
    }

    private func ensureZeroBackgroundTask(for wait: TimeInterval, forceBackground: Bool = false) {
        guard forceBackground || isAppBackgrounded() else {
            endZeroBackgroundTask()
            return
        }
        guard wait > 0, wait <= Self.backgroundZeroWindow else {
            endZeroBackgroundTask()
            return
        }
        let previous = zeroBackgroundTask
        let next = beginZeroTask("rest-overtime") { [weak self] in
            MainActor.assumeIsolated { self?.endZeroBackgroundTask() }
        }
        zeroBackgroundTask = next
        if previous != .invalid && previous != next {
            endZeroTask(previous)
        }
    }

    private func endZeroBackgroundTask() {
        guard zeroBackgroundTask != .invalid else { return }
        let task = zeroBackgroundTask
        zeroBackgroundTask = .invalid
        endZeroTask(task)
    }

    func tap() {
        if Settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    }

    private func scheduleHaptic() {
        hapticTimer?.invalidate()
        guard let mark = session.nextHapticMark(after: .now) else { return }
        let timer = Timer(fire: mark.at, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                // Late means the app was suspended at the mark: skip it.
                if Settings.haptics, UIApplication.shared.applicationState == .active, Date.now.timeIntervalSince(mark.at) < 2 {
                    switch mark.kind {
                    case .targetReached:
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(150))
                            if Settings.haptics, UIApplication.shared.applicationState == .active {
                                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            }
                        }
                    case .overtimeStarted:
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(180))
                            if Settings.haptics, UIApplication.shared.applicationState == .active {
                                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            }
                        }
                    case .overtimeRepeat:
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                    }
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
                "key": current.key, "label": current.label, "kind": current.kind.rawValue,
                "startedAt": ms(current.startedAt),
                "endsAt": ms(current.endsAt), "allowanceSeconds": current.allowanceSeconds,
            ]
            if let allowanceReps = current.allowanceReps { values["allowanceReps"] = allowanceReps }
            if let pausedAt = current.pausedAt { values["pausedAt"] = ms(pausedAt) }
            timer = values
        }
        var state: [String: Any] = [
            "timer": timer,
            "banked": session.banked,
            "sessionStartedAt": session.sessionStartedAt.map(ms) ?? NSNull(),
            "sessionAbandoned": droppedAbandonedSession,
            "haptics": Settings.haptics,
            "allowanceSetup": Settings.allowanceSetup,
            "allowancePerRep": Settings.allowancePerRep,
            "activityError": activity.problem ?? "",
            "watch": watch.status,
            "pending": watch.journal.pending.map { event in
                var values: [String: Any] = [
                    "id": event.id.uuidString, "at": ms(event.at), "kind": event.kind.rawValue, "exercise": event.exercise,
                ]
                values["set"] = event.set
                values["side"] = event.side?.rawValue
                values["reps"] = event.reps
                values["repsL"] = event.repsL
                values["undoes"] = event.undoes?.uuidString
                values["alertId"] = event.alertId
                return values
            },
        ]
        state["lastWatchEvent"] = watch.lastFromWatch.map(ms)
        return state
    }
}
