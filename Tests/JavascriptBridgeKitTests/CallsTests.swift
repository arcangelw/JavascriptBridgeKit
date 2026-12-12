import XCTest

@testable import JavascriptBridgeKit

@MainActor final class CallsTests: XCTestCase {
    private let duration: UInt64 = 10_000_000_000

    private func wait(_ condition: () -> Bool) async throws {
        let limit = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while !condition() {
            if DispatchTime.now().uptimeNanoseconds >= limit { throw BridgeError(.timedOut) }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private func expect(_ code: BridgeError.Code, _ operation: @MainActor () async throws -> String) async {
        do {
            let reply = try await operation()
            XCTFail("期望 \(code)，实际返回 \(reply)")
        } catch {
            XCTAssertEqual((error as? BridgeError)?.code, code)
        }
    }

    func testRetiredHandlersKeepCapacityAndReleaseOnlyTheirOwnIDs() async throws {
        let methods = MethodRegistry()
        let executions = Executions(clock: RuntimeClock(), duration: duration)
        let first = SessionKey(generation: 1, id: Syntax.id())
        let second = SessionKey(generation: 2, id: Syntax.id())
        let ids = (0..<32).map { _ in Syntax.id() }
        var held: [Int: CheckedContinuation<Void, Never>] = [:]
        var exits: [Int] = []
        defer { for continuation in held.values { continuation.resume() } }
        try methods.register("native.hold", input: Int.self, output: Int.self) { index in
            await withCheckedContinuation { held[index] = $0 }
            exits.append(index)
            return index
        }
        func run(_ index: Int, session: SessionKey, id: String, name: String = "native.hold") async throws -> String {
            try await executions.run(name, payload: .number(Double(index)), id: id, in: session, methods: methods) {}
        }
        let tasks = ids.enumerated().map { index, id in Task { try await run(index, session: first, id: id) } }
        try await wait { held.count == 32 }
        executions.cancel(ids[0], in: first)
        let cancelled = try await tasks[0].value
        XCTAssertEqual(cancelled, Wire.failure(.cancelled))
        await expect(.invalidName) { try await run(32, session: first, id: ids[0], name: "bad") }
        await expect(.duplicateRequest) { try await run(32, session: first, id: ids[0], name: "native.unknown") }
        await expect(.busy) { try await run(32, session: second, id: ids[0], name: "native.unknown") }
        let retired = executions.take(first, reason: .navigationChanged)
        XCTAssertEqual(retired.count, 31)
        XCTAssertTrue(executions.take(first, reason: .invalidated).isEmpty)
        for finish in retired { finish() }
        for task in tasks.dropFirst() {
            let reply = try await task.value
            XCTAssertEqual(reply, Wire.failure(.navigationChanged, retired: true))
        }
        await expect(.busy) { try await run(32, session: second, id: ids[0]) }
        held.removeValue(forKey: 1)?.resume()
        try await wait { exits == [1] }
        let current = Task { try await run(32, session: second, id: ids[0]) }
        try await wait { held[32] != nil }
        held.removeValue(forKey: 0)?.resume()
        try await wait { exits.count == 2 }
        await expect(.duplicateRequest) { try await run(33, session: second, id: ids[0]) }
        held.removeValue(forKey: 32)?.resume()
        let reply = try await current.value
        XCTAssertEqual(try Wire.result(reply), .number(32))
        try await wait { exits.count == 3 }
        await expect(.methodNotFound) { try await run(33, session: second, id: ids[0], name: "native.unknown") }
    }

    func testTimerSettlesOnceButExecutionIDStaysUntilExit() async throws {
        let executions = Executions(clock: RuntimeClock(), duration: 250_000_000)
        let methods = MethodRegistry()
        let session = SessionKey(generation: 1, id: Syntax.id())
        let id = Syntax.id()
        var release: CheckedContinuation<Void, Never>?
        var exited = false
        try methods.register("native.hold", input: Bool.self, output: Bool.self) { input in
            await withCheckedContinuation { release = $0 }
            exited = true
            return input
        }
        func request() async throws -> String {
            try await executions.run("native.hold", payload: .bool(true), id: id, in: session, methods: methods) {}
        }
        let reply = try await request()
        XCTAssertEqual(reply, Wire.failure(.timedOut))
        XCTAssertNotNil(release)
        methods.remove("native.hold")
        try methods.register("native.hold", input: Bool.self, output: Bool.self) { $0 }
        await expect(.duplicateRequest) { try await request() }
        release?.resume()
        try await wait { exited }
        let next = try await request()
        XCTAssertEqual(try Wire.result(next), .bool(true))
    }

    func testCancellationAndSuccessSettleInMainActorOrder() async throws {
        let pending = PendingCalls(clock: RuntimeClock { 1 })
        let session = DocumentSession(
            key: SessionKey(generation: 1, id: Syntax.id()), origin: try BridgeOrigin("https://shop.example"),
            deadline: duration, binding: .init(document: Syntax.id(), capabilities: ["cancel"]))
        let success = try Wire.success(.bool(true))
        var replies: [@MainActor (Result<String, BridgeError>) -> Void] = []
        var controls: [JSONValue] = []
        func send(_ id: String) async throws -> String {
            try await pending.send(
                .call, name: "web.read", payload: .null, to: session, id: id, deadline: duration
            ) { wire, lane, reply in
                if lane == .business {
                    replies.append(reply)
                } else {
                    controls.append(try Wire.parse(wire))
                }
            }
        }

        let completed = Task { try await send(Syntax.id()) }
        try await wait { replies.count == 1 }
        // 取消处理排入 MainActor，同一调用栈内的成功回调先取得结算权。
        completed.cancel()
        replies[0](.success(success))
        let reply = try await completed.value
        XCTAssertEqual(try Wire.result(reply), .bool(true))
        XCTAssertTrue(controls.isEmpty)

        let id = Syntax.id()
        let cancelled = Task { try await send(id) }
        try await wait { replies.count == 2 }
        cancelled.cancel()
        await expect(.cancelled) { try await cancelled.value }
        replies[1](.success(success))
        XCTAssertEqual(controls.count, 1)
        XCTAssertEqual(controls.first?["kind"]?.text, "cancel")
        XCTAssertEqual(controls.first?["id"]?.text, id)
    }

    func testLateCompletionDoesNotSettleReusedOutgoingID() async throws {
        var now: UInt64 = 1
        let pending = PendingCalls(clock: RuntimeClock { now })
        let session = DocumentSession(
            key: SessionKey(generation: 1, id: Syntax.id()), origin: try BridgeOrigin("https://shop.example"),
            deadline: duration, binding: .init(document: Syntax.id(), capabilities: ["cancel"]))
        let id = Syntax.id()
        var replies: [@MainActor (Result<String, BridgeError>) -> Void] = []
        var controls: [JSONValue] = []
        func send() async throws -> String {
            try await pending.send(
                .call, name: "web.read", payload: .null, to: session, id: id, deadline: now + duration
            ) { wire, lane, reply in
                if lane == .business {
                    replies.append(reply)
                } else {
                    controls.append(try Wire.parse(wire))
                }
            }
        }
        let first = Task { try await send() }
        try await wait { replies.count == 1 }
        now += duration
        replies[0](.success(try Wire.success(.null)))
        await expect(.timedOut) { try await first.value }
        XCTAssertEqual(controls.compactMap { $0["kind"]?.text }, ["cancel"])
        XCTAssertEqual(controls.first?["id"]?.text, id)
        let second = Task { try await send() }
        try await wait { replies.count == 2 }
        replies[0](.failure(BridgeError(.transportError)))
        replies[1](.success(try Wire.success(.bool(true))))
        let reply = try await second.value
        XCTAssertEqual(try Wire.result(reply), .bool(true))
        XCTAssertEqual(controls.count, 1)
    }
}
