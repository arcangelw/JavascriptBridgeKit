import XCTest

@testable import JavascriptBridgeKit

final class EngineTests: XCTestCase {
    private let site = try! BridgeOrigin("https://shop.example")
    private let other = try! BridgeOrigin("https://account.example")

    func testFinishBeforeOrAfterMissingRetriesOnceAtOriginalDeadline() throws {
        for earlyFinish in [false, true] {
            var machine = SessionMachine(origins: [site], duration: 10)
            let navigation = NavigationID.sequence(1)
            let finish = SessionMachine.Event.finished(navigation)
            let start = machine.handle(.started(navigation), now: 0)
            XCTAssertEqual(start, [.end(nil, .navigationChanged, .document), .publish(.navigation)])
            let commit = machine.handle(.committed(navigation, page: site, sessionID: "first"), now: 5)
            let session = try XCTUnwrap(machine.session)
            XCTAssertEqual(session.deadline, 15)
            XCTAssertEqual(commit, [.arm(session), .publish(.activating), .activate(session, .first)])
            if earlyFinish { XCTAssertTrue(machine.handle(finish, now: 6).isEmpty) }
            let missing = SessionMachine.Event.activated(session.key, .first, page: site, result: .success("missing"))
            let commands = machine.handle(missing, now: 7)
            let retry = SessionMachine.Command.activate(session, .retry)
            XCTAssertEqual(commands, earlyFinish ? [retry] : [])
            var stalled = machine
            XCTAssertEqual(
                stalled.handle(finish, now: 15), [.end(session, .timedOut, .document), .publish(.failed(.timedOut))])
            XCTAssertEqual(machine.handle(finish, now: 8), earlyFinish ? [] : [retry])
            XCTAssertTrue(machine.handle(missing, now: 9).isEmpty)
            XCTAssertTrue(machine.handle(finish, now: 10).isEmpty)
            let absent = SessionMachine.Event.activated(session.key, .retry, page: site, result: .success("missing"))
            XCTAssertTrue(machine.handle(absent, now: 11).isEmpty)
            XCTAssertTrue(machine.handle(finish, now: 12).isEmpty)
            XCTAssertTrue(machine.handle(.validate(session.key, page: site), now: 14).isEmpty)
            XCTAssertEqual(
                machine.handle(.validate(session.key, page: site), now: 15),
                [.end(session, .timedOut, .document), .publish(.failed(.timedOut))])
        }
    }

    func testHandshakeIsBoundOnceAndCompletionRechecksTimeOriginAndDocument() throws {
        var machine = SessionMachine(origins: [site, other], duration: 10)
        let navigation = NavigationID.sequence(1)
        _ = machine.handle(.started(navigation), now: 0)
        _ = machine.handle(.committed(navigation, page: site, sessionID: "session"), now: 1)
        let key = try XCTUnwrap(machine.session?.key)
        let binding = try machine.bind(key, document: "page", capabilities: ["events", "future"])
        XCTAssertEqual(binding.capabilities, ["events"])
        XCTAssertEqual(try machine.bind(key, document: "page", capabilities: ["cancel"]), binding)
        XCTAssertThrowsError(try machine.bind(key, document: "other", capabilities: [])) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .navigationChanged)
        }
        XCTAssertEqual(machine.state, .activating)
        let complete = SessionMachine.Event.activated(key, .first, page: site, result: .success("page"))
        var expired = machine
        _ = expired.handle(complete, now: 11)
        XCTAssertEqual(expired.state, .failed(.timedOut))
        var changed = machine
        _ = changed.handle(.activated(key, .first, page: other, result: .success("page")), now: 10)
        XCTAssertEqual(changed.state, .failed(.navigationChanged))
        var wrongDocument = machine
        _ = wrongDocument.handle(.activated(key, .first, page: site, result: .success("other")), now: 10)
        XCTAssertEqual(wrongDocument.state, .failed(.navigationChanged))
        XCTAssertEqual(machine.handle(complete, now: 10), [.disarm, .publish(.ready)])
        XCTAssertTrue(machine.handle(.validate(key, page: site), now: 99).isEmpty)
        XCTAssertEqual(machine.state, .ready)
        _ = machine.handle(.validate(key, page: other), now: 100)
        XCTAssertEqual(machine.state, .failed(.navigationChanged))
    }

    func testSessionKeySeparatesGenerationsAndInvalidationIsTerminal() throws {
        var machine = SessionMachine(origins: [site], duration: 10)
        _ = machine.handle(.started(.sequence(1)), now: 1)
        _ = machine.handle(.committed(.sequence(1), page: site, sessionID: "same"), now: 1)
        let first = try XCTUnwrap(machine.session)
        _ = machine.handle(.started(.sequence(2)), now: 2)
        let commands = machine.handle(.committed(.sequence(2), page: site, sessionID: "same"), now: 2)
        let second = try XCTUnwrap(machine.session)
        XCTAssertEqual(commands.last, .activate(second, .first))
        XCTAssertNotEqual(first.key, second.key)
        XCTAssertTrue(machine.handle(.lostTarget(first.key), now: 2).isEmpty)
        XCTAssertTrue(machine.handle(.validate(first.key, page: nil), now: 12).isEmpty)
        XCTAssertTrue(machine.handle(.activated(first.key, .first, page: nil, result: .success(nil)), now: 12).isEmpty)
        XCTAssertEqual(machine.state, .activating)
        XCTAssertEqual(
            machine.handle(.invalidate, now: 13), [.end(second, .invalidated, .instance), .publish(.invalidated)])
        let revision = machine.revision
        XCTAssertTrue(machine.handle(.invalidate, now: 14).isEmpty)
        XCTAssertTrue(machine.handle(.started(.sequence(3)), now: 15).isEmpty)
        XCTAssertTrue(machine.handle(.committed(nil, page: site, sessionID: "new"), now: 16).isEmpty)
        XCTAssertTrue(machine.handle(.processTerminated, now: 17).isEmpty)
        XCTAssertEqual(machine.generation, 2)
        XCTAssertEqual(machine.revision, revision)
        XCTAssertEqual(machine.state, .invalidated)
    }

    func testFrameAndRequestMustMatchAllowedPage() throws {
        let policy = OriginPolicy(allowed: [site, other])
        XCTAssertEqual(try policy.authorize(frame: site, request: site, page: site), site)
        let denied = try BridgeOrigin("https://denied.example")
        let cases: [(BridgeOrigin?, BridgeOrigin?, BridgeOrigin?)] = [
            (other, site, site), (site, other, site), (site, site, other), (denied, denied, denied),
            (nil, site, site), (site, nil, site), (site, site, nil),
        ]
        for (frame, request, page) in cases {
            XCTAssertThrowsError(try policy.authorize(frame: frame, request: request, page: page)) {
                XCTAssertEqual(($0 as? BridgeError)?.code, .forbiddenOrigin)
            }
        }
    }
}
