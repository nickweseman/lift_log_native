import Capacitor
import SwiftUI
import WebKit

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
        if PageHost.resetUITestState, let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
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
    /// Run against the test server: every launch starts empty unless LIFTLOG_KEEP_STATE=1 (reinstall-over test).
    static let isUITest = ProcessInfo.processInfo.environment["LIFTLOG_TEST_SERVER"] != nil
    static let resetUITestState = isUITest && ProcessInfo.processInfo.environment["LIFTLOG_KEEP_STATE"] != "1"
    /// Unit tests supply their own workout; the page would replace it.
    static let isUnitTest = ProcessInfo.processInfo.environment["LIFTLOG_UNIT_TEST"] == "1"
    #else
    static let isUnitTest = false
    #endif
}

/// Purges WKWebView asset/network caches on fresh install or reinstall-over when LiftLogBuild changes,
/// while explicitly preserving localStorage, IndexedDB, and cookies (workouts, rest targets, warm-ups).
@MainActor
enum WebAssetCache {
    static let lastBuildKey = "lastLoadedBuild"
    static let cacheDataTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache,
        WKWebsiteDataTypeMemoryCache,
        WKWebsiteDataTypeOfflineWebApplicationCache,
        WKWebsiteDataTypeFetchCache,
        WKWebsiteDataTypeServiceWorkerRegistrations,
    ]

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "LiftLogBuild") as? String ?? "dev"
    }

    static func needsPurge(currentBuild: String = currentBuild, defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: lastBuildKey) != currentBuild
    }

    static func markLoaded(build: String = currentBuild, defaults: UserDefaults = .standard) {
        defaults.set(build, forKey: lastBuildKey)
    }
}

final class BridgeViewController: CAPBridgeViewController {
    private var purgedForCurrentBuild = false

    override func capacitorDidLoad() {
        addBootScript()
        bridge?.registerPluginInstance(LiftLogPlugin())
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.addBootScript() }
        }
        purgeAssetCacheIfNeeded()
    }

    private func purgeAssetCacheIfNeeded() {
        let build = WebAssetCache.currentBuild
        guard !purgedForCurrentBuild, WebAssetCache.needsPurge(currentBuild: build) else { return }
        purgedForCurrentBuild = true
        URLCache.shared.removeAllCachedResponses()
        WKWebsiteDataStore.default().removeData(ofTypes: WebAssetCache.cacheDataTypes, modifiedSince: .distantPast) { [weak self] in
            MainActor.assumeIsolated {
                WebAssetCache.markLoaded(build: build)
                guard let self, let webView = self.webView else { return }
                if let url = self.bridge?.config.appStartServerURL {
                    _ = webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60))
                } else {
                    webView.reloadFromOrigin()
                }
            }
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
        if PageHost.resetUITestState { source += "localStorage.clear();" }
        #endif
        webView?.configuration.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
    }
}
