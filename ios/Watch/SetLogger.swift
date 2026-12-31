import LiftLogCore
import SwiftUI

/// The rest timer above, the next set below.
struct SetLogger: View {
    @EnvironmentObject private var phone: PhoneLink
    let exercise: Workout.Exercise
    let pick: () -> Void

    @State private var reps = 0
    @State private var repsL = 0
    @State private var editingLeft = false
    @State private var crown = 0.0
    @State private var skipWarmups = false
    @FocusState private var focused: Bool

    /// When this changes, the counters start over from the planned reps.
    private struct Target: Equatable {
        var exercise: String, set: Int, reps: Int, repsL: Int?
    }

    var body: some View {
        let next = exercise.next
        let warmupIndex = exercise.loggedCount == 0 && !skipWarmups ? exercise.nextWarmupIndex : nil
        VStack(spacing: 3) {
            Button(action: pick) {
                HStack(spacing: 4) {
                    Text(exercise.name).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                    Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Choose another exercise")
            RestLine()
            if let warmupIndex {
                warmupBody(index: warmupIndex, step: exercise.warmups[warmupIndex])
            } else {
                Text(["Set \(next.index + 1)", next.row.weight].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 4) {
                    step("minus", -1)
                    counters(sided: next.row.repsL != nil).frame(maxWidth: .infinity)
                    step("plus", 1)
                }
                HStack(spacing: 6) {
                    if let last = phone.state.workout.logged.last {
                        Button { phone.undo(last) } label: { Image(systemName: "arrow.uturn.backward") }
                            .frame(width: 46)
                            .accessibilityLabel("Undo last set")
                    }
                    Button { phone.log(exercise, set: next.index, reps: reps, repsL: next.row.repsL == nil ? nil : repsL) } label: {
                        Label("Log", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .tint(.green)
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
        .onChange(of: crown) { set(Int(crown.rounded())) }
        .onChange(of: exercise.id) { skipWarmups = false }
        .onChange(of: Target(exercise: exercise.id, set: next.index, reps: next.row.reps, repsL: next.row.repsL), initial: true) { _, target in
            reps = max(1, target.reps)
            repsL = max(1, target.repsL ?? target.reps)
            editingLeft = false
            crown = Double(reps)
        }
    }

    @ViewBuilder private func warmupBody(index: Int, step: Workout.WarmupStep) -> some View {
        HStack(spacing: 6) {
            ForEach(exercise.warmups.indices, id: \.self) { i in
                let done = exercise.warmups[i].done
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(done ? Color.green : (i == index ? Color.green.opacity(0.25) : Color.gray.opacity(0.2)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(i == index ? Color.green : Color.clear, lineWidth: 1.5)
                        )
                    if done {
                        Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.black)
                    } else {
                        Text("\(i + 1)").font(.caption2.weight(.bold))
                            .foregroundStyle(i == index ? Color.green : Color.secondary)
                    }
                }
                .frame(width: 24, height: 22)
                .accessibilityLabel("Warm-up \(i + 1), \(done ? "done" : "pending")")
            }
        }
        Text(step.label)
            .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
        HStack(spacing: 4) {
            if index > 0 {
                Button { phone.undoWarmup(exercise, step: index - 1) } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .frame(width: 36)
                .accessibilityLabel("Undo warm-up \(index)")
            }
            Button { phone.warmup(exercise, step: index) } label: {
                Label("WU \(index + 1)/\(exercise.warmups.count) · \(Int(step.seconds))s", systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .tint(.green)
            .accessibilityLabel("Complete warm-up \(index + 1)")
            Button { skipWarmups = true } label: {
                Text("Set 1").font(.caption2)
            }
            .frame(width: 44)
            .accessibilityLabel("Skip warm-ups to set 1")
        }
        .controlSize(.small)
    }

    private var value: Int { editingLeft ? repsL : reps }

    private func set(_ value: Int) {
        let value = min(100, max(1, value))
        if editingLeft { repsL = value } else { reps = value }
    }

    private func step(_ symbol: String, _ change: Int) -> some View {
        Button {
            set(value + change)
            crown = Double(value)
        } label: {
            Image(systemName: symbol).font(.title3.weight(.bold)).frame(width: 46, height: 40)
                .background(.gray.opacity(0.3), in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(change > 0 ? "More reps" : "Fewer reps")
    }

    @ViewBuilder private func counters(sided: Bool) -> some View {
        if sided {
            HStack(spacing: 4) {
                side("R", reps, left: false)
                side("L", repsL, left: true)
            }
        } else {
            VStack(spacing: -4) {
                Text("\(reps)").font(.system(size: 32, weight: .bold)).monospacedDigit()
                Text("reps").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func side(_ name: String, _ count: Int, left: Bool) -> some View {
        Button {
            editingLeft = left
            crown = Double(count)
        } label: {
            VStack(spacing: -3) {
                Text("\(count)").font(.system(size: 24, weight: .bold)).monospacedDigit()
                Text(name).font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(editingLeft == left ? .primary : .secondary)
            .overlay(alignment: .bottom) {
                Capsule().fill(editingLeft == left ? .green : .clear).frame(width: 18, height: 2).offset(y: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(left ? "Left reps, \(count)" : "Right reps, \(count)")
    }
}

struct RestLine: View {
    @EnvironmentObject private var phone: PhoneLink

    var body: some View {
        let rest = phone.state.rest
        if let timer = rest.current {
            TimelineView(.periodic(from: min(timer.startedAt, timer.endsAt), by: 1)) { context in
                let over = timer.isOver(at: context.date)
                let restText = over ? "+" + clockText(timer.overtime(at: context.date))
                    : clockText(timer.remaining(at: context.date).rounded(.up))
                HStack(alignment: .center, spacing: 6) {
                    HStack(spacing: 2) {
                        Text(restText)
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(over ? .red : .green)
                        if timer.pausedAt != nil {
                            Image(systemName: "pause.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(over ? "Rest overtime \(restText)" : "Rest remaining \(restText)")
                    sessionMetrics(rest: rest, at: context.date)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minHeight: 34)
            }
        } else if let startedAt = rest.sessionStartedAt {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                HStack(alignment: .center, spacing: 8) {
                    Text("No rest")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    sessionMetrics(rest: rest, at: context.date)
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

    @ViewBuilder
    private func sessionMetrics(rest: RestSession, at now: Date) -> some View {
        let overText = clockText(rest.totalOvertime(at: now))
        let sessionText = clockText(rest.sessionElapsed(at: now) ?? 0)
        VStack(alignment: .leading, spacing: 0) {
            Text("over \(overText)")
                .accessibilityLabel("Total overage \(overText)")
            Text("session \(sessionText)")
                .accessibilityLabel("Session elapsed \(sessionText)")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .layoutPriority(1)
    }
}
