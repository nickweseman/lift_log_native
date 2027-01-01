import LiftLogCore
import UIKit
import UserNotifications

/// The notification at zero, with its buttons. With the phone locked, iOS shows it on the Watch instead.
/// Its sound is a silent file: that makes the phone vibrate without a sound (the spec rules sounds out).
@MainActor
final class RestNotifier: NSObject {
    private static let id = "rest-zero", withLog = "rest-log", withoutLog = "rest"
    private static let log = "log", extend = "extend"

    func activate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let log = UNNotificationAction(identifier: Self.log, title: "Log set")
        let extend = UNNotificationAction(identifier: Self.extend, title: "+30s")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.withLog, actions: [log, extend], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.withoutLog, actions: [extend], intentIdentifiers: []),
        ])
    }

    func schedule(_ timer: RestTimer?, next: NextSet?) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.id])
        guard let timer else { return center.removeDeliveredNotifications(withIdentifiers: [Self.id]) }
        let wait = timer.endsAt.timeIntervalSinceNow
        guard wait > 0 else { return }
        center.removeDeliveredNotifications(withIdentifiers: [Self.id])
        guard timer.pausedAt == nil else { return }

        let content = UNMutableNotificationContent()
        content.title = timer.label
        content.body = "Rest is over." + (next.map { " Next: \($0.name == timer.label ? "" : $0.name + " · ")\($0.title) × \($0.repsText)" } ?? "")
        content.categoryIdentifier = next == nil ? Self.withoutLog : Self.withLog
        content.userInfo = next.map {
            var info: [String: Any] = ["exercise": $0.exercise, "set": $0.set]
            if let side = $0.side { info["side"] = side.rawValue }
            return info
        } ?? [:]
        content.sound = Settings.haptics ? UNNotificationSound(named: UNNotificationSoundName("silence.wav")) : nil
        let request = UNNotificationRequest(identifier: Self.id, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false))
        center.add(request)
        askOnce(then: request)
    }

    /// iOS asks for permission the first time a rest starts with the app open.
    private func askOnce(then request: UNNotificationRequest) {
        guard UIApplication.shared.applicationState == .active, !PageHost.isUnitTest else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined,
                  (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }
}

extension RestNotifier: UNUserNotificationCenterDelegate {
    /// With the app open, the rest bar already shows it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier, exercise = info["exercise"] as? String, set = info["set"] as? Int
        let side = (info["side"] as? String).flatMap(Side.init(rawValue:))
        await MainActor.run {
            if action == Self.log, let exercise, let set { RestCommands.log(exercise, set, side) }
            if action == Self.extend { RestCommands.extend() }
        }
        await RestCommands.settle()
    }
}
