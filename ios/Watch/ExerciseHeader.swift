import LiftLogCore
import SwiftUI

/// The exercise on one line, with the picker's chevron. A machine that does not fit whole is left out.
struct ExerciseHeader: View {
    let name: String

    var body: some View {
        let heading = ExerciseHeading(name)
        HStack(spacing: 4) {
            ZStack(alignment: .leading) {
                Text(verbatim: " ").font(.headline).hidden() // the same height whatever the layout
                ViewThatFits(in: .horizontal) {
                    ForEach(heading.layouts, id: \.self) { line(heading, $0) }
                }
            }
            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }

    @ViewBuilder private func line(_ heading: ExerciseHeading, _ layout: ExerciseHeading.Layout) -> some View {
        if layout == .exerciseOnly {
            Text(heading.exercise).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        } else {
            let small = Font.footnote.weight(.semibold)
            let exercise = Text(heading.exercise).font(layout == .small ? small : .headline)
            let machine = Text(verbatim: " · " + (heading.machine ?? "")).font(layout == .full ? .headline : small)
            Text("\(exercise)\(machine)").lineLimit(1).fixedSize()
        }
    }
}
