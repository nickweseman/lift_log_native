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
                    Text(rest.displayName)
                        .font(.headline)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if rest.hasTimer {
                        rest.time
                            .font(.system(size: 34, weight: .bold))
                            .minimumScaleFactor(0.65)
                            .frame(maxWidth: 130, alignment: .trailing)
                    } else {
                        Text("Ready")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(rest.color)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        rest.total
                        RestControls(rest: rest)
                    }
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    if rest.isPaused {
                        Image(systemName: "pause.fill")
                            .font(.caption2)
                            .foregroundStyle(rest.color)
                    } else if !rest.hasTimer {
                        Image(systemName: "dumbbell.fill")
                            .font(.caption2)
                            .foregroundStyle(rest.color)
                    }
                    Text(rest.compactDisplayName)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let progress = rest.setProgress, progress.total > 0 {
                        SetProgressDots(progress: progress, tint: rest.color)
                            .layoutPriority(1)
                    }
                }
                .frame(maxWidth: 108, alignment: .leading)
            } compactTrailing: {
                if rest.hasTimer {
                    rest.time
                        .font(.body.weight(.semibold))
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: 58, alignment: .trailing)
                } else {
                    Text("Ready")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(rest.color)
                        .lineLimit(1)
                }
            } minimal: {
                if rest.hasTimer {
                    rest.time.font(.caption2.weight(.semibold)).minimumScaleFactor(0.6)
                } else {
                    Image(systemName: "dumbbell.fill").font(.caption2).foregroundStyle(rest.color)
                }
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
