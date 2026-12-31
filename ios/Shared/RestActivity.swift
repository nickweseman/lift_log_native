import ActivityKit
import AppIntents
import Foundation
import LiftLogCore

/// Compiled into the app (which starts and updates it) and the widget extension (which draws it).
struct RestActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Running rest timer, or `nil` while an unfinished workout session is open without an active rest
        /// (after Stop or after an exercise's final working set).
        var timer: RestTimer?
        /// Overtime of earlier rests this workout, in seconds.
        var banked: TimeInterval
        /// What "Log set" would log; nil hides the logging buttons.
        var next: NextSet?
        /// Explicit phase so ActivityKit sees a distinct ContentState at each boundary (target and target+allowance)
        /// and re-renders green -> amber -> red.
        var phase: RestPhase = .resting
        /// Current exercise (or workout category) name; updates independently of `timer` so changing
        /// exercises updates the displayed name without resetting a running rest timer.
        var exerciseName: String? = nil

        var isOvertime: Bool { phase == .overtime }

        init(timer: RestTimer?, banked: TimeInterval, next: NextSet?, phase: RestPhase = .resting, exerciseName: String? = nil) {
            self.timer = timer
            self.banked = banked
            self.next = next
            self.phase = phase
            self.exerciseName = exerciseName
        }

        private enum CodingKeys: String, CodingKey {
            case timer, banked, next, phase, isOvertime, exerciseName
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timer = try c.decodeIfPresent(RestTimer.self, forKey: .timer)
            banked = try c.decode(TimeInterval.self, forKey: .banked)
            next = try c.decodeIfPresent(NextSet.self, forKey: .next)
            if let decodedPhase = try c.decodeIfPresent(RestPhase.self, forKey: .phase) {
                phase = decodedPhase
            } else {
                let legacyOver = try c.decodeIfPresent(Bool.self, forKey: .isOvertime) ?? false
                phase = legacyOver ? .overtime : .resting
            }
            exerciseName = try c.decodeIfPresent(String.self, forKey: .exerciseName)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(timer, forKey: .timer)
            try c.encode(banked, forKey: .banked)
            try c.encodeIfPresent(next, forKey: .next)
            try c.encode(phase, forKey: .phase)
            try c.encodeIfPresent(exerciseName, forKey: .exerciseName)
        }
    }
}

/// Buttons on the Live Activity. iOS runs these in the app's process, where RestController sets the handlers.
@MainActor
enum RestCommands {
    static var togglePause: @MainActor () -> Void = {}
    static var extend: @MainActor () -> Void = {}
    /// Exercise and set the button was showing, so a repeated tap logs nothing.
    static var log: @MainActor (String, Int) -> Void = { _, _ in }
    static var adjust: @MainActor (Int) -> Void = { _ in }
    /// Waits until the Live Activity shows the change; iOS may suspend the app right after.
    static var settle: @MainActor () async -> Void = {}
}

struct TogglePauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or resume rest"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await RestCommands.togglePause()
        await RestCommands.settle()
        return .result()
    }
}

struct ExtendRestIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Add 30 seconds"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await RestCommands.extend()
        await RestCommands.settle()
        return .result()
    }
}

struct LogSetIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Log this set"
    static let isDiscoverable = false

    @Parameter(title: "Exercise") var exercise: String
    @Parameter(title: "Set") var set: Int

    init() {}
    init(_ next: NextSet) {
        exercise = next.exercise
        set = next.set
    }

    func perform() async throws -> some IntentResult {
        await RestCommands.log(exercise, set)
        await RestCommands.settle()
        return .result()
    }
}

struct AdjustRepsIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Change reps"
    static let isDiscoverable = false

    @Parameter(title: "Change") var change: Int

    init() {}
    init(_ change: Int) { self.change = change }

    func perform() async throws -> some IntentResult {
        await RestCommands.adjust(change)
        await RestCommands.settle()
        return .result()
    }
}
