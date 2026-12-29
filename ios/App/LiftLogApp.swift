import Capacitor
import SwiftUI

@main
struct LiftLogApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            screen
                .ignoresSafeArea()
                .background(Color(red: 0.063, green: 0.071, blue: 0.094))
                .preferredColorScheme(.dark)
        }
    }

    @ViewBuilder private var screen: some View {
        if PageHost.isUnitTest { Color.black } else { WebScreen() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    // Runs for background launches too (a Live Activity button or a Watch message), without any screen.
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG
        if PageHost.isUITest, let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        #endif
        RestController.shared.activate()
        return true
    }
}

private struct WebScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> BridgeViewController { PageHost.controller }
    func updateUIViewController(_ controller: BridgeViewController, context: Context) {}
}

/// One web page for the life of the app, so it can also run with no screen (see WatchLink.receive).
@MainActor
enum PageHost {
    static let controller = BridgeViewController()

    static func load() {
        if !isUnitTest { controller.loadViewIfNeeded() }
    }

    #if DEBUG
    /// Run against the test server: every launch starts empty (see also addBootScript).
    static let isUITest = ProcessInfo.processInfo.environment["LIFTLOG_TEST_SERVER"] != nil
    /// Unit tests supply their own workout; the page would replace it.
    static let isUnitTest = ProcessInfo.processInfo.environment["LIFTLOG_UNIT_TEST"] == "1"
    #else
    static let isUnitTest = false
    #endif
}

final class BridgeViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        addBootScript()
        bridge?.registerPluginInstance(LiftLogPlugin())
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.addBootScript() }
        }
    }

    /// Gives the page its server address, sync code and timer before any of its scripts run. Scripts run in
    /// the order added, so after a change a newer one wins if the page ever reloads.
    private func addBootScript() {
        let boot: [String: Any] = [
            "server": Settings.server ?? "",
            "code": Settings.code ?? "",
            "build": Bundle.main.object(forInfoDictionaryKey: "LiftLogBuild") as? String ?? "",
            "state": RestController.shared.webState,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: boot),
              let json = String(data: data, encoding: .utf8) else { return }
        var source = "window.__liftlogBoot = \(json);"
        #if DEBUG
        if PageHost.isUITest { source += "localStorage.clear();" }
        #endif
        webView?.configuration.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
    }
}
