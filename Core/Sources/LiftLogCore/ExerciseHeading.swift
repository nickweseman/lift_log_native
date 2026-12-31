/// "Exercise · Machine" for the Watch header's single line. The machine gives way before the exercise name,
/// and is shown whole or not at all.
public struct ExerciseHeading: Hashable, Sendable {
    public enum Layout: Hashable, Sendable {
        /// Exercise and machine at full size.
        case full
        /// Exercise at full size, machine smaller.
        case smallMachine
        /// Both smaller.
        case small
        /// No machine. The only layout in which the exercise name may shrink further or be cut.
        case exerciseOnly
    }

    public let exercise: String
    public let machine: String?

    /// fullName() in web/upstream/js/exercise-rules.js joins the two with " · ". The last one counts, so an
    /// exercise name that contains the separator itself is not taken for a machine.
    public init(_ name: String) {
        let parts = name.split(separator: " · ", omittingEmptySubsequences: false)
        if parts.count > 1, let last = parts.last, !last.isEmpty {
            exercise = parts.dropLast().joined(separator: " · ")
            machine = String(last)
        } else {
            exercise = name
            machine = nil
        }
    }

    /// Best first: the header uses the first one that fits whole, else the last.
    public var layouts: [Layout] {
        machine == nil ? [.exerciseOnly] : [.full, .smallMachine, .small, .exerciseOnly]
    }
}
