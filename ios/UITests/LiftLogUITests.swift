import XCTest

/// Drives the real app in the simulator against server/mock-server.mjs (invented data) and keeps screenshots.
/// The Dynamic Island and Lock Screen belong to SpringBoard, so those are checked by screenshot.
@MainActor
final class LiftLogUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        executionTimeAllowance = 150
        app.launchEnvironment = [
            "LIFTLOG_TEST_SERVER": "http://127.0.0.1:8790",
            "LIFTLOG_TEST_CODE": "test-only-sync-code-0001",
        ]
        if name.contains("Watch") { app.launchEnvironment["LIFTLOG_TEST_WATCH_LOG"] = "t2" }
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30), "No button \(label)", file: file, line: line)
        button.tap()
    }

    private func cloud() async throws -> String {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8790/api/sync")!)
        request.setValue("Bearer test-only-sync-code-0001", forHTTPHeaderField: "Authorization")
        return String(decoding: try await URLSession.shared.data(for: request).0, as: UTF8.self)
    }

    func testLogASetReachesTheBackendAndStartsRest() async throws {
        shot("01-today")
        tap("Back")
        tap("Test row")
        tap("Complete warm-up 1")
        XCTAssertTrue(app.webViews.staticTexts["Test row · warm-up"].waitForExistence(timeout: 10))
        shot("02-warmup")
        var text = try await cloud()
        XCTAssertFalse(text.contains("\"logged\":true"), "A warm-up was logged as a set")
        tap("Complete set")
        XCTAssertTrue(app.webViews.buttons["Pause"].waitForExistence(timeout: 10))
        for _ in 0..<15 where !text.contains("\"logged\":true") {
            try await Task.sleep(for: .seconds(1))
            text = try await cloud()
        }
        XCTAssertTrue(text.contains("\"logged\":true"), "The set did not reach the backend")
        shot("03-set-logged")
    }

    /// The event is made up inside the app (RestController.logFromWatchForTest), 12 seconds after launch.
    func testWatchSetIsSavedWhileThePhoneAppIsInTheBackground() async throws {
        XCTAssertTrue(app.webViews.buttons["Settings"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        var text = ""
        for _ in 0..<30 where !text.contains("\"reps\":13") {
            try await Task.sleep(for: .seconds(1))
            text = try await cloud()
        }
        XCTAssertNotEqual(app.state, .runningForeground)
        XCTAssertTrue(text.contains("\"reps\":13"), "The Watch set did not reach the backend from the background")
        shot("20-watch-set-in-background")
    }

    func testLiveActivityFlipsAtZeroInBackground() async throws {
        tap("Settings")
        tap("10s")
        XCTAssertTrue(app.webViews.buttons["Pause"].waitForExistence(timeout: 10))
        shot("10-settings-resting")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        shot("11-island-countdown")
        try await Task.sleep(for: .seconds(12))
        shot("12-island-overtime")
        let island = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035))
        island.press(forDuration: 1.2)
        try await Task.sleep(for: .seconds(1))
        shot("13-island-expanded")
        XCUIDevice.shared.press(.home)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        try await Task.sleep(for: .seconds(1))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        shot("14-lock-screen")
    }
}
