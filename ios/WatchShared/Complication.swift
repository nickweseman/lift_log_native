import Foundation
import LiftLogCore
import SwiftUI
import WidgetKit

/// Compiled into the Watch app (which saves the state) and the complication (which shows it).
enum ComplicationStore {
    /// nil when the app was signed without its App Group. The complication then only opens the app.
    private static var file: URL? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: ComplicationState.appGroup(bundleID: id))?
            .appendingPathComponent("complication.json")
    }

    static func load() -> ComplicationState? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(ComplicationState.self, from: $0) }
    }

    static func save(_ state: ComplicationState) {
        guard let file, load() != state, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: file, options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct ComplicationEntry: TimelineEntry {
    let date: Date
    /// nil: nothing known, show only the app's icon and name.
    let state: ComplicationState?

    var rest: RestTimer? {
        state?.rest.flatMap { $0.pausedAt == nil && date.timeIntervalSince($0.endsAt) > RestSession.abandonedAfter ? nil : $0 }
    }
    var isOver: Bool { rest?.isOver(at: date) ?? false }
    var color: Color { isOver ? .red : .green }

    /// Uses `Text(timerInterval:...)` instead of `style: .timer`, expected to keep digital `m:ss` / `+m:ss`
    /// formatting instead of relative prose ("<1 minute", "1 minute") on watchOS (to be confirmed on wrist).
    /// WidgetKit switches entries at `rest.endsAt` via `Provider.getTimeline`, so overtime starts at zero
    /// without waking the app.
    @ViewBuilder var time: some View {
        if let rest, let pausedAt = rest.pausedAt {
            Text((isOver ? "+" : "")
                + clockText(isOver ? rest.overtime(at: pausedAt) : rest.remaining(at: pausedAt).rounded(.up)))
        } else if let rest {
            if isOver {
                Text("+\(timerInterval: rest.watchTimerInterval(isOver: true), pauseTime: nil, countsDown: false, showsHours: false)")
            } else {
                Text(timerInterval: rest.watchTimerInterval(isOver: false), pauseTime: nil, countsDown: true, showsHours: false)
            }
        }
    }
}

enum ComplicationView {
    static let icon = "dumbbell.fill"

    struct Circular: View {
        let entry: ComplicationEntry

        var body: some View {
            if entry.rest == nil {
                Image(systemName: icon).font(.title3)
            } else {
                VStack(spacing: 0) {
                    Image(systemName: entry.rest?.pausedAt == nil ? "timer" : "pause.fill").font(.caption2)
                    entry.time.font(.system(size: 14, weight: .bold)).monospacedDigit()
                        .multilineTextAlignment(.center).minimumScaleFactor(0.6).lineLimit(1)
                }
                .foregroundStyle(entry.color)
            }
        }
    }

    struct Rectangular: View {
        let entry: ComplicationEntry

        var body: some View {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Label(entry.state?.exercise ?? "Lift Log", systemImage: icon).font(.headline).lineLimit(1)
                    if entry.rest == nil {
                        Text(entry.state?.exercise == nil ? "Tap to open" : "No rest running").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            entry.time.font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(entry.color)
                            Text(entry.rest?.pausedAt != nil ? "paused" : entry.isOver ? "over" : "rest").foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
