import LiftLogCore
import WatchKit

/// Taps the wrist at green->yellow (target reached), yellow->red (allowance exhausted), and every 30s
/// in red overtime until logged, paused, or stopped. watchOS suspends an app when the wrist drops, so
/// a "physical therapy" extended session (WKBackgroundModes in project.yml) keeps this one running while a
/// rest runs. watchOS allows starting it only with the app on screen, and ends it after an hour; the next
/// logged set starts a new one. While an Apple Health workout runs (WorkoutRecorder), that keeps the app running
/// instead, however the rest was started. Without one, a rest started on the phone with this app closed gives no tap.
@MainActor
final class RestHaptics: NSObject {
    private var runtime: WKExtendedRuntimeSession?
    private var timer: Timer?
    private var rest = RestSession()

    func update(_ rest: RestSession, on: Bool) {
        self.rest = rest
        timer?.invalidate()
        guard on, rest.current != nil else {
            runtime?.invalidate()
            runtime = nil
            return
        }
        if WorkoutRecorder.shared.isRunning {
            runtime?.invalidate()
            runtime = nil
        } else {
            stayAwake()
        }
        schedule()
    }

    private func stayAwake() {
        guard WKApplication.shared().applicationState == .active, runtime == nil || runtime?.state == .invalid else { return }
        let session = WKExtendedRuntimeSession()
        session.delegate = self
        session.start()
        runtime = session
    }

    private func schedule() {
        guard let mark = rest.nextHapticMark(after: .now) else { return }
        let timer = Timer(fire: mark.at, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                // Late means the app was asleep at the mark: skip it.
                if Date.now.timeIntervalSince(mark.at) < 2 {
                    let haptic: WKHapticType = switch mark.kind {
                    case .targetReached: .notification
                    case .overtimeStarted: .failure
                    case .overtimeRepeat: .retry
                    }
                    WKInterfaceDevice.current().play(haptic)
                }
                self?.schedule()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

extension RestHaptics: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ session: WKExtendedRuntimeSession) {}
    nonisolated func extendedRuntimeSessionWillExpire(_ session: WKExtendedRuntimeSession) {}
    nonisolated func extendedRuntimeSession(_ session: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason, error: Error?) {}
}
