import Capacitor
import LiftLogCore
import UIKit

/// The commands the web page can call (web/native/). Timer commands answer with the new state.
@objc(LiftLogPlugin)
final class LiftLogPlugin: CAPPlugin, CAPBridgedPlugin {
    let identifier = "LiftLogPlugin"
    let jsName = "LiftLogNative"
    let pluginMethods: [CAPPluginMethod] = [
        "getState", "startRest", "stopForFinalSet", "undoRest", "togglePause", "shorten", "extend", "stop",
        "finishSession", "restoreSessionTimer", "resetSession", "setAllowance", "setAllowanceConfig",
        "setWorkout", "setHaptics", "setServer", "setCode", "sync", "shareFile",
    ].map { CAPPluginMethod(name: $0, returnType: CAPPluginReturnPromise) }

    override func load() {
        NotificationCenter.default.addObserver(forName: RestController.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.notifyListeners("state", data: RestController.shared.webState) }
        }
    }

    /// Capacitor calls plugins off the main thread; the timer lives on it.
    private func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    private func change(_ call: CAPPluginCall, tap: Bool = false, before: @escaping @MainActor () -> Void = {},
                        _ body: @escaping (inout RestSession) -> Void) {
        onMain {
            before()
            RestController.shared.change(body)
            if tap { RestController.shared.tap() }
            call.resolve(RestController.shared.webState)
        }
    }

    @objc func getState(_ call: CAPPluginCall) {
        onMain { call.resolve(RestController.shared.webState) }
    }

    @objc func startRest(_ call: CAPPluginCall) {
        guard let key = call.getString("key"), let label = call.getString("label"),
              let kind = call.getString("kind").flatMap(RestKind.init), let seconds = call.getDouble("seconds"),
              (1...3600).contains(seconds) else { return call.reject("Bad rest") }
        let allowance = max(0, call.getDouble("allowance") ?? 0)
        let allowanceReps = call.getInt("allowanceReps").map { max(0, $0) }
        let previousAllowance = call.getDouble("previousAllowance").map { max(0, $0) }
        change(call, tap: true, before: { RestController.shared.noteLogged(key) }) {
            $0.start(key: key, label: label, kind: kind, seconds: seconds,
                     allowanceSeconds: allowance, allowanceReps: allowanceReps,
                     previousAllowance: previousAllowance, at: .now)
        }
    }

    @objc func stopForFinalSet(_ call: CAPPluginCall) {
        let key = call.getString("key") ?? ""
        let previousAllowance = call.getDouble("previousAllowance").map { max(0, $0) }
        change(call, tap: true, before: { RestController.shared.noteLogged(key) }) {
            $0.stopForFinalSet(key: key, previousAllowance: previousAllowance, at: .now)
        }
    }

    @objc func setAllowance(_ call: CAPPluginCall) {
        guard let seconds = call.getDouble("seconds"), seconds >= 0, seconds <= 3600 else {
            return call.reject("Bad allowance")
        }
        let reps = call.getInt("reps").map { max(0, $0) }
        change(call) { $0.setAllowance(seconds, reps: reps) }
    }

    @objc func setAllowanceConfig(_ call: CAPPluginCall) {
        let requestedSetup = call.getDouble("setup")
        let requestedPerRep = call.getDouble("perRep")
        onMain {
            let setup = requestedSetup ?? Settings.allowanceSetup
            let perRep = requestedPerRep ?? Settings.allowancePerRep
            RestController.shared.setAllowanceConfig(setup: setup, perRep: perRep)
            call.resolve(RestController.shared.webState)
        }
    }

    @objc func undoRest(_ call: CAPPluginCall) {
        let key = call.getString("key") ?? ""
        change(call, before: { RestController.shared.noteUndone(key) }) { $0.undoStart(key: key) }
    }

    @objc func togglePause(_ call: CAPPluginCall) { change(call) { $0.togglePause(at: .now) } }
    @objc func shorten(_ call: CAPPluginCall) { change(call) { $0.shorten(at: .now) } }
    @objc func extend(_ call: CAPPluginCall) { change(call) { $0.extend(at: .now) } }
    @objc func stop(_ call: CAPPluginCall) { change(call) { $0.stop(at: .now) } }

    @objc func finishSession(_ call: CAPPluginCall) {
        onMain {
            let summary = RestController.shared.finishSummary()
            let startedMs: Any = summary.startedAt.map { ($0.timeIntervalSince1970 * 1000).rounded() } ?? NSNull()
            call.resolve(RestController.shared.webState.merging([
                "overtime": summary.overtime,
                "finishedSessionStartedAt": startedMs,
            ]) { $1 })
        }
    }

    @objc func restoreSessionTimer(_ call: CAPPluginCall) {
        let startedAt: Date? = call.getDouble("startedAt").flatMap { ms in
            ms.isFinite && ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
        }
        let overage: TimeInterval? = call.getDouble("overageSeconds").flatMap { seconds in
            seconds.isFinite && seconds >= 0 ? seconds : nil
        }
        change(call) { $0.restore(startedAt: startedAt, banked: overage, at: .now) }
    }

    @objc func resetSession(_ call: CAPPluginCall) {
        let keepStartedAt: Date? = call.getDouble("keepStartedAt").flatMap { ms in
            ms.isFinite && ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
        }
        onMain {
            RestController.shared.resetSession(keepingStartedAt: keepStartedAt)
            call.resolve(RestController.shared.webState)
        }
    }

    private struct WorkoutMessage: Decodable {
        var workout: Workout
        /// Watch events already saved into it.
        var applied: [UUID]
    }

    @objc func setWorkout(_ call: CAPPluginCall) {
        let message: WorkoutMessage
        do {
            let values = ["workout": call.getObject("workout") ?? [:], "applied": call.getArray("applied") ?? []] as [String: Any]
            message = try JSONDecoder().decode(WorkoutMessage.self, from: JSONSerialization.data(withJSONObject: values))
        } catch { return call.reject("The Watch could not be updated: \(error)") }
        onMain {
            RestController.shared.setWorkout(message.workout, applied: Set(message.applied))
            call.resolve(RestController.shared.webState)
        }
    }

    @objc func setHaptics(_ call: CAPPluginCall) {
        let on = call.getBool("on") ?? true
        onMain {
            RestController.shared.setHaptics(on)
            call.resolve(RestController.shared.webState)
        }
    }

    @objc func setServer(_ call: CAPPluginCall) {
        let text = call.getString("url") ?? ""
        onMain {
            guard let server = ServerAddress.normalize(text, allowLocalHTTP: Settings.allowLocalHTTP) else {
                return call.reject("Enter an address that starts with https://")
            }
            do {
                try Settings.setServer(server)
                call.resolve(["server": server])
            } catch { call.reject(error.localizedDescription) }
        }
    }

    @objc func setCode(_ call: CAPPluginCall) {
        let code = call.getString("code") ?? ""
        onMain {
            do {
                try Settings.setCode(code)
                call.resolve()
            } catch { call.reject(error.localizedDescription) }
        }
    }

    @objc func sync(_ call: CAPPluginCall) {
        let method = call.getString("method") ?? "GET", code = call.getString("code") ?? "", body = call.getString("body") ?? ""
        Task { @MainActor in
            guard let server = Settings.server else { return call.reject("No server address set") }
            do {
                let answer = try await SyncClient.send(server: server, method: method, code: code, body: body)
                call.resolve(["status": answer.status, "body": answer.body])
            } catch { call.reject(error.localizedDescription) }
        }
    }

    @objc func shareFile(_ call: CAPPluginCall) {
        let name = (call.getString("name") ?? "lift-log.json").replacingOccurrences(of: "/", with: "-")
        let text = call.getString("text") ?? ""
        onMain { [weak self] in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do { try Data(text.utf8).write(to: file) } catch { return call.reject(error.localizedDescription) }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            self?.bridge?.viewController?.present(sheet, animated: true)
            call.resolve()
        }
    }
}
