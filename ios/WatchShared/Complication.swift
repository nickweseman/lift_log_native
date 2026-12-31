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
        state?.rest.flatMap {
            $0.pausedAt == nil && date.timeIntervalSince($0.overtimeStartsAt) > RestSession.abandonedAfter ? nil : $0
        }
    }
    var phase: RestPhase { rest?.phase(at: date) ?? .resting }
    var isOver: Bool { phase == .overtime }
    var color: Color {
        switch phase {
        case .resting: .green
        case .allowance: Color(red: 1.0, green: 0.78, blue: 0.24)
        case .overtime: .red
        }
    }

    /// Uses `Text(timerInterval:...)` instead of `style: .timer`, expected to keep digital `m:ss` / `+m:ss`
    /// formatting instead of relative prose ("<1 min...", "1 minute") on watchOS (to be confirmed on wrist).
    /// WidgetKit switches entries at `rest.endsAt` and `rest.overtimeStartsAt` via `Provider.getTimeline`.
    @ViewBuilder var time: some View {
        if let rest, let pausedAt = rest.pausedAt {
            switch phase {
            case .resting:
                Text(clockText(rest.remaining(at: pausedAt).rounded(.up)))
            case .allowance:
                Text(clockText(rest.allowanceRemaining(at: pausedAt).rounded(.up)))
            case .overtime:
                Text("+" + clockText(rest.overtime(at: pausedAt)))
            }
        } else if let rest {
            if phase == .overtime {
                Text("+\(timerInterval: rest.watchTimerInterval(for: .overtime), pauseTime: nil, countsDown: false, showsHours: false)")
            } else {
                Text(timerInterval: rest.watchTimerInterval(for: phase), pauseTime: nil, countsDown: true, showsHours: false)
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

        private var label: String {
            if entry.rest?.pausedAt != nil { return "paused" }
            switch entry.phase {
            case .resting: return "rest"
            case .allowance: return "set"
            case .overtime: return "over"
            }
        }

        var body: some View {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Label(entry.state?.exercise ?? "Lift Log", systemImage: icon).font(.headline).lineLimit(1)
                    if entry.rest == nil {
                        Text(entry.state?.exercise == nil ? "Tap to open" : "No rest running").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            entry.time.font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(entry.color)
                            Text(label).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
