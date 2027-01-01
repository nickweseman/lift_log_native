import AppIntents
import LiftLogCore

// Actions in the Shortcuts app, also usable by Siri and from a Shortcuts complication. Being
// LiveActivityIntents, they may start the Live Activity without opening the app.

struct LogNextSetIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Log set"
    static let description = IntentDescription("Logs the next set of the current exercise and starts its rest.")

    @Parameter(title: "Reps", description: "Leave empty for the planned reps.", inclusiveRange: (1, 100))
    var reps: Int?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let logged = await MainActor.run { () -> String? in
            guard let next = RestController.shared.next, let event = RestController.shared.log(reps: reps) else { return nil }
            let loggedReps = event.reps ?? event.repsL ?? next.activeReps
            let sideSuffix = next.side.map { " \($0.rawValue)" } ?? ""
            return "\(next.name), set \(next.set + 1)\(sideSuffix): \(loggedReps) reps"
        }
        guard let logged else { throw ShortcutError.noExercise }
        await RestCommands.settle()
        return .result(dialog: "Logged \(logged)")
    }
}

struct StartRestIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start rest timer"
    static let description = IntentDescription("Starts the current exercise's rest, or one of the length you give.")

    @Parameter(title: "Seconds", description: "Leave empty for the exercise's own rest.", inclusiveRange: (5, 3600))
    var seconds: Int?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let timer = await RestController.shared.startRest(seconds: seconds.map(TimeInterval.init)) else {
            throw ShortcutError.noExercise
        }
        return .result(dialog: "Resting \(clockText(timer.endsAt.timeIntervalSince(timer.startedAt)))")
    }
}

enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case noExercise
    var localizedStringResource: LocalizedStringResource { "Open an exercise in Lift Log first." }
}

struct LiftLogShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogNextSetIntent(), phrases: ["Log set in \(.applicationName)"], shortTitle: "Log set", systemImageName: "checkmark.circle")
        AppShortcut(intent: StartRestIntent(), phrases: ["Start rest in \(.applicationName)"], shortTitle: "Start rest timer", systemImageName: "timer")
    }
}
