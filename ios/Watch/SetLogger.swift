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
    @FocusState private var focused: Bool

    /// When this changes, the counters start over from the planned reps.
    private struct Target: Equatable {
        var exercise: String, set: Int, reps: Int, repsL: Int?
    }

    var body: some View {
        let next = exercise.next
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
        .onChange(of: Target(exercise: exercise.id, set: next.index, reps: next.row.reps, repsL: next.row.repsL), initial: true) { _, target in
            reps = max(1, target.reps)
            repsL = max(1, target.repsL ?? target.reps)
            editingLeft = false
            crown = Double(reps)
        }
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
        if let timer = phone.state.rest.current {
            TimelineView(.periodic(from: timer.endsAt, by: 1)) { context in
                let over = timer.isOver(at: context.date)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(over ? "+" + clockText(timer.overtime(at: context.date))
                        : clockText(timer.remaining(at: context.date).rounded(.up)))
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(over ? .red : .green)
                    if timer.pausedAt != nil { Image(systemName: "pause.fill") }
                    VStack(alignment: .leading, spacing: -2) {
                        Text("total")
                        Text(clockText(phone.state.rest.totalOvertime(at: context.date)))
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel("Session overtime")
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
        } else {
            Text("No rest running").font(.footnote).foregroundStyle(.secondary).frame(height: 34)
        }
    }
}
