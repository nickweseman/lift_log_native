import Foundation
import Testing
@testable import LiftLogCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func resting(_ seconds: TimeInterval = 120, kind: RestKind = .working) -> RestSession {
    var s = RestSession()
    s.start(key: "set:a:0", label: "Row", kind: kind, seconds: seconds, at: t0)
    return s
}

@Test func countsDownThenUp() {
    let timer = resting().current!
    #expect(timer.remaining(at: at(30)) == 90)
    #expect(timer.overtime(at: at(30)) == 0)
    #expect(!timer.isOver(at: at(119)))
    #expect(timer.isOver(at: at(120)))
    #expect(timer.remaining(at: at(200)) == 0)
    #expect(timer.overtime(at: at(320)) == 200)
}

@Test func totalIsTheSumOfEverySetsOvertime() {
    var s = resting()
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150)) // 30 over
    s.start(key: "set:a:2", label: "Row", kind: .working, seconds: 120, at: at(200)) // early
    s.start(key: "set:b:0", label: "Curl", kind: .working, seconds: 60, at: at(365)) // 45 over
    #expect(s.banked == 75)
    #expect(s.totalOvertime(at: at(435)) == 85)
    let total = s.finish()
    #expect(total == 75) // no set followed the last rest
    #expect(s == RestSession())
}

@Test func warmupsAndTestsNeverCount() {
    for kind in [RestKind.warmup, .test] {
        var s = resting(30, kind: kind)
        #expect(s.current!.overtime(at: at(100)) == 70)
        #expect(s.totalOvertime(at: at(100)) == 0)
        s.stop(at: at(100))
        #expect(s.banked == 0)
    }
}

@Test func warmupStillBanksTheWorkingRestBeforeIt() {
    var s = resting()
    s.start(key: "warmup:b:0", label: "Curl", kind: .warmup, seconds: 60, at: at(140))
    #expect(s.banked == 20)
}

@Test func pauseFreezesCountdownAndOvertime() {
    var s = resting()
    s.togglePause(at: at(100))
    #expect(s.current!.remaining(at: at(500)) == 20)
    s.togglePause(at: at(500))
    #expect(s.current!.endsAt == at(520))
    s.togglePause(at: at(530))
    #expect(s.totalOvertime(at: at(900)) == 10)
    s.togglePause(at: at(900))
    #expect(s.totalOvertime(at: at(905)) == 15)
}

@Test func extendAddsTimeOrErasesOvertime() {
    var s = resting()
    s.extend(at: at(10))
    #expect(s.current!.endsAt == at(150))
    s.extend(at: at(250)) // 100 over
    #expect(s.current!.remaining(at: at(250)) == 30)
    #expect(s.totalOvertime(at: at(250)) == 0)
}

@Test func extendWhilePausedStaysPaused() {
    var s = resting()
    s.togglePause(at: at(150))
    s.extend(at: at(400))
    #expect(s.current!.remaining(at: at(400)) == 30)
    s.togglePause(at: at(500))
    #expect(s.current!.remaining(at: at(500)) == 30)
}

@Test func extendKeepsOvertimeOfEarlierSets() {
    var s = resting()
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150))
    s.extend(at: at(400))
    #expect(s.totalOvertime(at: at(400)) == 30)
}

@Test func undoRestoresTheRestBefore() {
    var s = resting()
    let before = s
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150))
    s.undoStart(key: "set:a:0") // not the running one
    #expect(s.current!.key == "set:a:1")
    s.undoStart(key: "set:a:1")
    #expect(s.current == before.current)
    #expect(s.banked == 0)
    #expect(s.totalOvertime(at: at(160)) == 40)
}

@Test func undoOfTheOnlyRestClearsIt() {
    var s = resting()
    s.undoStart(key: "set:a:0")
    #expect(s.current == nil)
}

@Test func stopKeepsOvertime() {
    var s = resting()
    s.stop(at: at(130))
    #expect(s.current == nil)
    #expect(s.banked == 10)
}

@Test func controlsDoNothingWithoutARest() {
    var s = RestSession()
    s.togglePause(at: t0)
    s.extend(at: t0)
    s.stop(at: t0)
    #expect(s == RestSession())
}

@Test func forgottenRestIsDropped() {
    var s = resting()
    s.dropIfAbandoned(at: at(120 + 4 * 3600))
    #expect(s.current != nil)
    s.dropIfAbandoned(at: at(121 + 4 * 3600))
    #expect(s.current == nil)
}

@Test func hapticMarks() {
    var s = resting()
    #expect(s.nextMark(after: at(5)) == at(120))
    #expect(s.nextMark(after: at(120)) == at(180))
    #expect(s.nextMark(after: at(200)) == at(240))
    s.togglePause(at: at(200))
    #expect(s.nextMark(after: at(200)) == nil)
}

@Test func survivesSavingAndLoading() throws {
    var s = resting()
    s.start(key: "set:a:1", label: "Row", kind: .working, seconds: 120, at: at(150))
    var loaded = try JSONDecoder().decode(RestSession.self, from: JSONEncoder().encode(s))
    #expect(loaded == s)
    loaded.undoStart(key: "set:a:1")
    #expect(loaded.current?.key == "set:a:0")
}

@Test func clockFormat() {
    #expect(clockText(0) == "0:00")
    #expect(clockText(65.9) == "1:05")
    #expect(clockText(3725) == "1:02:05")
    #expect(clockText(-3) == "0:00")
}

@Test func watchEventsAreHandledOnce() {
    var log = EventLog()
    let event = WatchEvent(at: t0)
    let first = log.accept(event), second = log.accept(event)
    #expect(first)
    #expect(!second)
    for _ in 0..<300 { _ = log.accept(WatchEvent(at: t0)) }
    #expect(log.events.count == EventLog.kept)
}

@Test func serverAddress() {
    #expect(ServerAddress.normalize(" lift.example.com/ ") == "https://lift.example.com")
    #expect(ServerAddress.normalize("https://Lift.example.com/api/sync?x=1") == "https://lift.example.com")
    #expect(ServerAddress.normalize("https://lift.example.com:8443") == "https://lift.example.com:8443")
    for bad in ["", "http://lift.example.com", "ftp://a.b", "https://user:pw@a.b", "nonsense", "http://localhost:1"] {
        #expect(ServerAddress.normalize(bad) == nil, "\(bad)")
    }
    #expect(ServerAddress.normalize("http://127.0.0.1:8790", allowLocalHTTP: true) == "http://127.0.0.1:8790")
    #expect(ServerAddress.normalize("http://a.b", allowLocalHTTP: true) == nil)
}
