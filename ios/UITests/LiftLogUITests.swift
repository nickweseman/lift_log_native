import XCTest

/// Drives the real app in the simulator against server/mock-server.mjs (invented data) and keeps screenshots.
/// The Dynamic Island and Lock Screen belong to SpringBoard, so those are checked by screenshot.
@MainActor
final class LiftLogUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        app.terminate() // or it could still save into the fresh data
        _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8790/test/reset")!)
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

    /// A web button with a pressed state (aria-pressed) counts as a switch here, not as a button.
    private func button(_ label: String) -> XCUIElement {
        let types = [XCUIElement.ElementType.button, .switch, .toggle].map { NSNumber(value: $0.rawValue) }
        return app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND elementType IN %@", label, types)).firstMatch
    }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = self.button(label)
        XCTAssertTrue(button.waitForExistence(timeout: 30), "No button \(label)", file: file, line: line)
        button.tap()
    }

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// Asked by iOS once, when the first rest starts.
    private func allowNotifications() {
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
    }

    private func cloud() async throws -> String {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8790/api/sync")!)
        request.setValue("Bearer test-only-sync-code-0001", forHTTPHeaderField: "Authorization")
        return String(decoding: try await URLSession.shared.data(for: request).0, as: UTF8.self)
    }

    /// Scrolls gently so Set 1 clears the bottom rest bar without scrolling under the sticky top header.
    private func scrollUpGently() {
        let web = app.webViews.firstMatch
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        let end = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.27))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    func testLogASetReachesTheBackendAndStartsRest() async throws {
        XCTAssertTrue(button("Back").waitForExistence(timeout: 30))
        shot("01-today")
        tap("Back")
        tap("Test row")
        tap("Complete warm-up 1")
        allowNotifications()
        XCTAssertTrue(app.webViews.staticTexts["Test row · warm-up"].waitForExistence(timeout: 10))
        shot("02-warmup")
        var text = try await cloud()
        XCTAssertFalse(text.contains("\"logged\":true"), "A warm-up was logged as a set")
        scrollUpGently()
        tap("Complete set")
        XCTAssertTrue(app.webViews.staticTexts["1 done"].waitForExistence(timeout: 10), "Set 1 did not check off")
        XCTAssertTrue(app.webViews.buttons["Pause"].waitForExistence(timeout: 10))
        let targetTime = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH '2:2' OR label == '2:30'")).firstMatch
        XCTAssertTrue(targetTime.waitForExistence(timeout: 10), "Working set rest did not start at 2:30 target")
        for _ in 0..<15 where !text.contains("\"logged\":true") {
            try await Task.sleep(for: .seconds(1))
            text = try await cloud()
        }
        XCTAssertTrue(text.contains("\"logged\":true"), "The set did not reach the backend")
        shot("03-set-logged")
    }

    func testSettingsShowsServerAndRestTimerAnd10sOvertimeFlip() async throws {
        tap("Settings")
        XCTAssertTrue(app.webViews.staticTexts["Server"].waitForExistence(timeout: 15), "Server section missing in Settings")
        XCTAssertTrue(app.webViews.staticTexts["Lift Log address"].waitForExistence(timeout: 10), "Lift Log address label missing")
        XCTAssertTrue(button("Save address").waitForExistence(timeout: 10), "Save address button missing")
        shot("04-settings-top")

        app.webViews.firstMatch.swipeUp()
        XCTAssertTrue(app.webViews.staticTexts["Rest timer"].waitForExistence(timeout: 10), "Rest timer section missing in Settings")
        XCTAssertTrue(button("10s").waitForExistence(timeout: 10), "10s rest timer test button missing")
        XCTAssertTrue(button("60s").waitForExistence(timeout: 10), "60s rest timer test button missing")
        XCTAssertTrue(button("2 min").waitForExistence(timeout: 10), "2 min rest timer test button missing")
        shot("05-settings-rest-timer")

        tap("10s")
        allowNotifications()
        XCTAssertTrue(app.webViews.staticTexts["Timer test"].waitForExistence(timeout: 10), "In-app rest bar did not start on 10s test")
        XCTAssertTrue(app.webViews.buttons["Pause"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.buttons["-30s"].waitForExistence(timeout: 10), "-30s button missing from rest bar")
        XCTAssertTrue(app.webViews.buttons["+30s"].waitForExistence(timeout: 10), "+30s button missing from rest bar")
        let activityError = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Live Activity:'")).firstMatch
        XCTAssertFalse(activityError.exists, "Unexpected Live Activity error in Settings")
        shot("06-settings-10s-countdown")

        let overtime = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH '+0:'")).firstMatch
        XCTAssertTrue(overtime.waitForExistence(timeout: 18), "In-app rest timer did not flip to overtime (+0:) at zero")
        shot("07-settings-10s-overtime")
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
        tap("Back")
        tap("Test row")
        tap("Complete warm-up 1") // 30 seconds; unlike a timer test, it offers the next set
        allowNotifications()
        XCTAssertTrue(app.webViews.buttons["Pause"].waitForExistence(timeout: 10))
        shot("10-resting")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        shot("11-island-countdown")
        for _ in 0..<40 where !springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Rest is over'")).firstMatch.exists {
            try await Task.sleep(for: .milliseconds(700))
        }
        shot("12-notification-at-zero")
        try await Task.sleep(for: .seconds(8))
        shot("12-island-overtime")
        let island = springboard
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
        XCTAssertTrue(springboard.staticTexts["OVERTIME"].waitForExistence(timeout: 5), "Lock Screen Live Activity did not flip to OVERTIME (red) at zero")

        // Tap +30s on the Lock Screen while the app stays in the background; must flip back to OVERTIME at zero.
        let plus30 = springboard.buttons["+30s"]
        XCTAssertTrue(plus30.waitForExistence(timeout: 5), "No +30s button on the Lock Screen")
        plus30.tap()
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(springboard.staticTexts["OVERTIME"].exists, "Lock Screen stayed in OVERTIME after tapping +30s")
        XCTAssertNotEqual(app.state, .runningForeground, "Tapping +30s unexpectedly foregrounded the app")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(32))
        shot("14b-island-after-plus30-overtime")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        try await Task.sleep(for: .seconds(1))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        shot("14c-lock-screen-after-plus30-overtime")
        XCTAssertTrue(springboard.staticTexts["OVERTIME"].waitForExistence(timeout: 5), "Lock Screen Live Activity did not flip back to OVERTIME (red) after background +30s")
        XCTAssertNotEqual(app.state, .runningForeground)

        // The button on the Lock Screen logs through the app without opening it.
        let log = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log set, '")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 5), "No Log button on the Lock Screen")
        log.tap()
        var text = ""
        for _ in 0..<20 where !text.contains("\"logged\":true") {
            try await Task.sleep(for: .seconds(1))
            text = try await cloud()
        }
        shot("15-lock-screen-logged")
        XCTAssertTrue(text.contains("\"logged\":true"), "Log on the Lock Screen did not reach the backend")
    }
}

/// Reinstall-over simulator test (A2): CI installs an earlier build (`old0001`), runs `test01SeedEarlierBuild`
/// to verify it and persist local-only rest preferences in localStorage, then installs the current build over it
/// (without uninstalling) and runs `test02VerifyReinstallOverKeepsLocalData` to exercise
/// `BridgeViewController.purgeAssetCacheIfNeeded()` and verify Settings + new build marker + kept local data.
@MainActor
final class LiftLogReinstallUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        app.terminate()
        app.launchEnvironment = [
            "LIFTLOG_TEST_SERVER": "http://127.0.0.1:8790",
            "LIFTLOG_TEST_CODE": "test-only-sync-code-0001",
            "LIFTLOG_KEEP_STATE": "1",
        ]
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func button(_ label: String) -> XCUIElement {
        let types = [XCUIElement.ElementType.button, .switch, .toggle].map { NSNumber(value: $0.rawValue) }
        return app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND elementType IN %@", label, types)).firstMatch
    }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let el = self.button(label)
        XCTAssertTrue(el.waitForExistence(timeout: 30), "No button \(label)", file: file, line: line)
        el.tap()
    }

    private func scrollTo(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        if element.waitForExistence(timeout: 3) && element.isHittable { return true }
        for _ in 0..<maxSwipes {
            app.webViews.firstMatch.swipeUp()
            if element.exists && element.isHittable { return true }
        }
        return element.waitForExistence(timeout: 5)
    }

    func test01SeedEarlierBuild() async throws {
        _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8790/test/reset")!)
        app.launch()
        tap("Settings")
        XCTAssertTrue(app.webViews.staticTexts["Server"].waitForExistence(timeout: 15), "Server section missing in earlier build")
        app.webViews.firstMatch.swipeUp()
        XCTAssertTrue(app.webViews.staticTexts["Rest timer"].waitForExistence(timeout: 10), "Rest timer section missing in earlier build")
        XCTAssertTrue(app.webViews.staticTexts["Lift Log Native · Build old0001"].waitForExistence(timeout: 10), "Expected old0001 build marker")

        tap("Today")
        tap("Back")
        tap("Test row")
        let shorter = button("Shorter rest")
        XCTAssertTrue(scrollTo(shorter), "Could not scroll to Shorter rest control")
        XCTAssertTrue(app.webViews.staticTexts["2:30"].waitForExistence(timeout: 10), "Expected default 2:30 rest target")
        shorter.tap()
        XCTAssertTrue(app.webViews.staticTexts["2:15"].waitForExistence(timeout: 10), "Rest target did not decrease to 2:15")
        shorter.tap()
        XCTAssertTrue(app.webViews.staticTexts["2:00"].waitForExistence(timeout: 10), "Rest target did not decrease to 2:00")
        shot("30-reinstall-before-old0001")
        try await Task.sleep(for: .seconds(1)) // allow WebKit to flush localStorage to disk before process exit
    }

    func test02VerifyReinstallOverKeepsLocalData() async throws {
        app.launch()
        tap("Settings")
        XCTAssertTrue(app.webViews.staticTexts["Server"].waitForExistence(timeout: 15), "Server section missing on first launch after reinstall-over")
        XCTAssertTrue(app.webViews.staticTexts["Lift Log address"].waitForExistence(timeout: 10), "Lift Log address missing after reinstall-over")
        XCTAssertTrue(button("Save address").waitForExistence(timeout: 10), "Save address button missing after reinstall-over")
        shot("31-reinstall-after-settings-top")

        app.webViews.firstMatch.swipeUp()
        XCTAssertTrue(app.webViews.staticTexts["Rest timer"].waitForExistence(timeout: 10), "Rest timer section missing on first launch after reinstall-over")
        XCTAssertTrue(button("10s").waitForExistence(timeout: 10), "10s test button missing after reinstall-over")
        let expectedBuild = ProcessInfo.processInfo.environment["LIFTLOG_EXPECTED_BUILD"] ?? ""
        if !expectedBuild.isEmpty {
            XCTAssertTrue(
                app.webViews.staticTexts["Lift Log Native · Build \(expectedBuild)"].waitForExistence(timeout: 10),
                "Expected new build marker Lift Log Native · Build \(expectedBuild) on first launch after reinstall-over"
            )
        } else {
            let marker = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Lift Log Native · Build '")).firstMatch
            XCTAssertTrue(marker.waitForExistence(timeout: 10), "Build marker missing after reinstall-over")
            XCTAssertNotEqual(marker.label, "Lift Log Native · Build old0001", "Old build marker old0001 remained after reinstall-over")
        }
        XCTAssertFalse(app.webViews.staticTexts["Lift Log Native · Build old0001"].exists, "Stale old0001 build marker still visible")
        shot("32-reinstall-after-settings-rest-timer")

        tap("Today")
        tap("Back")
        tap("Test row")
        let shorter = button("Shorter rest")
        XCTAssertTrue(scrollTo(shorter), "Could not scroll to Exercise details after reinstall-over")
        XCTAssertTrue(app.webViews.staticTexts["2:00"].waitForExistence(timeout: 10), "Local-only rest target 2:00 in localStorage was lost across reinstall-over")
        shot("33-reinstall-after-local-data")
    }
}
