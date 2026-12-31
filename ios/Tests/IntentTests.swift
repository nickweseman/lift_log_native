import ActivityKit
import LiftLogCore
import SwiftUI
import XCTest
@testable import LiftLog

/// Runs the real Live Activity, notification and Shortcuts intents inside the app, without its web page.
@MainActor
final class IntentTests: XCTestCase {
    private let rest = RestController.shared

    override func setUp() async throws {
        let rows = [8, 7, 6].map { Workout.SetRow(weight: "135 lb", reps: $0) }
        let pending = rest.webState["pending"] as? [[String: Any]] ?? []
        let ids = Set(pending.compactMap { ($0["id"] as? String).flatMap(UUID.init) })
        rest.change { $0 = RestSession() }
        rest.setWorkout(Workout(current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows),
        ]), applied: ids)
        await RestCommands.settle()
    }

    /// ActivityKit updates `activity.content` asynchronously after `live.update(content)` returns.
    private func waitForLiveActivity(label: String, timeout: Duration = .seconds(5)) async -> Activity<RestActivityAttributes>? {
        let deadline = ContinuousClock.now + timeout
        while true {
            let active = Activity<RestActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
            if let matched = active.first(where: { $0.content.state.timer.label == label }) { return matched }
            if ContinuousClock.now >= deadline { return active.first }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private var pending: [[String: Any]] { rest.webState["pending"] as? [[String: Any]] ?? [] }

    func testLogSetIsQueuedOnceAndRestartsTheRest() async throws {
        rest.change { $0.start(key: "x", label: "Old", kind: .working, seconds: 60, at: .now.addingTimeInterval(-100)) }
        let next = try XCTUnwrap(rest.next)
        _ = try await LogSetIntent(next).perform()
        _ = try await LogSetIntent(next).perform() // double tap on the same button
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0]["exercise"] as? String, "t1")
        XCTAssertEqual(pending[0]["reps"] as? Int, 8)
        XCTAssertEqual(rest.session.current?.key, "set:t1:0")
        XCTAssertEqual(try XCTUnwrap(rest.session.current).remaining(at: .now), 150, accuracy: 3)
        XCTAssertEqual(rest.session.banked, 40, accuracy: 3)
        XCTAssertEqual(rest.next?.set, 1)
    }

    func testAdjustRepsChangesWhatIsLogged() async throws {
        _ = try await AdjustRepsIntent(1).perform()
        _ = try await AdjustRepsIntent(1).perform()
        _ = try await AdjustRepsIntent(-1).perform()
        XCTAssertEqual(rest.next?.reps, 9)
        _ = try await LogSetIntent(XCTUnwrap(rest.next)).perform()
        XCTAssertEqual(pending.last?["reps"] as? Int, 9)
        XCTAssertEqual(rest.next?.reps, 7)
    }

    func testExtendErasesOvertime() async throws {
        rest.change { $0.start(key: "x", label: "Row", kind: .working, seconds: 60, at: .now.addingTimeInterval(-105)) }
        XCTAssertEqual(rest.session.totalOvertime(at: .now), 45, accuracy: 3)
        _ = try await ExtendRestIntent().perform()
        XCTAssertEqual(rest.session.totalOvertime(at: .now), 0)
        XCTAssertEqual(try XCTUnwrap(rest.session.current).remaining(at: .now), 30, accuracy: 3)
    }

    func testPauseTogglesTheRest() async throws {
        rest.change { $0.start(key: "x", label: "Row", kind: .working, seconds: 60, at: .now) }
        _ = try await TogglePauseIntent().perform()
        XCTAssertNotNil(rest.session.current?.pausedAt)
        _ = try await TogglePauseIntent().perform()
        XCTAssertNil(rest.session.current?.pausedAt)
    }

    func testShortcuts() async throws {
        let log = LogNextSetIntent()
        log.reps = 12
        _ = try await log.perform()
        XCTAssertEqual(pending.last?["reps"] as? Int, 12)
        _ = try await StartRestIntent().perform()
        XCTAssertEqual(try XCTUnwrap(rest.session.current).remaining(at: .now), 150, accuracy: 3)
        rest.setWorkout(Workout(), applied: Set(pending.compactMap { ($0["id"] as? String).flatMap(UUID.init) }))
        do {
            _ = try await LogNextSetIntent().perform()
            XCTFail("Logged a set with no exercise")
        } catch {}
    }

    func testLiveActivityStartsForSetCheckAnd10sTimerTest() async throws {
        rest.change { $0.start(key: "test", label: "Timer test", kind: .test, seconds: 10, at: .now) }
        await RestCommands.settle()
        XCTAssertEqual(rest.webState["activityError"] as? String, "")
        let testTimer = try XCTUnwrap(rest.session.current)
        XCTAssertEqual(testTimer.label, "Timer test")
        XCTAssertEqual(testTimer.kind, .test)
        XCTAssertEqual(testTimer.remaining(at: .now), 10, accuracy: 3)
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let live = await waitForLiveActivity(label: "Timer test")
            XCTAssertNotNil(live, "Expected active Live Activity for 10s timer test")
            XCTAssertEqual(live?.content.state.timer.label, "Timer test")
        }

        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 150, at: .now) }
        await RestCommands.settle()
        XCTAssertEqual(rest.webState["activityError"] as? String, "")
        let workTimer = try XCTUnwrap(rest.session.current)
        XCTAssertEqual(workTimer.label, "Test row")
        XCTAssertEqual(workTimer.kind, .working)
        XCTAssertEqual(workTimer.remaining(at: .now), 150, accuracy: 3)
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let live = await waitForLiveActivity(label: "Test row")
            XCTAssertNotNil(live, "Expected active Live Activity for working set")
            XCTAssertEqual(live?.content.state.timer.label, "Test row")
        }
    }

    func testWatchPayloadEncodesWorkoutAndTimerState() throws {
        var session = RestSession()
        let start = Date.now
        session.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 150, at: start)
        let workout = Workout(category: "Back", current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: [
                .init(weight: "135 lb", reps: 8, logged: true),
                .init(weight: "135 lb", reps: 8, logged: false),
            ]),
        ])
        let payload = PhoneState(workout: workout, rest: session, handled: [], haptics: true)
        let encoded = try XCTUnwrap(WatchMessage.encode(fitting: payload))
        let decoded = try XCTUnwrap(WatchMessage.decode(PhoneState.self, from: encoded))
        XCTAssertEqual(decoded.workout.currentExercise?.name, "Test row")
        XCTAssertEqual(decoded.workout.currentExercise?.loggedCount, 1)
        XCTAssertEqual(decoded.rest.current?.label, "Test row")
        XCTAssertEqual(decoded.rest.current?.kind, .working)
        XCTAssertEqual(try XCTUnwrap(decoded.rest.current).remaining(at: start), 150, accuracy: 0.5)
    }

    /// The Watch draws this layout itself, so here it is drawn at the Smart Stack's documented sizes.
    func testSmartStackLayoutScreenshots() throws {
        let next = NextSet(exercise: "t1", name: "Test row", set: 2, weight: "135 lb", reps: 8)
        func state(_ left: TimeInterval, _ label: String, paused: Bool = false, next: NextSet?) -> RestFace {
            let start = Date.now
            return RestFace(.init(timer: RestTimer(key: "k", label: label, kind: .working, startedAt: start, endsAt: start.addingTimeInterval(left),
                                                   pausedAt: paused ? start : nil), banked: 65, next: next), isStale: false)
        }
        let faces = [state(95, "Test row", next: next), state(-42, "Test row", next: next),
                     state(95, "Incline press · Hammer Strength", paused: true, next: next), state(10, "Timer test", next: nil)]
        for (name, size) in [("40mm", CGSize(width: 152, height: 69.5)), ("44mm", CGSize(width: 173, height: 76.5))] {
            let gallery = VStack(spacing: 10) {
                ForEach(faces.indices, id: \.self) { i in
                    SmartStackRest(rest: faces[i]).frame(width: size.width, height: size.height)
                        .background(faces[i].background, in: .rect(cornerRadius: 18))
                }
            }
            .padding(12).background(Color(white: 0.25)).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: gallery)
            renderer.scale = 3
            let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
            attachment.name = "smart-stack-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

extension NextSet {
    init(exercise: String, name: String, set: Int, weight: String, reps: Int) {
        self = QuickLog().next(in: Workout(current: exercise, exercises: [
            .init(id: exercise, name: name, groups: [], restSeconds: 150,
                  sets: (0..<set).map { _ in .init(weight: weight, reps: reps, logged: true) } + [.init(weight: weight, reps: reps)]),
        ]))!
    }
}
