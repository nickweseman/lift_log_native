import ActivityKit
import AppIntents
import LiftLogCore
import SwiftUI

/// How phase transitions work:
/// - `ContentState.phase` flips `.resting -> .allowance -> .overtime` when the app is awake (foreground
///   or within its short background task window) or on the next wake, guaranteeing a distinct ContentState
///   so ActivityKit re-renders green -> amber -> red. `staleDate` is set to the next boundary as a secondary
///   hint for longer suspended rests, though iOS evaluates `staleDate` lazily and supports only one `staleDate`
///   per update (so suspended rests cannot recolor at the second boundary until the app wakes).
/// - Watch Smart Stack uses `Text(timerInterval:...)` instead of `style: .timer` (expected to stay locked to
///   exact `m:ss` / `+m:ss` rather than relative prose on watchOS, subject to on-wrist verification) and pairs
///   each countdown phase with its subsequent phase interval(s) so exact `m:ss` allowance and red `+m:ss`
///   overtime keep ticking across boundaries even when the phone app stays suspended.
struct RestFace {
    static let restColor = Color(red: 0.73, green: 0.98, blue: 0.47)
    static let allowanceColor = Color(red: 1.0, green: 0.78, blue: 0.24)
    static let overtimeColor = Color(red: 1.0, green: 0.35, blue: 0.37)

    let timer: RestTimer?
    let banked: TimeInterval
    let next: NextSet?
    let exerciseName: String?
    let setProgress: SetProgress?
    let phase: RestPhase

    init(_ state: RestActivityAttributes.ContentState, isStale: Bool) {
        timer = state.timer
        banked = state.banked
        next = state.next
        exerciseName = state.exerciseName
        setProgress = state.setProgress
        if let timer = state.timer {
            let computed = timer.phase(at: .now)
            if timer.pausedAt != nil {
                phase = max(state.phase, computed)
            } else if isStale {
                let minStale: RestPhase = (state.phase == .resting && timer.allowanceSeconds > 0) ? .allowance : .overtime
                phase = max(computed, minStale)
            } else {
                phase = max(state.phase, computed)
            }
        } else {
            phase = .resting
        }
    }

    var hasTimer: Bool { timer != nil }
    var isOver: Bool { phase == .overtime }
    var isAllowance: Bool { phase == .allowance }
    var isPaused: Bool { timer?.pausedAt != nil }

    var color: Color {
        switch phase {
        case .resting: Self.restColor
        case .allowance: Self.allowanceColor
        case .overtime: Self.overtimeColor
        }
    }

    var background: Color {
        switch phase {
        case .resting: .black
        case .allowance: Color(red: 0.24, green: 0.17, blue: 0.03)
        case .overtime: Color(red: 0.23, green: 0.07, blue: 0.08)
        }
    }

    /// Current exercise name for Dynamic Island, Lock Screen, and Watch Smart Stack.
    /// Follows exercise switches immediately without modifying `timer.startedAt`, `timer.endsAt`, or `timer.overtimeStartsAt`.
    var displayName: String {
        if timer?.kind == .test, let label = timer?.label, !label.isEmpty { return label }
        if let name = exerciseName, !name.isEmpty { return name }
        if let name = next?.name, !name.isEmpty { return name }
        if let label = timer?.label, !label.isEmpty { return label }
        return "Lift Log"
    }

    /// Compact Dynamic Island name: strips the " · Machine" suffix so the exercise stays identifiable beside set dots.
    var compactDisplayName: String {
        let stripped = ExerciseHeading(displayName).exercise
        return stripped.isEmpty ? displayName : stripped
    }

    /// iPhone Lock Screen and Dynamic Island timer text (exact `m:ss` / `+m:ss`).
    var time: some View {
        Group {
            if let timer {
                if let pausedAt = timer.pausedAt {
                    Text(pausedClockText(for: timer, at: pausedAt))
                } else {
                    switch phase {
                    case .resting:
                        Text(timer.endsAt, style: .timer)
                    case .allowance:
                        Text(timer.overtimeStartsAt, style: .timer)
                    case .overtime:
                        Text("+\(timer.overtimeStartsAt, style: .timer)")
                    }
                }
            } else {
                Text("Ready")
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .foregroundStyle(color)
    }

    /// iPhone Lock Screen timer text. In `.allowance`, pairs the bounded amber allowance countdown with a
    /// red `Overtime +m:ss` count-up so a suspended Lock Screen never counts up in amber without `+`.
    var lockScreenTime: some View {
        Group {
            if let timer {
                if phase == .allowance, timer.pausedAt == nil {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(timerInterval: timer.watchTimerInterval(for: .allowance), pauseTime: nil, countsDown: true, showsHours: false)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(Self.allowanceColor)
                        Text("Overtime +\(timerInterval: timer.watchTimerInterval(for: .overtime), pauseTime: nil, countsDown: false, showsHours: false)")
                            .font(.system(size: 12, weight: .semibold))
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(Self.overtimeColor)
                    }
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                } else {
                    time.font(.system(size: 40, weight: .bold)).minimumScaleFactor(0.7)
                }
            } else {
                Text("Ready").font(.title3.weight(.semibold)).foregroundStyle(color).lineLimit(1)
            }
        }
    }

    /// Watch Smart Stack timer text. Uses `Text(timerInterval:...)` instead of `style: .timer` (expected to
    /// keep digital `m:ss` / `+m:ss` instead of relative prose on watchOS, to be confirmed on wrist).
    /// Because a bounded `countsDown: true` interval clamps at `0:00` at its upper bound, resting and
    /// allowance states render the subsequent phase interval(s) inline so exact allowance and red `+m:ss`
    /// overtime continue ticking across phase boundaries even while the phone app is suspended.
    var watchTime: some View {
        Group {
            if let timer {
                if let pausedAt = timer.pausedAt {
                    Text(pausedClockText(for: timer, at: pausedAt))
                        .font(.system(size: 28, weight: .bold))
                        .minimumScaleFactor(0.55)
                        .foregroundStyle(color)
                        .frame(maxWidth: 82, alignment: .trailing)
                } else if phase == .overtime {
                    Text("+\(timerInterval: timer.watchTimerInterval(for: .overtime), pauseTime: nil, countsDown: false, showsHours: false)")
                        .font(.system(size: 28, weight: .bold))
                        .minimumScaleFactor(0.55)
                        .foregroundStyle(Self.overtimeColor)
                        .frame(maxWidth: 82, alignment: .trailing)
                } else if phase == .allowance {
                    VStack(alignment: .trailing, spacing: -2.5) {
                        Text(timerInterval: timer.watchTimerInterval(for: .allowance), pauseTime: nil, countsDown: true, showsHours: false)
                            .font(.system(size: 17, weight: .bold))
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(Self.allowanceColor)
                        Text("+\(timerInterval: timer.watchTimerInterval(for: .overtime), pauseTime: nil, countsDown: false, showsHours: false)")
                            .font(.system(size: 10, weight: .semibold))
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(Self.overtimeColor.opacity(0.9))
                    }
                    .frame(maxWidth: 68, alignment: .trailing)
                } else {
                    VStack(alignment: .trailing, spacing: -2.5) {
                        Text(timerInterval: timer.watchTimerInterval(for: .resting), pauseTime: nil, countsDown: true, showsHours: false)
                            .font(.system(size: 17, weight: .bold))
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(Self.restColor)
                        if timer.allowanceSeconds > 0 {
                            HStack(spacing: 4) {
                                Text(timerInterval: timer.watchTimerInterval(for: .allowance), pauseTime: nil, countsDown: true, showsHours: false)
                                    .foregroundStyle(Self.allowanceColor)
                                Text("+\(timerInterval: timer.watchTimerInterval(for: .overtime), pauseTime: nil, countsDown: false, showsHours: false)")
                                    .foregroundStyle(Self.overtimeColor.opacity(0.9))
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .minimumScaleFactor(0.65)
                        } else {
                            Text("+\(timerInterval: timer.watchTimerInterval(for: .overtime), pauseTime: nil, countsDown: false, showsHours: false)")
                                .font(.system(size: 10, weight: .semibold))
                                .minimumScaleFactor(0.7)
                                .foregroundStyle(Self.overtimeColor.opacity(0.9))
                        }
                    }
                    .frame(maxWidth: 74, alignment: .trailing)
                }
            } else {
                Text("Ready")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Self.restColor)
                    .frame(maxWidth: 68, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
    }

    private func pausedClockText(for timer: RestTimer, at pausedAt: Date) -> String {
        switch phase {
        case .resting: clockText(timer.remaining(at: pausedAt).rounded(.up))
        case .allowance: clockText(timer.allowanceRemaining(at: pausedAt).rounded(.up))
        case .overtime: "+" + clockText(timer.overtime(at: pausedAt))
        }
    }

    var status: String {
        guard let timer else { return "Session active" }
        if isPaused { return "Paused" }
        switch phase {
        case .resting: return timer.kind == .warmup ? "Warm-up rest" : "Rest"
        case .allowance: return timer.kind == .warmup ? "Warm-up · Set time" : "Set time"
        case .overtime: return "OVERTIME"
        }
    }

    private var pausedCountedOvertime: TimeInterval {
        guard let timer, timer.kind.countsOvertime, let pausedAt = timer.pausedAt else { return 0 }
        return timer.overtime(at: pausedAt)
    }

    /// Session overtime, small. Counts up once past target + allowance for working and warm-up intervals (not timer tests).
    var total: some View {
        HStack(spacing: 4) {
            Text("Session overtime")
            if let timer, phase == .overtime, timer.kind.countsOvertime, !isPaused {
                Text(timer.overtimeStartsAt.addingTimeInterval(-banked), style: .timer).frame(maxWidth: 60, alignment: .leading)
            } else {
                Text(clockText(banked + pausedCountedOvertime))
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

/// Set-progress dots for the compact Dynamic Island leading slot ("Rear delt ●●○").
/// Filled = completed sets; brighter/half-filled ring = current set; hollow = remaining sets.
struct SetProgressDots: View {
    let progress: SetProgress
    let tint: Color

    var body: some View {
        if progress.showsCompactDots {
            HStack(spacing: 2) {
                ForEach(Array(progress.dotStates.enumerated()), id: \.offset) { _, state in
                    switch state {
                    case .done:
                        Circle()
                            .fill(tint)
                            .frame(width: 4.5, height: 4.5)
                    case .currentPartial:
                        Circle()
                            .fill(tint.opacity(0.45))
                            .overlay(Circle().stroke(tint, lineWidth: 1))
                            .frame(width: 4.5, height: 4.5)
                    case .current:
                        Circle()
                            .stroke(Color.white.opacity(0.85), lineWidth: 1)
                            .frame(width: 4.5, height: 4.5)
                    case .remaining:
                        Circle()
                            .stroke(Color.white.opacity(0.35), lineWidth: 0.9)
                            .frame(width: 4.5, height: 4.5)
                    }
                }
            }
            .accessibilityLabel("\(progress.completed) of \(progress.total) sets done")
        } else if progress.total > 0 {
            Text("\(progress.completed)/\(progress.total)")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }
}

/// iPhone Lock Screen. iOS cuts off anything taller than 160 points.
struct LockScreenRest: View {
    let rest: RestFace

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(rest.displayName).font(.headline).lineLimit(1).truncationMode(.tail)
                    Text(rest.status).font(.caption).foregroundStyle(rest.color)
                    rest.total
                }
                Spacer()
                rest.lockScreenTime.frame(maxWidth: 155, alignment: .trailing)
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
        if rest.next != nil || rest.hasTimer {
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
                if rest.hasTimer {
                    Button(intent: TogglePauseIntent()) { Image(systemName: rest.isPaused ? "play.fill" : "pause.fill") }
                        .accessibilityLabel(rest.isPaused ? "Resume" : "Pause")
                    Button(intent: ExtendRestIntent()) { Text("+30s") }
                }
            }
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .tint(.white)
        }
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
                Text(rest.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                rest.watchTime
            }
            .frame(maxHeight: .infinity)
            if rest.next != nil || rest.hasTimer {
                HStack(spacing: 4) {
                    if let next = rest.next {
                        button(AdjustRepsIntent(-1), "Fewer reps", width: 28) { Image(systemName: "minus") }
                        button(LogSetIntent(next), "Log set, \(next.repsText) reps", fill: .green, text: .black) {
                            HStack(spacing: 2) { Image(systemName: "checkmark"); Text(next.repsText) }
                        }
                        button(AdjustRepsIntent(1), "More reps", width: 28) { Image(systemName: "plus") }
                    }
                    if rest.hasTimer {
                        if rest.phase != .resting, !rest.isPaused {
                            button(ExtendRestIntent(), "Add 30 seconds", width: side) { Text("+30") }
                        } else {
                            button(TogglePauseIntent(), rest.isPaused ? "Resume" : "Pause", width: side) { Image(systemName: rest.isPaused ? "play.fill" : "pause.fill") }
                        }
                    }
                }
            } else {
                Text("Open an exercise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
