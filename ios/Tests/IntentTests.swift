import ActivityKit
import LiftLogCore
import SwiftUI
import WebKit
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
        rest.setAllowanceConfig(setup: SetAllowance.defaultSetup, perRep: SetAllowance.defaultPerRep)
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
            if let matched = active.first(where: { $0.content.state.timer?.label == label }) { return matched }
            if ContinuousClock.now >= deadline { return active.first }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private var pending: [[String: Any]] { rest.webState["pending"] as? [[String: Any]] ?? [] }

    func testLogSetIsQueuedOnceAndRestartsTheRest() async throws {
        // Old rest: 60s target + 42s allowance (8 logged reps) + 40s overtime = 142s ago -> banks 40s
        rest.change { $0.start(key: "x", label: "Old", kind: .working, seconds: 60, allowanceSeconds: 42, at: .now.addingTimeInterval(-142)) }
        let next = try XCTUnwrap(rest.next)
        _ = try await LogSetIntent(next).perform()
        _ = try await LogSetIntent(next).perform() // double tap on the same button
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0]["exercise"] as? String, "t1")
        XCTAssertEqual(pending[0]["reps"] as? Int, 8)
        XCTAssertEqual(rest.session.current?.key, "set:t1:0")
        XCTAssertEqual(try XCTUnwrap(rest.session.current).remaining(at: .now), 150, accuracy: 3)
        // Previous-set proxy: set 0 logged 8 reps -> 10 + 4*8 = 42s allowance (even though set 1 is prefilled at 7)
        XCTAssertEqual(try XCTUnwrap(rest.session.current).allowanceSeconds, 42)
        XCTAssertEqual(try XCTUnwrap(rest.session.current).allowanceReps, 8)
        XCTAssertEqual(rest.session.banked, 40, accuracy: 3)
        XCTAssertEqual(rest.next?.set, 1)
    }

    /// The Watch records one Apple Health workout per session, so finishing twice must not end or open another.
    func testSessionOpensAtTheFirstSetAndFinishesOnce() async throws {
        _ = rest.finish()
        let ended = rest.sessions.ended.count
        XCTAssertNil(rest.sessions.open)
        _ = try await LogSetIntent(XCTUnwrap(rest.next)).perform()
        let id = try XCTUnwrap(rest.sessions.open).id
        rest.change { $0.togglePause(at: .now) } // pausing the rest does not touch the session
        XCTAssertEqual(rest.sessions.open?.id, id)
        _ = rest.finish()
        _ = rest.finish()
        XCTAssertNil(rest.sessions.open)
        XCTAssertEqual(rest.sessions.ended.first?.id, id)
        XCTAssertEqual(rest.sessions.ended.count, min(10, ended + 1))
    }

    func testAdjustRepsChangesWhatIsLoggedAndUpdatesAllowance() async throws {
        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 150, allowanceSeconds: 42, allowanceReps: 8, at: .now) }
        _ = try await AdjustRepsIntent(1).perform()
        _ = try await AdjustRepsIntent(1).perform()
        _ = try await AdjustRepsIntent(-1).perform()
        XCTAssertEqual(rest.next?.reps, 9)
        // Allowance immediately recomputed for edited 9 reps: 10 + 4*9 = 46s
        XCTAssertEqual(rest.session.current?.allowanceSeconds, 46)
        _ = try await LogSetIntent(XCTUnwrap(rest.next)).perform()
        XCTAssertEqual(pending.last?["reps"] as? Int, 9)
        XCTAssertEqual(rest.next?.reps, 7)
        // Previous-set proxy: set 0 was logged with 9 reps -> defaults to 46s even though set 1 is prefilled at 7
        XCTAssertEqual(rest.session.current?.allowanceSeconds, 46)
        XCTAssertEqual(rest.session.current?.allowanceReps, 9)
        // Changing allowance settings preserves the 9-rep proxy (15 + 4*9 = 51s, not jumping to unedited 7)
        rest.setAllowanceConfig(setup: 15, perRep: 4)
        XCTAssertEqual(rest.session.current?.allowanceSeconds, 51)
        rest.setAllowanceConfig(setup: SetAllowance.defaultSetup, perRep: SetAllowance.defaultPerRep)
        XCTAssertEqual(rest.session.current?.allowanceSeconds, 46)
        // Explicitly editing set 1 reps with -/+ switches display to the edited count (7 -> 6 -> 34s)
        _ = try await AdjustRepsIntent(-1).perform()
        XCTAssertEqual(rest.next?.reps, 6)
        XCTAssertEqual(rest.session.current?.allowanceSeconds, 34)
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

    func testWatchPauseSyncsWithPhoneLiveActivityAndResumesFromEitherSurface() async throws {
        // 1. Pause during set-time allowance from Watch -> phone session + Live Activity reflect paused amber allowance.
        let allowanceStart = Date.now.addingTimeInterval(-75) // 60s rest + 42s allowance -> 15s into allowance
        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 60, allowanceSeconds: 42, allowanceReps: 8, at: allowanceStart) }
        await RestCommands.settle()
        let allowancePauseAt = Date.now
        rest.receiveWatchEvents([WatchEvent(at: allowancePauseAt, kind: .togglePause, exercise: "t1", restKey: "set:t1:0", paused: true)])
        await RestCommands.settle()
        let pausedAllowance = try XCTUnwrap(rest.session.current)
        XCTAssertNotNil(pausedAllowance.pausedAt)
        XCTAssertEqual(pausedAllowance.phase(at: allowancePauseAt.addingTimeInterval(300)), .allowance)
        let allowanceFace = RestFace(.init(timer: pausedAllowance, banked: rest.session.banked, next: rest.next, phase: pausedAllowance.phase(at: allowancePauseAt)), isStale: false)
        XCTAssertTrue(allowanceFace.isPaused)
        XCTAssertEqual(allowanceFace.phase, .allowance)
        XCTAssertEqual(allowanceFace.status, "Paused")
        XCTAssertEqual(rest.session.totalOvertime(at: allowancePauseAt.addingTimeInterval(300)), 0)
        XCTAssertTrue(pending.isEmpty, "Watch pause must not queue a pending workout write")

        // 2. Pause during overtime from Watch -> phone session + Live Activity reflect paused overtime; overage freezes.
        let start = Date.now.addingTimeInterval(-117) // 60s rest + 42s allowance (8 reps) + 15s overtime
        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 60, allowanceSeconds: 42, allowanceReps: 8, at: start) }
        await RestCommands.settle()
        let pauseAt = Date.now
        rest.receiveWatchEvents([WatchEvent(at: pauseAt, kind: .togglePause, exercise: "t1", restKey: "set:t1:0", paused: true)])
        await RestCommands.settle()
        XCTAssertNotNil(rest.session.current?.pausedAt)
        XCTAssertTrue(pending.isEmpty, "Watch pause must not queue a pending workout write")
        let pausedTimer = try XCTUnwrap(rest.session.current)
        let pausedFace = RestFace(.init(timer: pausedTimer, banked: rest.session.banked, next: rest.next, phase: pausedTimer.phase(at: pauseAt)), isStale: false)
        XCTAssertTrue(pausedFace.isPaused)
        XCTAssertEqual(pausedFace.phase, .overtime)
        XCTAssertEqual(pausedFace.status, "Paused")
        XCTAssertEqual(rest.session.totalOvertime(at: pauseAt.addingTimeInterval(300)), pausedTimer.overtime(at: pauseAt), accuracy: 0.5)

        // 3. Resume from phone Live Activity intent -> unpaused on phone.
        _ = try await TogglePauseIntent().perform()
        XCTAssertNil(rest.session.current?.pausedAt)

        // 4. Pause from phone Live Activity intent, then resume from Watch -> unpaused cleanly.
        _ = try await TogglePauseIntent().perform()
        XCTAssertNotNil(rest.session.current?.pausedAt)
        rest.receiveWatchEvents([WatchEvent(at: .now, kind: .togglePause, exercise: "t1", restKey: "set:t1:0", paused: false)])
        await RestCommands.settle()
        XCTAssertNil(rest.session.current?.pausedAt)
        XCTAssertTrue(pending.isEmpty)

        // 5. Pause from Watch, then log next set (8 reps -> 42s allowance) -> next rest starts unpaused and overage freezes at pausedAt.
        let secondPause = Date.now
        rest.receiveWatchEvents([WatchEvent(at: secondPause, kind: .togglePause, exercise: "t1", restKey: "set:t1:0", paused: true)])
        await RestCommands.settle()
        let frozenOver = rest.session.totalOvertime(at: secondPause)
        let next = try XCTUnwrap(rest.next)
        _ = try await LogSetIntent(next).perform()
        XCTAssertNil(rest.session.current?.pausedAt, "Next set's rest must start unpaused")
        XCTAssertEqual(rest.session.banked, frozenOver, accuracy: 1.0)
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
            XCTAssertEqual(live?.content.state.timer?.label, "Timer test")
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
            XCTAssertEqual(live?.content.state.timer?.label, "Test row")
        }
    }

    func testWatchPayloadEncodesWorkoutAndTimerState() throws {
        var session = RestSession()
        let start = Date.now
        session.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 150, at: start)
        let warmups: [Workout.WarmupStep] = [
            .init(label: "10 reps @ 25%", seconds: 30, done: true),
            .init(label: "5 reps @ 50%", seconds: 60, done: false),
            .init(label: "3 reps @ 75%", seconds: 60, done: false),
        ]
        let workout = Workout(category: "Back", current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: [
                .init(weight: "135 lb", reps: 8, logged: true),
                .init(weight: "135 lb", reps: 8, logged: false),
            ], bodyPart: "Back", warmups: warmups),
        ])
        let payload = PhoneState(workout: workout, rest: session, handled: [], haptics: true)
        let encoded = try XCTUnwrap(WatchMessage.encode(fitting: payload))
        let decoded = try XCTUnwrap(WatchMessage.decode(PhoneState.self, from: encoded))
        XCTAssertEqual(decoded.workout.currentExercise?.name, "Test row")
        XCTAssertEqual(decoded.workout.currentExercise?.loggedCount, 1)
        XCTAssertEqual(decoded.workout.currentExercise?.bodyPart, "Back")
        XCTAssertEqual(decoded.workout.currentExercise?.warmups, warmups)
        XCTAssertEqual(decoded.rest.current?.label, "Test row")
        XCTAssertEqual(decoded.rest.current?.kind, .working)
        XCTAssertEqual(decoded.rest.sessionStartedAt, start)
        XCTAssertEqual(try XCTUnwrap(decoded.rest.current).remaining(at: start), 150, accuracy: 0.5)
    }

    func testWebAssetCachePurgesOnlyCachesOnBuildChange() {
        let suite = "liftlog.test.webcache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(WebAssetCache.needsPurge(currentBuild: "aaa1111", defaults: defaults))
        WebAssetCache.markLoaded(build: "aaa1111", defaults: defaults)
        XCTAssertFalse(WebAssetCache.needsPurge(currentBuild: "aaa1111", defaults: defaults))
        XCTAssertTrue(WebAssetCache.needsPurge(currentBuild: "bbb2222", defaults: defaults))

        // Must never wipe localStorage, IndexedDB, or cookies (workout data and local rest prefs).
        XCTAssertFalse(WebAssetCache.cacheDataTypes.contains(WKWebsiteDataTypeLocalStorage))
        XCTAssertFalse(WebAssetCache.cacheDataTypes.contains(WKWebsiteDataTypeIndexedDBDatabases))
        XCTAssertFalse(WebAssetCache.cacheDataTypes.contains(WKWebsiteDataTypeCookies))
        XCTAssertTrue(WebAssetCache.cacheDataTypes.contains(WKWebsiteDataTypeDiskCache))
        XCTAssertTrue(WebAssetCache.cacheDataTypes.contains(WKWebsiteDataTypeServiceWorkerRegistrations))
    }

    func testLiveActivityOvertimeStateFlipsColorAndStatus() async throws {
        let futureTimer = RestTimer(key: "k", label: "Test row", kind: .working, startedAt: .now,
                                    endsAt: .now.addingTimeInterval(60), allowanceSeconds: 38)
        let countdownFace = RestFace(.init(timer: futureTimer, banked: 0, next: nil, phase: .resting), isStale: false)
        let allowanceFace = RestFace(.init(timer: futureTimer, banked: 0, next: nil, phase: .allowance), isStale: false)
        let overtimeFace = RestFace(.init(timer: futureTimer, banked: 0, next: nil, phase: .overtime), isStale: false)
        XCTAssertEqual(countdownFace.phase, .resting)
        XCTAssertEqual(countdownFace.status, "Rest")
        XCTAssertEqual(allowanceFace.phase, .allowance)
        XCTAssertEqual(allowanceFace.status, "Set time")
        XCTAssertEqual(overtimeFace.phase, .overtime)
        XCTAssertTrue(overtimeFace.isOver)
        XCTAssertEqual(overtimeFace.status, "OVERTIME")
        XCTAssertNotEqual(countdownFace.color, allowanceFace.color)
        XCTAssertNotEqual(allowanceFace.color, overtimeFace.color)
        XCTAssertNotEqual(countdownFace.color, overtimeFace.color)

        // Short 2s rest crosses zero while awake: phaseTimer must push `phase = .overtime` into ActivityKit.
        rest.change { $0.start(key: "test", label: "Zero flip", kind: .test, seconds: 2, at: .now) }
        await RestCommands.settle()
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let live = await waitForLiveActivity(label: "Zero flip")
            XCTAssertNotNil(live)
            XCTAssertEqual(live?.content.state.phase, .resting)
            let deadline = ContinuousClock.now + .seconds(6)
            var flipped = false
            while ContinuousClock.now < deadline {
                if let current = Activity<RestActivityAttributes>.activities.first(where: { $0.content.state.timer?.label == "Zero flip" }),
                   current.content.state.isOvertime {
                    flipped = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(flipped, "Expected ActivityKit ContentState.phase to flip to .overtime at zero")
        }
    }

    func testBackgroundExtendAndWarmupRequestBackgroundTimeAndFlipOvertime() async throws {
        let rows = [8, 7, 6].map { Workout.SetRow(weight: "135 lb", reps: $0) }
        let warmups: [Workout.WarmupStep] = [
            .init(label: "10 reps @ 25%", seconds: 30, done: false),
            .init(label: "5 reps @ 50%", seconds: 60, done: false),
            .init(label: "3 reps @ 75%", seconds: 60, done: false),
        ]
        rest.setWorkout(Workout(current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows, bodyPart: "Back", warmups: warmups),
        ]), applied: [])

        let origIsBackground = rest.isAppBackgrounded
        let origBegin = rest.beginZeroTask
        let origEnd = rest.endZeroTask
        var nextTaskId = 100
        var started: [UIBackgroundTaskIdentifier] = []
        var ended: [UIBackgroundTaskIdentifier] = []
        rest.isAppBackgrounded = { true }
        rest.beginZeroTask = { _, _ in
            nextTaskId += 1
            let id = UIBackgroundTaskIdentifier(rawValue: nextTaskId)
            started.append(id)
            return id
        }
        rest.endZeroTask = { id in
            ended.append(id)
        }
        defer {
            rest.change { $0 = RestSession() }
            rest.isAppBackgrounded = origIsBackground
            rest.beginZeroTask = origBegin
            rest.endZeroTask = origEnd
        }

        // 1. +30s tapped on Live Activity while app is already in the background (from overtime -> 30s left).
        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 60, at: .now.addingTimeInterval(-75)) }
        XCTAssertFalse(rest.hasZeroBackgroundTask, "Already-overtime timer should not hold a background zero task")
        _ = try await ExtendRestIntent().perform()
        XCTAssertTrue(rest.hasZeroBackgroundTask, "+30s in background must request background time for zero crossing")
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(try XCTUnwrap(rest.session.current).remaining(at: .now), 30, accuracy: 3)

        // 2. 30s warm-up received from Watch while app is already in the background.
        rest.change { $0 = RestSession() }
        XCTAssertFalse(rest.hasZeroBackgroundTask)
        XCTAssertEqual(ended, started)
        rest.receiveWatchEvents([WatchEvent(at: .now, kind: .warmup, exercise: "t1", set: 0)])
        await RestCommands.settle()
        XCTAssertEqual(rest.session.current?.kind, .warmup)
        XCTAssertTrue(rest.hasZeroBackgroundTask, "30s warm-up from Watch in background must request background time")
        XCTAssertEqual(started.count, 2)

        // 3. Long 150s working rest (>35s window) in background ends the old task and does not hold one.
        let next = try XCTUnwrap(rest.next)
        _ = try await LogSetIntent(next).perform()
        XCTAssertEqual(try XCTUnwrap(rest.session.current).remaining(at: .now), 150, accuracy: 3)
        XCTAssertFalse(rest.hasZeroBackgroundTask, "Long >35s rest must not hold a background task")
        XCTAssertEqual(ended.count, 2)

        // 4. Short 2s rest in background holds the task, flips ActivityKit ContentState.isOvertime at zero, then ends it.
        rest.change { $0.start(key: "test", label: "BG zero flip", kind: .test, seconds: 2, at: .now) }
        await RestCommands.settle()
        XCTAssertTrue(rest.hasZeroBackgroundTask)
        XCTAssertEqual(started.count, 3)
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline && rest.hasZeroBackgroundTask {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(rest.hasZeroBackgroundTask, "Background task must end after zeroTimer updates ActivityKit")
        XCTAssertEqual(ended.count, 3)
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let live = await waitForLiveActivity(label: "BG zero flip")
            XCTAssertEqual(live?.content.state.isOvertime, true, "Expected isOvertime == true after background zero flip")
        }
    }

    func testLiveActivityRelevanceScoreAcrossStates() async throws {
        let nextRow = NextSet(exercise: "t1", name: "Test row", set: 1, weight: "135 lb", reps: 8)
        let nextDips = NextSet(exercise: "t2", name: "Chest Dips", set: 0, weight: "", reps: 10)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Closed session with no active timer produces no Live Activity content (even if an exercise is open).
        let idle = RestSession()
        XCTAssertNil(LiveActivityDriver.makeContent(for: idle, next: nextDips, exerciseName: "Chest Dips", at: t0))

        // Looking at an exercise on RestController with nothing logged must NOT open a session or create content.
        let rows = [8, 7, 6].map { Workout.SetRow(weight: "135 lb", reps: $0) }
        rest.setWorkout(Workout(category: "Back", current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows),
            .init(id: "t2", name: "Chest Dips", groups: ["Chest & Abs"], restSeconds: 150, sets: rows),
        ]), applied: [])
        await RestCommands.settle()
        XCTAssertFalse(rest.hasOpenSession)
        XCTAssertNil(LiveActivityDriver.makeContent(for: rest.session, next: rest.next, exerciseName: rest.currentExerciseName, at: t0))

        // Active countdown (90s rest + 38s allowance -> endsAt = t0+90, overtimeStartsAt = t0+128)
        // sets maximum relevanceScore (100), phase = .resting, and staleDate == endsAt.
        var session = RestSession()
        session.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 90, allowanceSeconds: 38, allowanceReps: 7, at: t0)
        let countdown = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: session, next: nextRow, exerciseName: "Test row", at: t0.addingTimeInterval(10)
        ))
        XCTAssertEqual(countdown.relevanceScore, RestSession.ActivityRelevance.activeSession)
        XCTAssertEqual(countdown.state.phase, .resting)
        XCTAssertFalse(countdown.state.isOvertime)
        XCTAssertEqual(countdown.staleDate, t0.addingTimeInterval(90))
        XCTAssertEqual(RestFace(countdown.state, isStale: false).displayName, "Test row")

        // Switching the current exercise updates displayName to the new exercise WITHOUT touching
        // startedAt, endsAt, or overtimeStartsAt.
        let switched = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: session, next: nextDips, exerciseName: "Chest Dips", at: t0.addingTimeInterval(25)
        ))
        XCTAssertEqual(switched.relevanceScore, RestSession.ActivityRelevance.activeSession)
        XCTAssertEqual(switched.state.timer?.startedAt, t0)
        XCTAssertEqual(switched.state.timer?.endsAt, t0.addingTimeInterval(90))
        XCTAssertEqual(switched.state.timer?.overtimeStartsAt, t0.addingTimeInterval(128))
        XCTAssertEqual(RestFace(switched.state, isStale: false).displayName, "Chest Dips")

        // Set-time allowance phase (t0+105, between endsAt=90 and overtimeStartsAt=128) holds max
        // relevanceScore (100), phase = .allowance, and staleDate == overtimeStartsAt.
        let allowance = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: session, next: nextDips, exerciseName: "Chest Dips", at: t0.addingTimeInterval(105)
        ))
        XCTAssertEqual(allowance.relevanceScore, RestSession.ActivityRelevance.activeSession)
        XCTAssertEqual(allowance.state.phase, .allowance)
        XCTAssertFalse(allowance.state.isOvertime)
        XCTAssertEqual(allowance.staleDate, t0.addingTimeInterval(128))
        // Verify 3-phase RestFace presentation anchored to Date.now so assertions never depend on wall-clock date.
        let liveTimer = RestTimer(key: "k", label: "Test row", kind: .working, startedAt: .now,
                                  endsAt: .now.addingTimeInterval(90), allowanceSeconds: 38, allowanceReps: 7)
        let allowanceFace = RestFace(.init(timer: liveTimer, banked: 0, next: nextDips, phase: .allowance, exerciseName: "Chest Dips"), isStale: false)
        XCTAssertEqual(allowanceFace.displayName, "Chest Dips")
        XCTAssertEqual(allowanceFace.phase, .allowance)
        XCTAssertEqual(allowanceFace.status, "Set time")
        XCTAssertEqual(allowanceFace.color, RestFace.allowanceColor)

        // Paused during allowance still holds maximum relevanceScore (100), keeps .allowance, and clears staleDate.
        session.togglePause(at: t0.addingTimeInterval(105))
        let paused = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: session, next: nextRow, exerciseName: "Test row", at: t0.addingTimeInterval(105)
        ))
        XCTAssertEqual(paused.relevanceScore, RestSession.ActivityRelevance.activeSession)
        XCTAssertEqual(paused.state.phase, .allowance)
        XCTAssertNil(paused.staleDate)

        // Resumed and past target + allowance (overtime) stays at maximum relevanceScore (100) with phase = .overtime.
        session.togglePause(at: t0.addingTimeInterval(125)) // shifts endsAt to 110, overtimeStartsAt to 148
        let overtime = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: session, next: nextRow, exerciseName: "Test row", at: t0.addingTimeInterval(170)
        ))
        XCTAssertEqual(overtime.relevanceScore, RestSession.ActivityRelevance.activeSession)
        XCTAssertEqual(overtime.state.phase, .overtime)
        XCTAssertTrue(overtime.state.isOvertime)
        XCTAssertNil(overtime.staleDate)

        // No-timer gap in a real open session (after Stop or final set) stays alive at max relevanceScore (100).
        session.stop(at: t0.addingTimeInterval(180))
        let openNoTimer = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: session, next: nextDips, exerciseName: "Chest Dips", at: t0.addingTimeInterval(185)
        ))
        XCTAssertEqual(openNoTimer.relevanceScore, RestSession.ActivityRelevance.activeSession)
        XCTAssertNil(openNoTimer.state.timer)
        XCTAssertEqual(openNoTimer.state.phase, .resting)
        XCTAssertFalse(openNoTimer.state.isOvertime)
        XCTAssertNil(openNoTimer.staleDate)
        let openFace = RestFace(openNoTimer.state, isStale: false)
        XCTAssertEqual(openFace.displayName, "Chest Dips")
        XCTAssertEqual(openFace.status, "Session active")
        XCTAssertFalse(openFace.hasTimer)
        XCTAssertFalse(openFace.isOver)
        XCTAssertEqual(openFace.color, RestFace.restColor)

        // Abandoned open session (>12h idle) expires and produces no Live Activity content.
        session.dropIfAbandoned(at: t0.addingTimeInterval(12 * 3600 + 1))
        XCTAssertFalse(session.hasOpenSession)
        XCTAssertNil(LiveActivityDriver.makeContent(for: session, next: nextDips, exerciseName: "Chest Dips", at: t0.addingTimeInterval(12 * 3600 + 1)))

        // RestController exercise switch updates currentExerciseName while preserving timer.startedAt,
        // timer.endsAt, and timer.overtimeStartsAt.
        let loggedRows = [
            Workout.SetRow(weight: "135 lb", reps: 8, logged: true),
            Workout.SetRow(weight: "135 lb", reps: 7),
            Workout.SetRow(weight: "135 lb", reps: 6),
        ]
        rest.setWorkout(Workout(category: "Back", current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: loggedRows),
            .init(id: "t2", name: "Chest Dips", groups: ["Chest & Abs"], restSeconds: 150, sets: rows),
        ]), applied: [])
        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 150, allowanceSeconds: 42, allowanceReps: 8, at: .now) }
        await RestCommands.settle()
        XCTAssertTrue(rest.hasOpenSession)
        let startedAtBeforeSwitch = try XCTUnwrap(rest.session.current?.startedAt)
        let endsAtBeforeSwitch = try XCTUnwrap(rest.session.current?.endsAt)
        let overtimeStartsAtBeforeSwitch = try XCTUnwrap(rest.session.current?.overtimeStartsAt)

        rest.setWorkout(Workout(category: "Back", current: "t2", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: loggedRows),
            .init(id: "t2", name: "Chest Dips", groups: ["Chest & Abs"], restSeconds: 150, sets: rows),
        ]), applied: [])
        await RestCommands.settle()
        XCTAssertEqual(rest.currentExerciseName, "Chest Dips")
        XCTAssertEqual(rest.session.current?.startedAt, startedAtBeforeSwitch)
        XCTAssertEqual(rest.session.current?.endsAt, endsAtBeforeSwitch)
        XCTAssertEqual(rest.session.current?.overtimeStartsAt, overtimeStartsAtBeforeSwitch)
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let switchDeadline = ContinuousClock.now + .seconds(5)
            var matched: Activity<RestActivityAttributes>?
            while ContinuousClock.now < switchDeadline {
                if let current = Activity<RestActivityAttributes>.activities.first(where: {
                    ($0.activityState == .active || $0.activityState == .stale)
                        && $0.content.state.exerciseName == "Chest Dips"
                }) {
                    matched = current
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNotNil(matched, "Expected Live Activity exerciseName to update to Chest Dips")
            XCTAssertEqual(matched?.content.relevanceScore, RestSession.ActivityRelevance.activeSession)
            XCTAssertEqual(matched?.content.state.timer?.endsAt, endsAtBeforeSwitch)
            XCTAssertEqual(matched?.content.state.timer?.overtimeStartsAt, overtimeStartsAtBeforeSwitch)
        }

        // Finishing the session clears hasOpenSession and ends the Live Activity.
        _ = rest.finish()
        await RestCommands.settle()
        XCTAssertFalse(rest.hasOpenSession)
        XCTAssertNil(rest.session.current)
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let endDeadline = ContinuousClock.now + .seconds(5)
            var ended = false
            while ContinuousClock.now < endDeadline {
                let active = Activity<RestActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
                if active.isEmpty {
                    ended = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(ended, "Expected Live Activity to end when session finishes")
        }

        // Opening an exercise immediately after finishing must NOT reopen the session.
        rest.setWorkout(Workout(category: "Back", current: "t2", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows),
            .init(id: "t2", name: "Chest Dips", groups: ["Chest & Abs"], restSeconds: 150, sets: rows),
        ]), applied: [])
        await RestCommands.settle()
        XCTAssertFalse(rest.hasOpenSession)
        XCTAssertNil(LiveActivityDriver.makeContent(for: rest.session, next: rest.next, exerciseName: rest.currentExerciseName))

        // Workout finished externally in the PWA on the same day (cloud pull clears sets and category
        // without finishSession, while localStorage still retains current="t1") must also close the session.
        rest.setWorkout(Workout(category: "Back", current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: loggedRows),
        ]), applied: [])
        rest.change { $0.start(key: "set:t1:0", label: "Test row", kind: .working, seconds: 150, at: .now) }
        await RestCommands.settle()
        XCTAssertTrue(rest.hasOpenSession)
        rest.setWorkout(Workout(category: nil, current: "t1", exercises: [
            .init(id: "t1", name: "Test row", groups: ["Back"], restSeconds: 150, sets: rows),
        ]), applied: [])
        await RestCommands.settle()
        XCTAssertFalse(rest.hasOpenSession)
        XCTAssertNil(rest.session.current)
    }

    func testContentStateCodableRoundTripWithExerciseNameAndNilTimer() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let timer = RestTimer(key: "set:t1:0", label: "Test row", kind: .working,
                              startedAt: t0, endsAt: t0.addingTimeInterval(150),
                              allowanceSeconds: 42, allowanceReps: 8)
        let next = NextSet(exercise: "t2", name: "Chest Dips", set: 0, weight: "", reps: 10)

        // 1. Active timer + allowance phase + switched exerciseName + setProgress survives encode/decode intact.
        let progress = SetProgress(completed: 2, total: 3, inProgress: false)
        let withTimer = RestActivityAttributes.ContentState(
            timer: timer, banked: 35, next: next, phase: .allowance, exerciseName: "Chest Dips · Matrix", setProgress: progress
        )
        let encodedWithTimer = try JSONEncoder().encode(withTimer)
        let decodedWithTimer = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: encodedWithTimer)
        XCTAssertEqual(decodedWithTimer, withTimer)
        XCTAssertEqual(decodedWithTimer.timer, timer)
        XCTAssertEqual(decodedWithTimer.phase, .allowance)
        XCTAssertEqual(decodedWithTimer.exerciseName, "Chest Dips · Matrix")
        XCTAssertEqual(decodedWithTimer.setProgress, progress)
        XCTAssertEqual(decodedWithTimer.banked, 35)
        XCTAssertEqual(decodedWithTimer.next, next)
        let face = RestFace(decodedWithTimer, isStale: false)
        XCTAssertEqual(face.compactDisplayName, "Chest Dips")
        XCTAssertEqual(face.setProgress, progress)

        // 2. Open no-timer gap (timer == nil) + exerciseName survives encode/decode intact.
        let withoutTimer = RestActivityAttributes.ContentState(
            timer: nil, banked: 50, next: next, phase: .resting, exerciseName: "Chest Dips"
        )
        let encodedWithoutTimer = try JSONEncoder().encode(withoutTimer)
        let decodedWithoutTimer = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: encodedWithoutTimer)
        XCTAssertEqual(decodedWithoutTimer, withoutTimer)
        XCTAssertNil(decodedWithoutTimer.timer)
        XCTAssertEqual(decodedWithoutTimer.phase, .resting)
        XCTAssertEqual(decodedWithoutTimer.exerciseName, "Chest Dips")
        XCTAssertEqual(decodedWithoutTimer.banked, 50)

        // 3. Legacy payload using `isOvertime: true` without `phase` or `exerciseName` still decodes cleanly.
        let timerJSON = String(data: try JSONEncoder().encode(timer), encoding: .utf8)!
        let legacyJSON = #"{"timer":\#(timerJSON),"banked":20,"isOvertime":true}"#
        let decodedLegacy = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.timer, timer)
        XCTAssertEqual(decodedLegacy.banked, 20)
        XCTAssertEqual(decodedLegacy.phase, .overtime)
        XCTAssertTrue(decodedLegacy.isOvertime)
        XCTAssertNil(decodedLegacy.exerciseName)
    }

    func testFinalWorkingSetStopsRestTimer() async throws {
        // Log sets 0 and 1 (each starts a rest), then log final set 2 (must stop the rest and bank overtime).
        for expectedSet in 0..<2 {
            let next = try XCTUnwrap(rest.next)
            XCTAssertEqual(next.set, expectedSet)
            _ = try await LogSetIntent(next).perform()
            XCTAssertNotNil(rest.session.current)
        }
        // Final set has 6 reps -> 10 + 4*6 = 34s allowance. 60s target + 34s allowance + 25s overtime = 119s ago.
        rest.change { $0.start(key: "set:t1:1", label: "Test row", kind: .working, seconds: 60, allowanceSeconds: 34, at: .now.addingTimeInterval(-119)) }
        let finalSet = try XCTUnwrap(rest.next)
        XCTAssertEqual(finalSet.set, 2)
        _ = try await LogSetIntent(finalSet).perform()
        XCTAssertNil(rest.session.current, "Rest timer must stop after the final working set")
        XCTAssertEqual(rest.session.banked, 25, accuracy: 3)
        // Session remains open between exercises, so Live Activity stays alive at max relevance without timing.
        XCTAssertTrue(rest.hasOpenSession)
        let between = try XCTUnwrap(LiveActivityDriver.makeContent(
            for: rest.session, next: rest.next, exerciseName: rest.currentExerciseName
        ))
        XCTAssertNil(between.state.timer)
        XCTAssertFalse(between.state.isOvertime)
        XCTAssertEqual(between.relevanceScore, RestSession.ActivityRelevance.activeSession)
    }

    /// The Watch draws this layout itself, so here it is drawn at the Smart Stack's documented sizes.
    func testSmartStackLayoutScreenshots() throws {
        let next = NextSet(exercise: "t1", name: "Test row", set: 2, weight: "135 lb", reps: 8)
        func state(_ left: TimeInterval, _ label: String, allowance: TimeInterval = 42, paused: Bool = false, next: NextSet?) -> RestFace {
            let start = Date.now
            let endsAt = start.addingTimeInterval(left)
            let startedAt = left >= 0 ? start : endsAt.addingTimeInterval(-120)
            let timer = RestTimer(key: "k", label: label, kind: .working, startedAt: startedAt, endsAt: endsAt,
                                  allowanceSeconds: allowance, pausedAt: paused ? start : nil)
            return RestFace(.init(timer: timer, banked: 65, next: next, phase: timer.phase(at: start), exerciseName: label), isStale: false)
        }
        let noTimerFace = RestFace(.init(timer: nil, banked: 65, next: next, phase: .resting, exerciseName: "Chest Dips"), isStale: false)
        let faces = [
            state(95, "Test row", next: next),
            state(-15, "Test row", allowance: 42, next: next), // allowance (amber, 27s remaining)
            state(-84, "Test row", allowance: 42, next: next), // overtime (red, +0:42)
            state(95, "Incline press · Hammer Strength", paused: true, next: next),
            noTimerFace,
            state(10, "Timer test", allowance: 0, next: nil),
        ]
        XCTAssertEqual(faces[0].phase, .resting)
        XCTAssertEqual(faces[1].phase, .allowance)
        XCTAssertEqual(faces[2].phase, .overtime)
        XCTAssertFalse(faces[4].hasTimer)
        XCTAssertEqual(faces[4].displayName, "Chest Dips")
        for face in faces {
            guard let timer = face.timer else { continue }
            let resting = timer.watchTimerInterval(for: .resting)
            let allowance = timer.watchTimerInterval(for: .allowance)
            let overtime = timer.watchTimerInterval(for: .overtime)
            XCTAssertLessThanOrEqual(resting.lowerBound, resting.upperBound)
            XCTAssertLessThanOrEqual(allowance.lowerBound, allowance.upperBound)
            XCTAssertLessThanOrEqual(overtime.lowerBound, overtime.upperBound)
            XCTAssertEqual(resting.upperBound, timer.endsAt)
            XCTAssertEqual(resting.upperBound, allowance.lowerBound)
            XCTAssertEqual(allowance.upperBound, timer.overtimeStartsAt)
            XCTAssertEqual(allowance.upperBound, overtime.lowerBound)
            XCTAssertEqual(overtime.upperBound.timeIntervalSince(timer.overtimeStartsAt), RestSession.abandonedAfter, accuracy: 0.5)
        }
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
