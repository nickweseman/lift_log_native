import Testing
@testable import LiftLogCore

private struct Shown: Equatable {
    let layout: ExerciseHeading.Layout, text: String
    init(_ layout: ExerciseHeading.Layout, _ text: String) { (self.layout, self.text) = (layout, text) }
}

/// What the Watch header does with `layouts` (ViewThatFits): the first that fits whole, else the last.
/// Widths here are 1 per character, or 0.75 when small.
private func shown(_ name: String, width: Double) -> Shown {
    let heading = ExerciseHeading(name)
    let exercise = Double(heading.exercise.count)
    let machine = heading.machine.map { Double($0.count + 3) } ?? 0
    let layout = heading.layouts.first {
        switch $0 {
        case .full: exercise + machine <= width
        case .smallMachine: exercise + machine * 0.75 <= width
        case .small: (exercise + machine) * 0.75 <= width
        case .exerciseOnly: exercise <= width
        }
    } ?? heading.layouts.last!
    return Shown(layout, layout == .exerciseOnly ? heading.exercise : name)
}

@Test func headingShowsShortNamesInFull() {
    #expect(shown("Row · Cable", width: 20) == Shown(.full, "Row · Cable"))
    #expect(shown("Row", width: 20) == Shown(.exerciseOnly, "Row"))
}

@Test func headingMachineYieldsBeforeTheExercise() {
    let name = "Abdominal Noodles · Matrix" // 17 + 9
    #expect(shown(name, width: 26) == Shown(.full, name))
    #expect(shown(name, width: 24) == Shown(.smallMachine, name))
    #expect(shown(name, width: 20) == Shown(.small, name))
    #expect(shown(name, width: 19) == Shown(.exerciseOnly, "Abdominal Noodles"))
}

@Test func headingNeverShowsPartOfTheMachine() {
    let name = "Abdominal Noodles · Matrix Abdominal Crunch"
    for width in 1...60 {
        let text = shown(name, width: Double(width)).text
        #expect(text == name || text == "Abdominal Noodles")
    }
}

@Test func headingLongExerciseAloneKeepsOnlyTheExercise() {
    let long = "Single arm half kneeling overhead cable extension"
    #expect(shown(long, width: 20) == Shown(.exerciseOnly, long))
    #expect(shown(long + " · Matrix", width: 20) == Shown(.exerciseOnly, long))
}

@Test func headingSplitsAtTheLastSeparator() {
    #expect(ExerciseHeading("Row · wide · Matrix").exercise == "Row · wide")
    #expect(ExerciseHeading("Row · wide · Matrix").machine == "Matrix")
    #expect(ExerciseHeading("Row·wide").machine == nil)
    #expect(ExerciseHeading("Row · ").exercise == "Row · ")
    #expect(ExerciseHeading("").layouts == [.exerciseOnly])
}
