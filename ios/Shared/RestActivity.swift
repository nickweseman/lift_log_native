import ActivityKit
import AppIntents
import Foundation
import LiftLogCore

/// Compiled into the app (which starts and updates it) and the widget extension (which draws it).
struct RestActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var timer: RestTimer
        /// Overtime of earlier rests this workout, in seconds.
        var banked: TimeInterval
    }
}

/// Buttons on the Live Activity. iOS runs these in the app's process, where the handler is set.
@MainActor
enum RestCommands {
    static var togglePause: () -> Void = {}
    static var extend: () -> Void = {}
}

struct TogglePauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or resume rest"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { RestCommands.togglePause() }
        return .result()
    }
}

struct ExtendRestIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Add 30 seconds"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { RestCommands.extend() }
        return .result()
    }
}
