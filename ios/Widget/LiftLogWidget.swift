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
            LockScreenRest(rest: RestFace(context))
                .activityBackgroundTint(RestFace(context).isOver ? Color(red: 0.23, green: 0.07, blue: 0.08) : .black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let rest = RestFace(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(rest.timer.label).font(.headline).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    rest.time.font(.system(size: 34, weight: .bold)).frame(maxWidth: 130)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        rest.total
                        Spacer()
                        RestButtons(paused: rest.timer.pausedAt != nil)
                    }
                }
            } compactLeading: {
                Image(systemName: rest.timer.pausedAt == nil ? "timer" : "pause.fill").foregroundStyle(rest.color)
            } compactTrailing: {
                rest.time.font(.body.weight(.semibold)).frame(maxWidth: 58)
            } minimal: {
                rest.time.font(.caption2.weight(.semibold)).minimumScaleFactor(0.6)
            }
            .keylineTint(rest.color)
        }
    }
}

/// How the flip at zero works without waking the app:
/// - `Text(date, style: .timer)` is drawn by the system: down to the date, then up from it.
/// - the content goes stale exactly at zero, which makes the system redraw this view, now red.
struct RestFace {
    let timer: RestTimer
    let banked: TimeInterval
    let isOver: Bool

    init(_ context: ActivityViewContext<RestActivityAttributes>) {
        timer = context.state.timer
        banked = context.state.banked
        isOver = timer.isOver(at: .now) || (context.isStale && timer.pausedAt == nil)
    }

    var color: Color { isOver ? Color(red: 1, green: 0.35, blue: 0.37) : Color(red: 0.73, green: 0.98, blue: 0.47) }

    var time: some View {
        Group {
            if let pausedAt = timer.pausedAt {
                Text((isOver ? "+" : "")
                    + clockText(isOver ? timer.overtime(at: pausedAt) : timer.remaining(at: pausedAt).rounded(.up)))
            } else {
                Text(timer.endsAt, style: .timer)
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .foregroundStyle(color)
    }

    /// Session overtime, small. While a working rest is over it counts up along with it.
    var total: some View {
        HStack(spacing: 4) {
            Text("Session overtime")
            if isOver, timer.kind == .working, timer.pausedAt == nil {
                Text(timer.endsAt.addingTimeInterval(-banked), style: .timer).frame(maxWidth: 60, alignment: .leading)
            } else {
                Text(clockText(banked + (timer.kind == .working ? timer.pausedAt.map(timer.overtime) ?? 0 : 0)))
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

struct LockScreenRest: View {
    let rest: RestFace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading) {
                    Text(rest.timer.label).font(.headline).lineLimit(2)
                    Text(status).font(.caption).foregroundStyle(rest.color)
                }
                Spacer()
                rest.time.font(.system(size: 44, weight: .bold)).frame(maxWidth: 170, alignment: .trailing)
            }
            HStack {
                rest.total
                Spacer()
                RestButtons(paused: rest.timer.pausedAt != nil)
            }
        }
        .foregroundStyle(.white)
        .padding()
    }

    private var status: String {
        if rest.timer.pausedAt != nil { return "Paused" }
        if rest.isOver { return "OVERTIME" }
        return rest.timer.kind == .warmup ? "Warm-up rest" : "Rest"
    }
}

struct RestButtons: View {
    let paused: Bool

    var body: some View {
        HStack {
            Button(intent: TogglePauseIntent()) { Text(paused ? "Resume" : "Pause") }
            Button(intent: ExtendRestIntent()) { Text("+30s") }
        }
        .font(.caption.weight(.semibold))
        .tint(.white)
    }
}
