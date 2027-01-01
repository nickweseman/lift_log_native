import LiftLogCore
import SwiftUI

/// The rest timer above, the next set below.
struct SetLogger: View {
    @EnvironmentObject private var phone: PhoneLink
    let exercise: Workout.Exercise
    let pick: () -> Void

    @State private var reps = 0
    @State private var repsEdited = false
    @State private var crown = 0.0
    @State private var skipWarmups = false
    @FocusState private var focused: Bool

    /// When this changes, the counter starts over from the planned reps for that set/side.
    private struct Target: Equatable {
        var exercise: String, set: Int, side: Side?, reps: Int
    }

    var body: some View {
        let next = exercise.next
        let activeSide = next.row.nextSide
        let plannedReps = activeSide == .left ? (next.row.repsL ?? next.row.reps) : next.row.reps
        let warmupTarget = (exercise.loggedCount == 0 && !exercise.hasPartialSides && !skipWarmups) ? exercise.nextWarmupTarget : nil
        // Previous-set proxy is the default displayed allowance; only override after the user edits reps here.
        let liveAllowance: TimeInterval? = (warmupTarget == nil && repsEdited)
            ? phone.state.allowance.seconds(forReps: reps)
            : nil
        VStack(spacing: 3) {
            Button(action: pick) {
                ExerciseHeader(name: exercise.name)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Choose another exercise")
            RestLine(exerciseID: exercise.id, liveAllowance: liveAllowance)
            if let warmupTarget {
                warmupBody(index: warmupTarget.index, side: warmupTarget.side, step: exercise.warmups[warmupTarget.index])
            } else {
                let setTitle = "Set \(next.index + 1)\(activeSide.map { " \($0.rawValue)" } ?? "")"
                HStack(spacing: 6) {
                    Text([setTitle, next.row.weight].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    HeartRateLabel()
                }
                HStack(spacing: 4) {
                    step("minus", -1)
                    counter(side: activeSide).frame(maxWidth: .infinity)
                    step("plus", 1)
                }
                HStack(spacing: 6) {
                    if let last = phone.state.workout.logged.last {
                        Button { phone.undo(last) } label: { Image(systemName: "arrow.uturn.backward") }
                            .frame(width: 46)
                            .accessibilityLabel("Undo last set")
                    }
                    Button {
                        if let activeSide {
                            phone.log(exercise, set: next.index,
                                      reps: activeSide == .right ? reps : nil,
                                      repsL: activeSide == .left ? reps : nil,
                                      side: activeSide)
                        } else {
                            phone.log(exercise, set: next.index, reps: reps, repsL: nil)
                        }
                    } label: {
                        Label(activeSide.map { "Log \($0.rawValue)" } ?? "Log", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.green)
                    .accessibilityLabel(activeSide.map { "Log \($0.label) side" } ?? "Log set")
                }
                .controlSize(.small)
            }
            if let note = phone.note {
                Text(note).font(.caption2).foregroundStyle(.orange).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .focusable()
        .focused($focused)
        .digitalCrownRotation($crown, from: 1, through: 100, by: 1, sensitivity: .low,
                              isContinuous: false, isHapticFeedbackEnabled: true)
        .onAppear { focused = true }
        .onChange(of: crown) {
            let nextValue = Int(crown.rounded())
            if nextValue != reps {
                set(nextValue)
                repsEdited = true
            }
        }
        .onChange(of: exercise.id) { skipWarmups = false }
        .onChange(of: Target(exercise: exercise.id, set: next.index, side: activeSide, reps: plannedReps), initial: true) { _, target in
            reps = max(1, target.reps)
            repsEdited = false
            crown = Double(reps)
        }
    }

    @ViewBuilder private func warmupBody(index: Int, side: Side?, step: Workout.WarmupStep) -> some View {
        let sided = exercise.isSided
        HStack(spacing: 6) {
            ForEach(exercise.warmups.indices, id: \.self) { i in
                let w = exercise.warmups[i]
                let done = w.isComplete(sided: sided)
                let partial = sided && !done && (w.isRDone(sided: true) || w.isLDone(sided: true))
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(done ? Color.green : (partial ? Color.green.opacity(0.45) : (i == index ? Color.green.opacity(0.25) : Color.gray.opacity(0.2))))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(i == index ? Color.green : Color.clear, lineWidth: 1.5)
                        )
                    if done {
                        Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.black)
                    } else if partial {
                        Text("R").font(.caption2.weight(.bold)).foregroundStyle(.white)
                    } else {
                        Text("\(i + 1)").font(.caption2.weight(.bold))
                            .foregroundStyle(i == index ? Color.green : Color.secondary)
                    }
                }
                .frame(width: 24, height: 22)
                .accessibilityLabel("Warm-up \(i + 1), \(done ? "done" : (partial ? "right done" : "pending"))")
            }
        }
        HStack(spacing: 6) {
            Text(side.map { "\(step.label) · \($0.rawValue)" } ?? step.label)
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            HeartRateLabel()
        }
        let restSecs = (sided && side == .right) ? min(step.seconds, exercise.effectiveRestSidesSeconds) : step.seconds
        let wuLabel = side.map { "WU \(index + 1)/\(exercise.warmups.count) \($0.rawValue) · \(Int(restSecs))s" }
            ?? "WU \(index + 1)/\(exercise.warmups.count) · \(Int(restSecs))s"
        HStack(spacing: 4) {
            if let lastDone = exercise.lastCompletedWarmupTarget {
                Button { phone.undoWarmup(exercise, step: lastDone.index, side: lastDone.side) } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .frame(width: 36)
                .accessibilityLabel("Undo warm-up \(lastDone.index + 1)\(lastDone.side.map { " \($0.label)" } ?? "")")
            }
            Button { phone.warmup(exercise, step: index, side: side) } label: {
                Label(wuLabel, systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .tint(.green)
            .accessibilityLabel("Complete warm-up \(index + 1)\(side.map { " \($0.label)" } ?? "")")
            Button { skipWarmups = true } label: {
                Text("Set 1").font(.caption2)
            }
            .frame(width: 44)
            .accessibilityLabel("Skip warm-ups to set 1")
        }
        .controlSize(.small)
    }

    private func set(_ value: Int) {
        reps = min(100, max(1, value))
    }

    private func step(_ symbol: String, _ change: Int) -> some View {
        Button {
            let before = reps
            set(reps + change)
            if reps != before {
                repsEdited = true
                crown = Double(reps)
            }
        } label: {
            Image(systemName: symbol).font(.title3.weight(.bold)).frame(width: 46, height: 40)
                .background(.gray.opacity(0.3), in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(change > 0 ? "More reps" : "Fewer reps")
    }

    private func counter(side: Side?) -> some View {
        VStack(spacing: -4) {
            Text("\(reps)").font(.system(size: 32, weight: .bold)).monospacedDigit()
            Text(side.map { "\($0.label) reps" } ?? "reps")
                .font(.caption2)
                .foregroundStyle(side == nil ? Color.secondary : Color.green)
        }
        .accessibilityLabel(side.map { "\($0.label) reps, \(reps)" } ?? "\(reps) reps")
    }
}

struct RestLine: View {
    @EnvironmentObject private var phone: PhoneLink
    var exerciseID: String
    var liveAllowance: TimeInterval?

    private static let allowanceAmber = Color(red: 1.0, green: 0.78, blue: 0.24)

    private func effectiveTimer(_ base: RestTimer) -> RestTimer {
        guard base.kind != .test, let liveAllowance,
              base.key.hasPrefix("set:\(exerciseID):") || base.key.hasPrefix("warmup:\(exerciseID):") || base.key == "shortcut"
        else { return base }
        var copy = base
        copy.allowanceSeconds = liveAllowance
        return copy
    }

    private func color(for phase: RestPhase) -> Color {
        switch phase {
        case .resting: .green
        case .allowance: Self.allowanceAmber
        case .overtime: .red
        }
    }

    private func clockString(for timer: RestTimer, phase: RestPhase, at date: Date) -> String {
        switch phase {
        case .resting: clockText(timer.remaining(at: date).rounded(.up))
        case .allowance: clockText(timer.allowanceRemaining(at: date).rounded(.up))
        case .overtime: "+" + clockText(timer.overtime(at: date))
        }
    }

    private func accessibilityText(for phase: RestPhase, restText: String) -> String {
        switch phase {
        case .resting: "Rest remaining \(restText)"
        case .allowance: "Set time allowance \(restText)"
        case .overtime: "Rest overtime \(restText)"
        }
    }

    var body: some View {
        let rest = phone.state.rest
        if let base = rest.current {
            let timer = effectiveTimer(base)
            if let pausedAt = timer.pausedAt {
                if let startedAt = rest.sessionStartedAt {
                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        row(timer: timer, rest: rest, at: context.date)
                    }
                } else {
                    row(timer: timer, rest: rest, at: pausedAt)
                }
            } else {
                TimelineView(.periodic(from: min(timer.startedAt, timer.endsAt), by: 1)) { context in
                    row(timer: timer, rest: rest, at: context.date)
                }
            }
        } else if let startedAt = rest.sessionStartedAt {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                HStack(alignment: .center, spacing: 8) {
                    Text("No rest")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    sessionMetrics(overSeconds: rest.totalOvertime(at: context.date),
                                   sessionSeconds: rest.sessionElapsed(at: context.date) ?? 0,
                                   paused: false)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minHeight: 34)
            }
        } else {
            Text("No rest running")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(height: 34)
        }
    }

    private func row(timer: RestTimer, rest: RestSession, at now: Date) -> some View {
        let paused = timer.pausedAt != nil
        let phase = timer.phase(at: now)
        let tone = color(for: phase)
        let restText = clockString(for: timer, phase: phase, at: now)
        let overSeconds = rest.banked + (timer.kind.countsOvertime ? timer.overtime(at: now) : 0)
        let sessionSeconds = rest.sessionElapsed(at: now) ?? 0
        return HStack(alignment: .center, spacing: 4) {
            Text(restText)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(paused ? tone.opacity(0.65) : tone)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .layoutPriority(1)
                .accessibilityLabel(paused ? "Paused, \(accessibilityText(for: phase, restText: restText))"
                                           : accessibilityText(for: phase, restText: restText))
            sessionMetrics(overSeconds: overSeconds, sessionSeconds: sessionSeconds, paused: paused)
            Spacer(minLength: 0)
            Button { phone.togglePause() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(paused ? Color.black : Color.white)
                    .frame(width: 28, height: 28)
                    .background(paused ? Color.orange : Color.gray.opacity(0.3), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(paused ? "Resume" : "Pause")
            .accessibilityHint(paused ? "Resumes the rest timer" : "Pauses the rest timer")
        }
        .frame(minHeight: 34)
    }

    @ViewBuilder
    private func sessionMetrics(overSeconds: TimeInterval, sessionSeconds: TimeInterval, paused: Bool) -> some View {
        let overText = clockText(overSeconds)
        let sessionText = clockText(sessionSeconds)
        VStack(alignment: .leading, spacing: paused ? -1 : 0) {
            if paused {
                Text("Paused")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            Text("over \(overText)")
                .accessibilityLabel("Total overage \(overText)")
            Text("session \(sessionText)")
                .accessibilityLabel("Session elapsed \(sessionText)")
        }
        .font(paused ? Font.system(size: 10) : Font.caption2)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}
