import ActivityKit
import AppIntents
import LiftLogCore
import SwiftUI

/// How the flip at zero works:
/// - `Text(date, style: .timer)` is drawn by the system: down to the date, then up from it.
/// - `ContentState.isOvertime` flips from false -> true at zero when the app is awake (foreground or
///   within its short background task window) or on the next wake, guaranteeing a distinct ContentState
///   so ActivityKit re-renders in red. `staleDate` is also set to zero as a secondary hint for longer
///   suspended rests, though iOS evaluates `staleDate` lazily.
struct RestFace {
    let timer: RestTimer
    let banked: TimeInterval
    let next: NextSet?
    let isOver: Bool

    init(_ state: RestActivityAttributes.ContentState, isStale: Bool) {
        timer = state.timer
        banked = state.banked
        next = state.next
        isOver = state.isOvertime || timer.isOver(at: .now) || (isStale && timer.pausedAt == nil)
    }

    static let restColor = Color(red: 0.73, green: 0.98, blue: 0.47)
    static let overtimeColor = Color(red: 1, green: 0.35, blue: 0.37)

    var isPaused: Bool { timer.pausedAt != nil }
    var color: Color { isOver ? Self.overtimeColor : Self.restColor }
    var background: Color { isOver ? Color(red: 0.23, green: 0.07, blue: 0.08) : .black }

    var time: some View {
        Group {
            if let pausedAt = timer.pausedAt {
                Text((isOver ? "+" : "")
                    + clockText(isOver ? timer.overtime(at: pausedAt) : timer.remaining(at: pausedAt).rounded(.up)))
            } else if isOver {
                Text("+\(timer.endsAt, style: .timer)")
            } else {
                Text(timer.endsAt, style: .timer)
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .foregroundStyle(color)
    }

    /// Watch Smart Stack timer text. Uses `Text(timerInterval:...)` instead of `style: .timer`, which is
    /// expected to keep digital `m:ss` / `+m:ss` formatting instead of relative prose ("<1 min...",
    /// "1 minute") on watchOS (to be confirmed on wrist). Phone Lock Screen and Dynamic Island keep `time`.
    ///
    /// In the resting state (`!isOver && !isPaused`), both the countdown (`startedAt...endsAt`) and a
    /// compact system-driven overtime count-up (`endsAt...endsAt+4h`) are rendered. Because a bounded
    /// `countsDown: true` interval clamps at `0:00` at `endsAt`, pairing it with the overtime interval
    /// ensures exact `+m:ss` overtime ticks from zero onward even if the phone app is suspended past
    /// iOS's ~25-30s background task grant and `staleDate` has not re-rendered the red `isOver` layout yet.
    var watchTime: some View {
        Group {
            if let pausedAt = timer.pausedAt {
                Text((isOver ? "+" : "")
                    + clockText(isOver ? timer.overtime(at: pausedAt) : timer.remaining(at: pausedAt).rounded(.up)))
                    .font(.system(size: 28, weight: .bold))
                    .minimumScaleFactor(0.55)
                    .foregroundStyle(color)
                    .frame(maxWidth: 82, alignment: .trailing)
            } else if isOver {
                Text("+\(timerInterval: timer.watchTimerInterval(isOver: true), pauseTime: nil, countsDown: false, showsHours: false)")
                    .font(.system(size: 28, weight: .bold))
                    .minimumScaleFactor(0.55)
                    .foregroundStyle(color)
                    .frame(maxWidth: 82, alignment: .trailing)
            } else {
                VStack(alignment: .trailing, spacing: -2.5) {
                    Text(timerInterval: timer.watchTimerInterval(isOver: false), pauseTime: nil, countsDown: true, showsHours: false)
                        .font(.system(size: 17, weight: .bold))
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(Self.restColor)
                    Text("+\(timerInterval: timer.watchTimerInterval(isOver: true), pauseTime: nil, countsDown: false, showsHours: false)")
                        .font(.system(size: 10, weight: .semibold))
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(Self.overtimeColor.opacity(0.85))
                }
                .frame(maxWidth: 68, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
    }

    var status: String {
        if isPaused { return "Paused" }
        if isOver { return "OVERTIME" }
        return timer.kind == .warmup ? "Warm-up rest" : "Rest"
    }

    /// Session overtime, small. While a working rest is over it counts up along with it.
    var total: some View {
        HStack(spacing: 4) {
            Text("Session overtime")
            if isOver, timer.kind == .working, !isPaused {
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

/// iPhone Lock Screen. iOS cuts off anything taller than 160 points.
struct LockScreenRest: View {
    let rest: RestFace

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(rest.timer.label).font(.headline).lineLimit(1)
                    Text(rest.status).font(.caption).foregroundStyle(rest.color)
                    rest.total
                }
                Spacer()
                rest.time.font(.system(size: 40, weight: .bold)).frame(maxWidth: 150, alignment: .trailing)
            }
            RestControls(rest: rest)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Buttons on the Lock Screen and in the expanded Dynamic Island.
struct RestControls: View {
    let rest: RestFace

    var body: some View {
        HStack(spacing: 6) {
            if let next = rest.next {
                Button(intent: AdjustRepsIntent(-1)) { Image(systemName: "minus") }.accessibilityLabel("Fewer reps")
                Button(intent: AdjustRepsIntent(1)) { Image(systemName: "plus") }.accessibilityLabel("More reps")
                Button(intent: LogSetIntent(next)) {
                    Text("Log \(next.repsText)").frame(maxWidth: .infinity)
                }
                .tint(.green)
                .accessibilityLabel("Log set, \(next.repsText) reps")
            } else {
                Spacer()
            }
            Button(intent: TogglePauseIntent()) { Image(systemName: rest.isPaused ? "play.fill" : "pause.fill") }
                .accessibilityLabel(rest.isPaused ? "Resume" : "Pause")
            Button(intent: ExtendRestIntent()) { Text("+30s") }
        }
        .font(.footnote.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .tint(.white)
    }
}

/// Apple Watch Smart Stack: 152 x 69.5 points on the smallest Watch. Time first, then the exercise, then the
/// buttons. Five would be too small to hit, so the last one is Pause while counting down and +30s once over.
struct SmartStackRest: View {
    let rest: RestFace

    /// Fixed for the small buttons, so Log gets the rest of the row. Alone, the last button fills it.
    private var side: CGFloat? { rest.next == nil ? nil : 28 }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text(rest.timer.label).font(.system(size: 13, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                rest.watchTime
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 4) {
                if let next = rest.next {
                    button(AdjustRepsIntent(-1), "Fewer reps", width: 28) { Image(systemName: "minus") }
                    button(LogSetIntent(next), "Log set, \(next.repsText) reps", fill: .green, text: .black) {
                        HStack(spacing: 2) { Image(systemName: "checkmark"); Text(next.repsText) }
                    }
                    button(AdjustRepsIntent(1), "More reps", width: 28) { Image(systemName: "plus") }
                }
                if rest.isOver, !rest.isPaused {
                    button(ExtendRestIntent(), "Add 30 seconds", width: side) { Text("+30") }
                } else {
                    button(TogglePauseIntent(), rest.isPaused ? "Resume" : "Pause", width: side) { Image(systemName: rest.isPaused ? "play.fill" : "pause.fill") }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private func button<I: AppIntent>(_ intent: I, _ name: String, width: CGFloat? = nil, fill: Color = .white.opacity(0.2), text: Color = .white,
                                      @ViewBuilder label: () -> some View) -> some View {
        Button(intent: intent) {
            label().font(.system(size: 13, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                .foregroundStyle(text)
                .background(fill, in: .capsule)
                .frame(width: width)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}
