import XCTest
@testable import NexmailPush

final class PartsTests: XCTestCase {
    func testReadsAPush() throws {
        let push = try XCTUnwrap(NexmailNotification(userInfo: [
            "aps": ["alert": ["title": "T", "body": "B"]],
            "nexmail": ["messageId": "m1", "url": "/a?b=1", "data": ["n": 1]],
        ]))
        XCTAssertEqual(push.messageId, "m1")
        XCTAssertEqual(push.title, "T")
        XCTAssertEqual(push.body, "B")
        XCTAssertEqual(push.url, "/a?b=1")
        XCTAssertEqual(push.data["n"] as? Int, 1)
        XCTAssertNil(NexmailNotification(userInfo: ["aps": ["alert": "someone else's"]]))
    }

    func testReadsAnAnswer() {
        let refusal = Data(#"{"error":{"code":"invalid_signature","message":"x"}}"#.utf8)
        XCTAssertEqual(HTTPTransport.answer(status: 200, retryAfter: nil, body: Data(#"{"data":{}}"#.utf8)), .ok())
        let refused = Data(#"{"data":{"rejected":[{"id":"e1","reason":"metric_cap"}]}}"#.utf8)
        XCTAssertEqual(HTTPTransport.answer(status: 200, retryAfter: nil, body: refused), .ok(refused: ["e1": "metric_cap"]))
        XCTAssertEqual(HTTPTransport.answer(status: 200, retryAfter: nil, body: Data("<html>".utf8)), .later(after: nil))
        XCTAssertEqual(HTTPTransport.answer(status: 403, retryAfter: nil, body: refusal), .refused(code: "invalid_signature"))
        XCTAssertEqual(HTTPTransport.answer(status: 429, retryAfter: "7", body: refusal), .later(after: 7))
        XCTAssertEqual(HTTPTransport.answer(status: 503, retryAfter: nil, body: refusal), .later(after: nil))
        XCTAssertEqual(HTTPTransport.answer(status: 302, retryAfter: nil, body: Data("<html>".utf8)), .later(after: nil))
    }

    func testReadsTheProfilesEnvironment() {
        func profile(_ value: String) -> Data {
            Data([0xFF, 0x00]) + Data("<key>aps-environment</key>\n\t<string>\(value)</string>".utf8)
        }
        XCTAssertEqual(Provisioning.apnsEnvironment(profile: profile("development")), "development")
        XCTAssertEqual(Provisioning.apnsEnvironment(profile: profile("production")), "production")
        XCTAssertEqual(Provisioning.apnsEnvironment(profile: Data()), "production")
    }

    func testTheFileSurvivesAndStaysOutOfBackups() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileStateStore(url: folder.appendingPathComponent("a/state.json"))
        guard case .none = store.load() else { return XCTFail("nothing is saved yet") }
        var state = InstallState(appKey: "k")
        state.pendingPerson = Person(userId: nil, signature: nil)
        store.save(state)
        store.save(state)
        guard case .state(let loaded) = store.load() else { return XCTFail("not readable") }
        XCTAssertEqual(loaded, state)
        let values = try URL(fileURLWithPath: store.url.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
        try Data("not json".utf8).write(to: store.url)
        guard case .none = store.load() else { return XCTFail("a broken file starts over") }
    }
}
