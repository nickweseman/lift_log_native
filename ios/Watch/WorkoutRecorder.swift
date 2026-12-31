import HealthKit
import LiftLogCore
import SwiftUI
import WatchKit

/// Runs one Apple Health strength workout per Lift Log session and publishes the live heart rate. When to start,
/// save or discard is decided in Core (WorkoutTracker). Without Health access, or when the signing tool left out
/// the HealthKit entitlement, nothing starts and the rest of the app works as before.
@MainActor
final class WorkoutRecorder: NSObject, ObservableObject {
    static let shared = WorkoutRecorder()

    enum Access { case unknown, allowed, off, unavailable }

    @Published private(set) var access = Access.unknown
    @Published private(set) var isRunning = false
    @Published private(set) var heartRate: HeartRate?
    @Published private(set) var problem: String?
    /// The haptics need no extended session of their own while a workout keeps the app running.
    var onRunningChange: () -> Void = {}

    private let store = HKHealthStore()
    private var tracker = WorkoutTracker() { didSet { if tracker != oldValue { save() } } }
    private var log = SessionLog()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var endAt: Date?
    /// The phone launched this app for a workout, so one may start with the screen off.
    private var isWoken = false
    private var isReady = false, isStarting = false, isAsking = false, wasAsked = false, isSaving = false

    private static let trackerKey = "healthWorkout"
    private static let heartRateType = HKQuantityType(.heartRate), energyType = HKQuantityType(.activeEnergyBurned)

    /// Reconnects to a workout still running from before a crash or relaunch.
    func activate() {
        if let data = UserDefaults.standard.data(forKey: Self.trackerKey),
           let saved = try? JSONDecoder().decode(WorkoutTracker.self, from: data) { tracker = saved }
        guard HKHealthStore.isHealthDataAvailable() else {
            access = .unavailable
            return
        }
        readAccess()
        store.recoverActiveWorkoutSession { [weak self] recovered, _ in
            Task { @MainActor in self?.recovered(recovered) }
        }
    }

    private func recovered(_ recovered: HKWorkoutSession?) {
        let isOurs = tracker.running != nil
        tracker.relaunched(recovered: recovered != nil)
        isReady = true
        if let recovered {
            attach(recovered)
            if isOurs {
                setRunning(true)
            } else {
                discard() // belongs to no session
            }
        }
        step()
    }

    func update(_ sessions: SessionLog) {
        log = sessions
        step()
    }

    func becameActive() {
        readAccess()
        step()
    }

    /// The phone asked for a workout (a set was logged there with this app closed).
    func wake() {
        isWoken = true
        step()
    }

    // MARK: Steps

    private func step() {
        guard isReady, !isStarting, !isSaving else { return }
        switch tracker.step(log, now: .now) {
        case let .start(id, date): start(id, at: date)
        case let .save(date): finish(at: date)
        case .discard: discard()
        case nil: break
        }
    }

    private func start(_ id: UUID, at date: Date) {
        guard isWoken || WKApplication.shared().applicationState == .active else { return }
        guard access == .allowed else { return ask() }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        do {
            let session = try HKWorkoutSession(healthStore: store, configuration: configuration)
            attach(session)
            isStarting = true
            isWoken = false
            problem = nil
            tracker.started(id)
            let begin = min(date, .now)
            session.startActivity(with: begin)
            builder?.beginCollection(withStart: begin) { [weak self] ok, _ in
                Task { @MainActor in self?.began(ok, session) }
            }
        } catch {
            problem = "Heart rate did not start"
        }
    }

    private func began(_ ok: Bool, _ started: HKWorkoutSession) {
        guard started === session else { return }
        isStarting = false
        guard ok else { return startFailed() }
        setRunning(true)
        step() // it may have been finished or undone meanwhile
    }

    /// Tried again when the app is next opened.
    private func startFailed() {
        let failed = (session, builder)
        detach()
        failed.1?.discardWorkout()
        failed.0?.end()
        tracker.startFailed()
        problem = "Heart rate did not start"
    }

    private func finish(at date: Date) {
        guard let session else { return tracker.close() }
        tracker.ending()
        endAt = date
        if session.state == .stopped || session.state == .ended { save(at: date) } else { session.stopActivity(with: date) }
    }

    /// Called once the session has stopped, by us or by watchOS.
    private func save(at date: Date) {
        guard !isSaving, let session, let builder else { return }
        isSaving = true
        tracker.ending()
        let id = tracker.running?.id
        let end = max(endAt ?? date, (builder.startDate ?? date).addingTimeInterval(1))
        Task {
            // The same identifier again would replace the workout in Health, not add a second one.
            if let id {
                try? await builder.addMetadata([HKMetadataKeySyncIdentifier: "liftlog-\(id.uuidString)", HKMetadataKeySyncVersion: 1])
            }
            do {
                try await builder.endCollection(at: end)
                _ = try await builder.finishWorkout()
            } catch {
                problem = "Workout not saved to Health"
            }
            session.end()
            tracker.close()
            detach()
            step()
        }
    }

    private func discard() {
        let dropped = (session, builder)
        tracker.close()
        detach()
        dropped.1?.discardWorkout()
        dropped.0?.end()
    }

    private func attach(_ session: HKWorkoutSession) {
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: session.workoutConfiguration)
        session.delegate = self
        builder.delegate = self
        self.session = session
        self.builder = builder
    }

    private func detach() {
        session?.delegate = nil
        builder?.delegate = nil
        session = nil
        builder = nil
        endAt = nil
        heartRate = nil
        isStarting = false
        isSaving = false
        setRunning(false)
    }

    private func setRunning(_ running: Bool) {
        guard running != isRunning else { return }
        isRunning = running
        onRunningChange()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(tracker), forKey: Self.trackerKey)
    }

    // MARK: Permission

    private func readAccess() {
        guard access != .unavailable else { return }
        // Health never tells an app that reading was refused; then the heart rate just stays "--".
        switch store.authorizationStatus(for: HKObjectType.workoutType()) {
        case .sharingAuthorized: access = .allowed
        case .sharingDenied: access = .off
        default: access = .unknown
        }
    }

    /// Asked when the first session starts. Health shows its sheet only until it is answered, and this asks at
    /// most once per launch.
    private func ask() {
        guard access == .unknown, !wasAsked, !isAsking, WKApplication.shared().applicationState == .active else { return }
        isAsking = true
        wasAsked = true
        let types: Set<HKSampleType> = [HKObjectType.workoutType(), Self.heartRateType, Self.energyType]
        store.requestAuthorization(toShare: types, read: types) { [weak self] ok, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isAsking = false
                if ok { self.readAccess() } else { self.access = .unavailable }
                self.step()
            }
        }
    }

    // MARK: Text for the screens

    /// At the end of the exercise list, where it can be looked up but never interrupts.
    var status: String {
        if let problem { return problem }
        if isRunning { return "Recording to Apple Health" }
        switch access {
        case .unknown: return "Apple Health: asks at the first set"
        case .allowed: return "Apple Health: on"
        case .off: return "Apple Health: off in Settings"
        case .unavailable: return "Apple Health: not available in this install"
        }
    }

    #if DEBUG
    func showDemo(_ bpm: Double?) {
        access = .allowed
        isRunning = true
        heartRate = bpm.map { HeartRate(bpm: $0, at: .distantFuture) }
    }
    #endif
}

extension WorkoutRecorder: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        guard toState == .stopped || toState == .ended else { return }
        Task { @MainActor in
            guard workoutSession === session else { return }
            save(at: date)
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard workoutSession === session else { return }
            if isRunning { save(at: .now) } else { startFailed() }
        }
    }
}

extension WorkoutRecorder: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let type = HKQuantityType(.heartRate)
        guard collectedTypes.contains(type), let statistics = workoutBuilder.statistics(for: type),
              let bpm = statistics.mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute())),
              let at = statistics.mostRecentQuantityDateInterval()?.end else { return }
        Task { @MainActor in
            guard workoutBuilder === builder else { return }
            heartRate = HeartRate(bpm: bpm, at: at)
            step() // ends a session forgotten hours ago even if nothing else happens
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

/// Small and gray beside the set's weight, so the rest timer stays dominant. Nothing at all without a workout.
struct HeartRateLabel: View {
    @EnvironmentObject private var recorder: WorkoutRecorder

    var body: some View {
        if recorder.isRunning {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let text = HeartRate.text(recorder.heartRate, at: max(context.date, .now))
                HStack(spacing: 2) {
                    Image(systemName: "heart.fill").font(.caption2)
                    Text(text).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text == "--" ? "Heart rate, waiting" : "Heart rate \(text)")
            }
            .font(.footnote).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }
}
