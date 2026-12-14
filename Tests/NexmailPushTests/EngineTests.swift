import XCTest
@testable import NexmailPush

private let key = "nxa_" + String(repeating: "a", count: 32)

private final class MemoryStore: StateStore, @unchecked Sendable {
    var loaded: Loaded = .none
    func load() -> Loaded { loaded }
    func save(_ state: InstallState) { loaded = .state(state) }
    var state: InstallState? {
        if case .state(let s) = loaded { return s }
        return nil
    }
}

private final class FakeServer: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(path: String, body: [String: Any])] = []
    var answers: [String: [Answer]] = [:]
    var during: ((String) -> Void)?

    func post(_ path: String, appKey: String, body: [String: Any]) async -> Answer {
        let answer: Answer = lock.withLock {
            calls.append((path, body))
            guard var queue = answers[path], !queue.isEmpty else { return .ok() }
            let first = queue.removeFirst()
            answers[path] = queue
            return first
        }
        during?(path)
        return answer
    }

    var paths: [String] { lock.withLock { calls.map(\.path) } }
    func reset() { lock.withLock { calls = [] } }
}

private final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

private final class Errors: @unchecked Sendable {
    var all: [NexmailError] = []
}

final class EngineTests: XCTestCase {
    private var store = MemoryStore()
    private var server = FakeServer()
    private var clock = Clock()
    private var errors = Errors()

    override func setUp() {
        store = MemoryStore()
        server = FakeServer()
        clock = Clock()
        errors = Errors()
    }

    private func engine() -> Engine {
        let (clock, errors) = (clock, errors)
        return Engine(store: store, transport: server, now: { clock.now }, report: { errors.all.append($0) })
    }

    private func started() async -> Engine {
        let engine = engine()
        engine.start(appKey: key)
        await engine.settle()
        return engine
    }

    func testRegistersThenLogsIn() async {
        let engine = engine()
        engine.login(userId: "u1", signature: "s")
        engine.start(appKey: key)
        await engine.settle()
        XCTAssertEqual(server.paths, ["register", "login"])
        XCTAssertEqual(server.calls[1].body["userId"] as? String, "u1")
        XCTAssertEqual(server.calls[0].body["installId"] as? String, server.calls[1].body["installId"] as? String)
        XCTAssertNil(store.state?.pendingPerson, "the signature is not kept once used")
    }

    func testRefusesASecretKeyAndAWrongOne() async {
        let engine = engine()
        XCTAssertFalse(engine.start(appKey: "nxm_secret"))
        XCTAssertFalse(engine.start(appKey: "nxa_short"))
        await engine.settle()
        XCTAssertEqual(errors.all, [.secretKeyInApp, .invalidAppKey])
        XCTAssertTrue(server.paths.isEmpty)
    }

    func testOfflineLoginThenLogoutOnlyLogsOut() async {
        let engine = await started()
        server.reset()
        server.answers["login"] = [.later(after: nil)]
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        engine.logout()
        await engine.settle()
        XCTAssertEqual(server.paths, ["login", "logout"])
        XCTAssertNil(store.state?.userId)
    }

    func testLogoutDuringALoginStillLogsOut() async {
        let engine = await started()
        server.during = { path in if path == "login" { engine.logout() } }
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertEqual(server.paths.suffix(2), ["login", "logout"])
        XCTAssertNil(store.state?.userId)
    }

    func testARefusedLoginStillTakesTheLastPersonOff() async {
        let engine = await started()
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        server.reset()
        server.answers["login"] = [.refused(code: "invalid_signature")]
        engine.login(userId: "u2", signature: "bad")
        await engine.settle()
        XCTAssertEqual(server.paths, ["login", "logout"])
        XCTAssertEqual(errors.all, [.invalidSignature])
    }

    func testLoginAtEachStartIsSentOnceADay() async {
        let engine = await started()
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        server.reset()
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertTrue(server.paths.isEmpty)
        clock.now += Engine.refreshEvery + 1
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertEqual(server.paths, ["register", "login"])
    }

    func testRegistersAgainWhenTheServerForgotTheInstall() async {
        let engine = await started()
        server.reset()
        server.answers["login"] = [.refused(code: "not_registered")]
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertEqual(server.paths, ["login", "register", "login"])
        XCTAssertEqual(store.state?.userId, "u1")
    }

    func testNeverLoopsOnAServerThatKeepsForgetting() async {
        let engine = await started()
        server.reset()
        server.answers["login"] = Array(repeating: .refused(code: "not_registered"), count: 5)
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertEqual(server.paths, ["login", "register", "login"])
        XCTAssertEqual(errors.all, [.refused(code: "not_registered")])
    }

    func testARefusedAppAsksOnceUntilTheNextForeground() async {
        server.answers["register"] = [.refused(code: "unauthorized")]
        let engine = await started()
        engine.setToken("ab")
        await engine.settle()
        XCTAssertEqual(server.paths, ["register"])
        XCTAssertEqual(errors.all, [.invalidAppKey])
        engine.resume()
        await engine.settle()
        XCTAssertEqual(server.paths, ["register", "register"])
    }

    func testWaitsAsLongAsTheServerAsks() async {
        server.answers["register"] = [.later(after: 60)]
        let engine = await started()
        engine.setToken("ab")
        await engine.settle()
        XCTAssertEqual(server.paths, ["register"])
        clock.now += 61
        engine.resume()
        await engine.settle()
        XCTAssertEqual(server.paths, ["register", "register"])
    }

    func testSendsOnlyAChangedRegistration() async {
        let engine = await started()
        engine.setToken("ab")
        await engine.settle()
        server.reset()
        engine.setToken("ab")
        engine.update(describing: Registration())
        await engine.settle()
        XCTAssertTrue(server.paths.isEmpty)
        engine.update(describing: Registration(permission: "granted"))
        await engine.settle()
        XCTAssertEqual(server.calls.last?.body["token"] as? String, "ab")
        XCTAssertEqual(server.calls.last?.body["permission"] as? String, "granted")
        engine.badgeCleared()
        await engine.settle()
        XCTAssertEqual(server.calls.last?.body["badge"] as? Int, 0)
        XCTAssertNil(store.state?.pendingBadge)
    }

    func testAnOpenOutlivesTheApp() async {
        let first = await started()
        server.answers["opened"] = [.later(after: nil)]
        first.opened(messageId: "m1")
        await first.settle()
        server.reset()
        _ = await started()
        XCTAssertEqual(server.paths, ["opened"])
        XCTAssertEqual(store.state?.pendingOpens, [])
    }

    func testALockedPhoneNeverMakesASecondInstall() async {
        store.loaded = .locked
        let engine = await started()
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertTrue(server.paths.isEmpty)
        let saved = InstallState(appKey: key)
        store.loaded = .state(saved)
        engine.resume()
        await engine.settle()
        XCTAssertEqual(server.paths, ["register", "login"])
        XCTAssertEqual(store.state?.installId, saved.installId)
    }

    func testAnotherAppKeyStartsOver() async {
        _ = await started()
        let first = store.state?.installId
        let engine = engine()
        engine.start(appKey: "nxa_" + String(repeating: "b", count: 32))
        await engine.settle()
        XCTAssertNotEqual(store.state?.installId, first)
    }

    func testRefusesAUserIdTheServerWould() async {
        let engine = await started()
        for id in ["", " u1", "u1\n", "u\n1", String(repeating: "x", count: 256)] {
            engine.login(userId: id, signature: "s")
        }
        await engine.settle()
        XCTAssertEqual(errors.all, Array(repeating: .invalidUserId, count: 5))
        XCTAssertEqual(server.paths, ["register"])
    }

    // MARK: What people do

    private func loggedIn(_ userId: String = "u1") async -> Engine {
        let engine = await started()
        engine.login(userId: userId, signature: "s")
        await engine.settle()
        server.reset()
        return engine
    }

    private func names(_ call: Int) -> [String] {
        (server.calls[call].body["events"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }

    func testTheFirstEventGoesAtOnceAndTheNextOnesTogether() async {
        let engine = await loggedIn()
        engine.track("A", properties: ["n": 1, "at": clock.now], value: 2.5)
        await engine.settle()
        let event = (server.calls[0].body["events"] as? [[String: Any]])?.first
        XCTAssertEqual(event?["time"] as? String, "2027-01-15T08:00:00.000Z")
        XCTAssertEqual(event?["value"] as? Double, 2.5)
        XCTAssertEqual((event?["properties"] as? [String: Any])?["at"] as? String, "2027-01-15T08:00:00.000Z")
        engine.track("B", properties: [:], value: nil)
        engine.track("C", properties: [:], value: nil)
        await engine.settle()
        XCTAssertEqual(server.paths, ["events"])
        engine.flush()
        await engine.settle()
        XCTAssertEqual(server.paths, ["events", "events"])
        XCTAssertEqual(names(1), ["B", "C"])
        XCTAssertEqual(store.state?.notes, [])
    }

    func testEventsBeforeALoginGoToWhoeverLogsIn() async {
        let engine = await started()
        engine.track("Opened App", properties: [:], value: nil)
        await engine.settle()
        XCTAssertEqual(server.paths, ["register"])
        engine.login(userId: "u1", signature: "s", email: "a@x.test")
        await engine.settle()
        XCTAssertEqual(server.paths, ["register", "login", "events"])
        XCTAssertEqual(server.calls[1].body["email"] as? String, "a@x.test")
        XCTAssertEqual(server.calls[2].body["userId"] as? String, "u1")
    }

    func testEventsStayWithThePersonWhoMadeThem() async {
        let engine = await loggedIn()
        engine.track("First", properties: [:], value: nil)
        await engine.settle()
        engine.track("Last", properties: [:], value: nil)
        engine.login(userId: "u2", signature: "s")
        engine.track("Theirs", properties: [:], value: nil)
        await engine.settle()
        engine.flush()
        await engine.settle()
        XCTAssertEqual(server.paths, ["events", "events", "login", "events"])
        XCTAssertEqual(names(1), ["Last"])
        XCTAssertEqual(server.calls[1].body["userId"] as? String, "u1")
        XCTAssertEqual(names(3), ["Theirs"])
        XCTAssertEqual(server.calls[3].body["userId"] as? String, "u2")
    }

    func testEventsThatCannotBeSentNeverHoldUpALogout() async {
        let engine = await loggedIn()
        server.answers["events"] = [.later(after: 600)]
        engine.track("A", properties: [:], value: nil)
        engine.logout()
        await engine.settle()
        XCTAssertEqual(server.paths, ["events", "logout"])
        XCTAssertEqual(store.state?.notes.map(\.userId), ["u1"], "kept for when they are back")
        clock.now += 601
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertEqual(server.paths, ["events", "logout", "login", "events"])
    }

    func testALoginTheServerForgotKeepsTheEvents() async {
        let engine = await loggedIn()
        server.answers["events"] = [.refused(code: "not_logged_in")]
        engine.track("A", properties: [:], value: nil)
        await engine.settle()
        XCTAssertEqual(server.paths, ["events"])
        engine.login(userId: "u1", signature: "s")
        await engine.settle()
        XCTAssertEqual(server.paths, ["events", "login", "events"])
        XCTAssertEqual(errors.all, [])
    }

    func testSaysWhichEventWasRefused() async {
        let engine = await loggedIn()
        engine.track("Kept", properties: [:], value: nil)
        await engine.settle()
        engine.track("Placed Order", properties: [:], value: nil)
        let id = store.state!.notes[0].id
        server.answers["events"] = [.ok(refused: [id: "refused_metric"])]
        engine.flush()
        await engine.settle()
        XCTAssertEqual(errors.all, [.eventRefused(name: "Placed Order", code: "refused_metric")])
        XCTAssertEqual(store.state?.notes, [])
    }

    func testIdentifyAtEachStartIsSentOnceUnlessItChanged() async {
        let engine = await loggedIn()
        engine.identify(firstName: "Ana", lastName: nil, properties: ["plan": "pro"])
        engine.identify(firstName: "Ana", lastName: nil, properties: ["plan": "pro"])
        await engine.settle()
        engine.identify(firstName: "Ana", lastName: nil, properties: ["plan": "pro"])
        await engine.settle()
        XCTAssertEqual(server.paths, ["identify"])
        XCTAssertEqual(server.calls[0].body["firstName"] as? String, "Ana")
        XCTAssertEqual((server.calls[0].body["properties"] as? [String: Any])?["plan"] as? String, "pro")
        engine.identify(firstName: "Ana", lastName: nil, properties: ["plan": "free"])
        await engine.settle()
        XCTAssertEqual(server.paths, ["identify", "identify"])
    }

    func testRefusesPropertiesJSONCannotHold() async {
        let engine = await loggedIn()
        engine.track("A", properties: ["view": NSObject()], value: nil)
        engine.track("A", properties: ["n": Double.nan], value: nil)
        engine.track("A", properties: [:], value: .infinity)
        engine.identify(firstName: nil, lastName: nil, properties: ["x": String(repeating: "x", count: 9000)])
        await engine.settle()
        XCTAssertEqual(errors.all, Array(repeating: .invalidProperties, count: 4))
        XCTAssertTrue(server.paths.isEmpty)
    }
}
