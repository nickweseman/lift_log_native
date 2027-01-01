import ActivityKit
import Foundation
import LiftLogCore

/// Keeps one Live Activity matching the open, unfinished workout session (or standalone timer test):
/// started as soon as a session opens or a rest begins while the app is open (or from a LiveActivityIntent),
/// held at maximum `relevanceScore` across countdown, allowance, overtime, paused, and no-timer gaps between
/// sets/exercises, and ended immediately when the session is finished or closed.
@MainActor
final class LiveActivityDriver {
    var onChange: () -> Void = {}
    private(set) var problem: String? {
        didSet { if problem != oldValue { onChange() } }
    }

    private var last: Task<Void, Never>?

    /// Updates run one after another, so an older one can never land last.
    func show(_ session: RestSession, next: NextSet?, exerciseName: String? = nil, setProgress: SetProgress? = nil) {
        let previous = last
        last = Task {
            await previous?.value
            await apply(session, next, exerciseName: exerciseName, setProgress: setProgress)
        }
    }

    /// Returns once everything shown so far has been handed to iOS.
    func settled() async { await last?.value }

    static func makeContent(
        for session: RestSession,
        next: NextSet?,
        exerciseName: String? = nil,
        setProgress: SetProgress? = nil,
        at now: Date = .now
    ) -> ActivityContent<RestActivityAttributes.ContentState>? {
        let timer = session.current
        guard timer != nil || session.hasOpenSession else { return nil }
        // `phase` makes each phase-crossing ContentState distinct so ActivityKit always re-renders
        // green -> amber (allowance) -> red (overtime) when updated at each boundary or on wake.
        // `staleDate` is set to the next boundary as a secondary hint for longer suspended rests.
        let phase = timer?.phase(at: now) ?? .resting
        let staleDate = timer?.nextPhaseTransition(after: now)
        let resolvedName: String? = timer?.kind == .test ? nil : (exerciseName ?? next?.name)
        let resolvedProgress: SetProgress? = timer?.kind == .test ? nil : setProgress
        return ActivityContent(
            state: RestActivityAttributes.ContentState(
                timer: timer,
                banked: session.banked,
                next: next,
                phase: phase,
                exerciseName: resolvedName,
                setProgress: resolvedProgress
            ),
            staleDate: staleDate,
            relevanceScore: session.activityRelevanceScore
        )
    }

    private func apply(_ session: RestSession, _ next: NextSet?, exerciseName: String?, setProgress: SetProgress?) async {
        typealias RestActivity = Activity<RestActivityAttributes>
        let live = RestActivity.activities.first { $0.activityState == .active || $0.activityState == .stale }
        guard let content = Self.makeContent(for: session, next: next, exerciseName: exerciseName, setProgress: setProgress) else {
            for activity in RestActivity.activities {
                let closed = ActivityContent(
                    state: activity.content.state,
                    staleDate: nil,
                    relevanceScore: RestSession.ActivityRelevance.closed
                )
                await activity.end(closed, dismissalPolicy: .immediate)
            }
            return
        }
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
