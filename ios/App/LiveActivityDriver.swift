import ActivityKit
import Foundation
import LiftLogCore

/// Keeps one Live Activity matching the session: started on the first rest (iOS allows starting only while
/// the app is open), updated for each one after, ended when no rest is running.
@MainActor
final class LiveActivityDriver {
    var onChange: () -> Void = {}
    private(set) var problem: String? {
        didSet { if problem != oldValue { onChange() } }
    }

    private var last: Task<Void, Never>?

    /// Updates run one after another, so an older one can never land last.
    func show(_ session: RestSession, next: NextSet?) {
        let previous = last
        last = Task {
            await previous?.value
            await apply(session, next)
        }
    }

    /// Returns once everything shown so far has been handed to iOS.
    func settled() async { await last?.value }

    private func apply(_ session: RestSession, _ next: NextSet?) async {
        typealias RestActivity = Activity<RestActivityAttributes>
        let live = RestActivity.activities.first { $0.activityState == .active || $0.activityState == .stale }
        guard let timer = session.current else {
            for activity in RestActivity.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        // `phase` makes each phase-crossing ContentState distinct so ActivityKit always re-renders
        // green -> amber (allowance) -> red (overtime) when updated at each boundary or on wake.
        // `staleDate` is set to the next boundary as a secondary hint for longer suspended rests.
        let now = Date.now
        let phase = timer.phase(at: now)
        let staleDate = timer.nextPhaseTransition(after: now)
        let content = ActivityContent(
            state: RestActivityAttributes.ContentState(timer: timer, banked: session.banked, next: next, phase: phase),
            staleDate: staleDate
        )
        if let live {
            await live.update(content)
            problem = nil
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                _ = try RestActivity.request(attributes: RestActivityAttributes(), content: content, pushType: nil)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        } else {
            problem = "Turned off in iOS Settings → Lift Log → Live Activities"
        }
    }
}
