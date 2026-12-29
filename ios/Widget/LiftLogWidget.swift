import ActivityKit
import LiftLogCore
import SwiftUI
import WidgetKit

@main
struct LiftLogWidgets: WidgetBundle {
    var body: some Widget { RestLiveActivity() }
}

struct RestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestActivityAttributes.self) { context in
            let rest = RestFace(context.state, isStale: context.isStale)
            RestActivityView(rest: rest)
                .activityBackgroundTint(rest.background)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let rest = RestFace(context.state, isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(rest.timer.label).font(.headline).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    rest.time.font(.system(size: 34, weight: .bold)).frame(maxWidth: 130)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        rest.total
                        RestControls(rest: rest)
                    }
                }
            } compactLeading: {
                Image(systemName: rest.isPaused ? "pause.fill" : "timer").foregroundStyle(rest.color)
            } compactTrailing: {
                rest.time.font(.body.weight(.semibold)).frame(maxWidth: 58)
            } minimal: {
                rest.time.font(.caption2.weight(.semibold)).minimumScaleFactor(0.6)
            }
            .keylineTint(rest.color)
        }
        .supplementalActivityFamilies([.small]) // Apple Watch Smart Stack
    }
}

private struct RestActivityView: View {
    @Environment(\.activityFamily) private var family
    let rest: RestFace

    var body: some View {
        if family == .small { SmartStackRest(rest: rest) } else { LockScreenRest(rest: rest) }
    }
}
