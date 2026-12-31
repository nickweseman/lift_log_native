import LiftLogCore
import SwiftUI
import WidgetKit

@main
struct LiftLogComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LiftLog", provider: Provider()) { entry in
            FamilyView(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Lift Log")
        .description("Rest timer and current exercise.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryCorner, .accessoryInline])
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { ComplicationEntry(date: .now, state: nil) }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(ComplicationEntry(date: .now, state: ComplicationStore.load()))
    }

    /// Entries for now, target zero (green -> amber allowance or red), overtime start (amber -> red),
    /// and giving up on a forgotten rest. The app asks for a new timeline whenever something changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let state = ComplicationStore.load()
        var dates = [Date.now]
        if let rest = state?.rest, rest.pausedAt == nil {
            var transitions = [rest.endsAt]
            if rest.allowanceSeconds > 0 { transitions.append(rest.overtimeStartsAt) }
            transitions.append(rest.overtimeStartsAt.addingTimeInterval(RestSession.abandonedAfter + 1))
            dates += transitions.filter { $0 > .now }
        }
        completion(Timeline(entries: dates.map { ComplicationEntry(date: $0, state: state) }, policy: .never))
    }
}

struct FamilyView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ComplicationEntry

    var body: some View {
        switch family {
        case .accessoryRectangular: ComplicationView.Rectangular(entry: entry)
        case .accessoryCorner:
            Image(systemName: ComplicationView.icon).font(.title3).widgetLabel {
                if entry.rest == nil { Text(entry.state?.exercise ?? "Lift Log") } else { entry.time.foregroundStyle(entry.color) }
            }
        case .accessoryInline:
            if entry.rest == nil {
                Label(entry.state?.exercise ?? "Lift Log", systemImage: ComplicationView.icon)
            } else {
                HStack { Image(systemName: "timer"); entry.time }
            }
        default: ComplicationView.Circular(entry: entry)
        }
    }
}
