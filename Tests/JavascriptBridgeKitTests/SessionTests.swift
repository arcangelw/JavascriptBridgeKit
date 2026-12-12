import XCTest

@testable import JavascriptBridgeKit

@MainActor final class SessionTests: XCTestCase {
    private final class Transport: DocumentTransport {
        var origin = try? BridgeOrigin("https://shop.example")
        var activations: [(DocumentSession, TransportReply)] = []
        var retired = 0
        var uninstalls = 0
        var deliveries: [JSONValue] = []
        var onDeliver: ((JSONValue) -> Void)?
        func activate(_ session: DocumentSession, completion: @escaping TransportReply) throws {
            activations.append((session, completion))
        }
        func deliver(_ wire: String, to session: DocumentSession, lane: Lane, completion: @escaping TransportReply)
            throws
        {
            let message = try Wire.parse(wire)
            deliveries.append(message)
            onDeliver?(message)
            completion(.success(try Wire.success(.null)))
        }
        func detach(_ session: DocumentSession) -> Retirement? {
            guard session.document != nil else { return nil }
            return { [self] wire in try deliver(wire, to: session, lane: .control) { _ in } }
        }
        func retireSlots() { retired += 1 }
        func uninstall() { uninstalls += 1 }
    }

    private struct ReentrantInput: Codable, Sendable {
        @TaskLocal static var afterDecoding: (@MainActor @Sendable () -> Void)?

        init(from decoder: Decoder) throws {
            _ = try decoder.singleValueContainer().decode(Bool.self)
            MainActor.assumeIsolated { Self.afterDecoding?() }
        }
    }

    private struct ReentrantEncoding: Encodable, Sendable {
        let action: @MainActor @Sendable () throws -> Void

        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(true)
            try MainActor.assumeIsolated { try action() }
        }
    }

    private final class ObserverCleanup: Sendable {
        let action: @MainActor @Sendable () -> Void

        init(_ action: @escaping @MainActor @Sendable () -> Void) { self.action = action }

        deinit { MainActor.assumeIsolated { action() } }
    }

    private func startPage(_ core: BridgeRuntime, on transport: Transport) async throws -> JSONValue {
        let navigation = NavigationID.sequence(UInt64(core.generation + 1))
        core.apply(.started(navigation))
        core.commit(navigation)
        let (session, complete) = try XCTUnwrap(transport.activations.last)
        let document = Syntax.id()
        let handshake: JSONValue = .object([
            "v": .number(1), "kind": .string("ready"), "document": .string(document),
            "session": .string(session.id), "generation": .number(Double(session.generation)),
            "capabilities": .array([.string("cancel"), .string("events")]),
        ])
        _ = try await core.receive(handshake, origin: XCTUnwrap(transport.origin)) { _ in }
        complete(.success(document))
        XCTAssertEqual(core.state, .ready)
        return .object([
            "v": .number(1), "kind": .string("call"), "document": .string(document),
            "session": .string(session.id), "id": .string(Syntax.id()), "name": .string("native.hold"),
            "payload": .bool(true),
        ])
    }

    private func samples(_ name: String) throws -> [JSONValue] {
        #if SWIFT_PACKAGE
            let bundle = Bundle.module
        #else
            let bundle = Bundle(for: Self.self)
        #endif
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"))
        let data = try Wire.parse(String(contentsOf: url, encoding: .utf8))
        guard case .array(let messages) = data, !messages.isEmpty else { throw BridgeError(.invalidMessage) }
        return messages
    }

    private func wait(_ condition: () -> Bool) async throws {
        let limit = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while !condition() {
            guard DispatchTime.now().uptimeNanoseconds < limit else { throw BridgeError(.timedOut) }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private func checkSample(
        _ sample: JSONValue, request: [String: JSONValue], on core: BridgeRuntime, origin: BridgeOrigin,
        expected: JSONValue, rememberFrame: (SessionKey) -> Void = { _ in }
    ) async throws -> Bool {
        guard case .object(let fields) = sample["fields"], case .bool(let valid) = sample["valid"] else {
            throw BridgeError(.invalidMessage)
        }
        let packet = request.merging(fields) { _, value in value }
        do {
            let result = try await core.receive(.object(packet), origin: origin, rememberFrame: rememberFrame)
            XCTAssertTrue(valid, "\(packet)")
            XCTAssertEqual(try Wire.result(result), expected)
        } catch let error as BridgeError {
            XCTAssertFalse(valid, "\(packet)")
            XCTAssertEqual(error.rawCode, sample["error"]?.text ?? "invalidMessage", "\(packet)")
        }
        return valid
    }

    func testControlFieldsBeforeBindingAndConfirming() async throws {
        for sample in try samples("control-fields") {
            let transport = Transport()
            let origin = try XCTUnwrap(transport.origin)
            let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
            defer { core.invalidate() }
            core.apply(.started(.sequence(1)))
            core.commit(.sequence(1))
            let (session, complete) = try XCTUnwrap(transport.activations.first)
            let document = Syntax.id()
            let capabilities = JSONValue.array([.string("cancel")])
            var request: [String: JSONValue] = [
                "v": .number(1), "kind": .string("ready"), "document": .string(document),
                "session": .string(session.id), "generation": .number(1), "capabilities": capabilities,
            ]
            var frames: [SessionKey] = []
            let valid = try await checkSample(
                sample, request: request, on: core, origin: origin, expected: .object(["capabilities": capabilities])
            ) { frames.append($0) }
            if !valid {
                XCTAssertTrue(frames.isEmpty)
                XCTAssertEqual(core.machine.session, session)
                XCTAssertEqual(core.state, .activating)
                _ = try await core.receive(.object(request), origin: origin) { frames.append($0) }
            }
            XCTAssertEqual(frames, [session.key])
            complete(.success(document))
            let bound = try XCTUnwrap(core.machine.session)
            XCTAssertEqual(bound.document, document)
            XCTAssertEqual(bound.capabilities, ["cancel"])
            request["kind"] = .string("confirm")
            request["capabilities"] = nil
            _ = try await checkSample(sample, request: request, on: core, origin: origin, expected: .null)
            let reply = try await core.receive(.object(request), origin: origin) { _ in XCTFail("重复绑定") }
            XCTAssertEqual(try Wire.result(reply), .null)
            XCTAssertEqual(core.machine.session, bound)
            XCTAssertEqual(core.state, .ready)
        }
    }

    func testIdentityAndCallEnvelopeTakePrecedenceOverNames() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        defer { core.invalidate() }
        guard case .object(var request) = try await startPage(core, on: transport) else { return XCTFail() }
        request["name"] = .string("bridge.echo")
        request["payload"] = nil
        let cases: [(String, [String: JSONValue], BridgeError.Code)] = [
            (
                "ready", ["document": .string(Syntax.id()), "generation": .number(1), "capabilities": .array([])],
                .navigationChanged
            ),
            ("confirm", ["generation": .number(2), "id": .null], .navigationChanged),
            ("cancel", ["session": .string(Syntax.id())], .navigationChanged),
            ("cancel", ["generation": .number(0)], .invalidMessage),
            ("call", [:], .invalidMessage),
            ("call", ["payload": .null, "generation": .number(0)], .invalidMessage),
            ("call", ["payload": .null], .invalidName),
        ]
        for (kind, fields, code) in cases {
            request["kind"] = .string(kind)
            let packet = request.merging(fields) { _, value in value }
            do {
                _ = try await core.receive(.object(packet), origin: origin) { _ in }
                XCTFail("意外接受 \(packet)")
            } catch let error as BridgeError {
                XCTAssertEqual(error.code, code, "\(packet)")
            }
        }
        XCTAssertEqual(core.state, .ready)
    }

    func testCallGenerationMatchesSchemaBeforeDispatch() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        defer { core.invalidate() }
        guard case .object(let request) = try await startPage(core, on: transport) else { return XCTFail() }
        var entered = 0
        try core.methods.register("native.hold", input: Bool.self, output: Bool.self) { value in
            entered += 1
            return value
        }
        for sample in try samples("call-generation") {
            let before = entered
            let valid = try await checkSample(
                sample, request: request, on: core, origin: origin, expected: .bool(true))
            XCTAssertEqual(entered, before + (valid ? 1 : 0))
        }
    }

    func testCancelFieldsMatchSchemaBeforeStoppingWork() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        defer { core.invalidate() }
        guard case .object(let call) = try await startPage(core, on: transport) else { return XCTFail() }
        let cancel: [String: JSONValue] = [
            "v": .number(1), "kind": .string("cancel"), "id": try XCTUnwrap(call["id"]),
            "session": try XCTUnwrap(call["session"]), "document": try XCTUnwrap(call["document"]),
        ]
        var release: CheckedContinuation<Void, Never>?
        var cancelled: Bool?
        defer { release?.resume() }
        try core.methods.register("native.hold", input: Bool.self, output: Bool.self) { value in
            await withCheckedContinuation { release = $0 }
            cancelled = Task.isCancelled
            return value
        }
        for sample in try samples("call-generation") + samples("control-fields") {
            var target = call
            if let id = sample["fields"]?["id"], Syntax.validID(id.text) { target["id"] = id }
            let request = JSONValue.object(target)
            cancelled = nil
            let pending = Task { try await core.receive(request, origin: origin) { _ in } }
            try await wait { release != nil }
            let valid = try await checkSample(sample, request: cancel, on: core, origin: origin, expected: .null)
            release?.resume()
            release = nil
            let reply = try await pending.value
            try await wait { cancelled != nil }
            XCTAssertEqual(cancelled, valid)
            XCTAssertEqual(core.state, .ready)
            if valid {
                XCTAssertEqual(reply, Wire.failure(.cancelled))
            } else {
                XCTAssertEqual(try Wire.result(reply), .bool(true))
            }
        }
    }

    func testAmbiguousEnvelopesCannotCallOrRetireTheSession() async throws {
        let messages = try samples("ambiguous-envelopes")
        XCTAssertEqual(messages.count, 2)
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        let valid = try await startPage(core, on: transport)
        var entered = 0
        try core.methods.register("native.hold", input: Bool.self, output: Bool.self) { value in
            entered += 1
            return value
        }
        for message in messages {
            guard case .object(var fields) = message else { return XCTFail("信封须为对象") }
            fields["session"] = valid["session"]
            fields["document"] = valid["document"]
            do {
                _ = try await core.receive(.object(fields), origin: origin) { _ in }
                XCTFail("请求不应包含回复标记")
            } catch let error as BridgeError {
                XCTAssertEqual(error.code, .invalidMessage)
            }
            let reply = try Wire.envelope(fields)
            XCTAssertThrowsError(try Wire.result(reply)) {
                XCTAssertEqual(($0 as? BridgeError)?.code, .invalidMessage)
            }
            XCTAssertEqual(core.state, .ready)
            XCTAssertEqual(entered, 0)
        }
        let result = try await core.receive(valid, origin: origin) { _ in }
        XCTAssertEqual(try Wire.result(result), .bool(true))
        XCTAssertEqual(entered, 1)
    }

    func testCancellationReentryCannotOverwriteInvalidation() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        let request = try await startPage(core, on: transport)
        var states: [BridgeState] = []
        core.observer = { states.append($0) }
        var entered = false
        var settlements = 0
        try core.methods.register("native.hold", input: Bool.self, output: Bool.self) { [weak core] input in
            try await withTaskCancellationHandler {
                entered = true
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return input
            } onCancel: {
                MainActor.assumeIsolated { core?.invalidate() }
            }
        }
        let pending = Task {
            let reply = try await core.receive(request, origin: origin) { _ in }
            settlements += 1
            return reply
        }
        try await wait { entered }
        core.apply(.started(.sequence(2)))
        XCTAssertEqual(core.state, .invalidated)
        XCTAssertEqual(states, [.invalidated])
        let wire = try await pending.value
        XCTAssertEqual(try Wire.parse(wire)["retired"], .bool(true))
        XCTAssertThrowsError(try Wire.result(wire)) { XCTAssertEqual(($0 as? BridgeError)?.code, .navigationChanged) }
        core.invalidate()
        XCTAssertEqual(settlements, 1)
        XCTAssertEqual(transport.uninstalls, 1)
        XCTAssertEqual(transport.retired, 1)
        XCTAssertEqual(transport.deliveries.compactMap { $0["kind"]?.text }, ["retire"])
    }

    func testInvalidationDuringDecodingPreventsHandlerEntry() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        let request = try await startPage(core, on: transport)
        var entries = 0
        try core.methods.register("native.hold", input: ReentrantInput.self, output: Bool.self) { _ in
            entries += 1
            return true
        }
        let invalidate: @MainActor @Sendable () -> Void = { core.invalidate() }
        let wire = try await ReentrantInput.$afterDecoding.withValue(invalidate) {
            try await core.receive(request, origin: origin) { _ in }
        }
        XCTAssertEqual(try Wire.parse(wire)["retired"], .bool(true))
        XCTAssertThrowsError(try Wire.result(wire)) { XCTAssertEqual(($0 as? BridgeError)?.code, .invalidated) }
        XCTAssertEqual(core.state, .invalidated)
        XCTAssertEqual(transport.uninstalls, 1)
        XCTAssertEqual(entries, 0)
    }

    func testDeadlineAndOriginAreCheckedAfterDecoding() async throws {
        let other = try BridgeOrigin("https://other.example")
        for changeOrigin in [false, true] {
            let transport = Transport()
            let origin = try XCTUnwrap(transport.origin)
            var now: UInt64 = 0
            let core = BridgeRuntime(
                transport: transport, origins: [origin, other], duration: 10_000_000_000, clock: RuntimeClock { now })
            defer { core.invalidate() }
            let request = try await startPage(core, on: transport)
            var entries = 0
            try core.methods.register("native.hold", input: ReentrantInput.self, output: Bool.self) { _ in
                entries += 1
                return true
            }
            let change: @MainActor @Sendable () -> Void = {
                if changeOrigin { transport.origin = other } else { now += 10_000_000_000 }
            }
            let reply = try await ReentrantInput.$afterDecoding.withValue(change) {
                try await core.receive(request, origin: origin) { _ in }
            }
            XCTAssertEqual(entries, 0)
            XCTAssertEqual(
                reply, changeOrigin ? Wire.failure(.navigationChanged, retired: true) : Wire.failure(.timedOut))
            XCTAssertEqual(core.state, changeOrigin ? .failed(.navigationChanged) : .ready)
            XCTAssertTrue(transport.deliveries.isEmpty)
        }
    }

    func testEncodingCannotRetargetAnAlreadyReadyReplacement() async throws {
        for kind in [OutgoingKind.call, .event] {
            let transport = Transport()
            let origin = try XCTUnwrap(transport.origin)
            let reusedID = Syntax.id()
            let core = BridgeRuntime(
                transport: transport, origins: [origin], duration: 10_000_000_000, makeID: { reusedID })
            defer { core.invalidate() }
            let original = try await startPage(core, on: transport)
            let document = try XCTUnwrap(original["document"]?.text)
            let input = ReentrantEncoding {
                core.apply(.started(.sequence(2)))
                core.commit(.sequence(2))
                let (next, complete) = try XCTUnwrap(transport.activations.last)
                _ = try core.bind(next.key, document: document, capabilities: ["events"]) { _ in }
                complete(.success(document))
                XCTAssertEqual(core.state, .ready)
            }
            do {
                _ = try await core.send(kind: kind, name: "web.test", input: input)
                XCTFail("旧请求被投递到了新文档")
            } catch {
                XCTAssertEqual((error as? BridgeError)?.code, .navigationChanged)
            }
            XCTAssertEqual(core.generation, 2)
            XCTAssertEqual(core.state, .ready)
            XCTAssertEqual(transport.deliveries.compactMap { $0["kind"]?.text }, ["retire"])
            let next = try await core.send(kind: kind, name: "web.test", input: true)
            XCTAssertEqual(try Wire.result(next), .null)
        }
    }

    func testExpiredEncodingSubmitsNeitherBusinessNorCancellation() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        var now: UInt64 = 0
        let core = BridgeRuntime(
            transport: transport, origins: [origin], duration: 10_000_000_000, clock: RuntimeClock { now })
        defer { core.invalidate() }
        _ = try await startPage(core, on: transport)
        for kind in [OutgoingKind.call, .event] {
            let input = ReentrantEncoding { now += 10_000_000_000 }
            do {
                _ = try await core.send(kind: kind, name: "web.test", input: input)
                XCTFail("编码已耗尽期限")
            } catch {
                XCTAssertEqual((error as? BridgeError)?.code, .timedOut)
            }
        }
        XCTAssertTrue(transport.deliveries.isEmpty)
        XCTAssertEqual(core.state, .ready)
    }

    func testSynchronousRetirementCanCommitANewNavigation() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        defer { core.invalidate() }
        let original = try await startPage(core, on: transport)
        var states: [BridgeState] = []
        core.observer = { states.append($0) }
        transport.onDeliver = { [weak core] message in
            XCTAssertEqual(message["kind"], .string("retire"))
            XCTAssertEqual(message["document"], original["document"])
            XCTAssertEqual(message["session"], original["session"])
            XCTAssertEqual(message["generation"], .number(1))
            core?.apply(.started(.sequence(3)))
            core?.commit(.sequence(3))
        }
        core.apply(.started(.sequence(2)))
        transport.onDeliver = nil
        XCTAssertEqual(states, [.navigation, .activating])
        XCTAssertEqual(core.state, .activating)
        XCTAssertEqual(core.generation, 3)
        XCTAssertEqual(transport.deliveries.count, 1)
        XCTAssertEqual(transport.activations.last?.0.generation, 3)
    }

    func testObserverStallConsumesActivationDeadlineBeforeSubmission() throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        var now: UInt64 = 100
        let core = BridgeRuntime(
            transport: transport, origins: [origin], duration: 10_000_000_000, clock: RuntimeClock { now })
        defer { core.invalidate() }
        var states: [BridgeState] = []
        core.observer = { state in
            states.append(state)
            if state == .activating { now += 10_000_000_000 }
        }
        core.apply(.started(.sequence(1)))
        core.commit(.sequence(1))
        XCTAssertEqual(states, [.navigation, .activating, .failed(.timedOut)])
        XCTAssertTrue(transport.activations.isEmpty)
    }

    func testRetiredStartAndUnknownCommitHaveDifferentEffects() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        defer { core.invalidate() }
        let first = NavigationID.sequence(1)
        let second = NavigationID.sequence(2)
        var states: [BridgeState] = []
        core.observer = { states.append($0) }
        core.apply(.started(first))
        core.apply(.started(second))
        core.commit(second)
        core.apply(.started(first))
        core.commit(first)
        core.apply(.failed(first))
        core.apply(.finished(first))
        XCTAssertEqual(states, [.navigation, .navigation, .activating])
        XCTAssertEqual(core.generation, 2)
        XCTAssertEqual(transport.activations.count, 1)
        _ = try await startPage(core, on: transport)
        let before = states
        core.apply(.finished(nil))
        core.apply(.failed(.unknown))
        XCTAssertEqual(states, before)
        core.commit(.unknown)
        XCTAssertEqual(core.state, .failed(.navigationChanged))
        XCTAssertEqual(states, before + [.failed(.navigationChanged)])
        core.apply(.started(nil))
        core.apply(.failed(nil))
        XCTAssertEqual(states.count, before.count + 3)
    }

    func testLateAndDuplicateNotificationsAfterRecovery() async throws {
        let transport = Transport()
        let origin = try XCTUnwrap(transport.origin)
        let core = BridgeRuntime(transport: transport, origins: [origin], duration: 10_000_000_000)
        let first = NavigationID.sequence(1)
        let second = NavigationID.sequence(2)
        core.apply(.started(first))
        core.commit(first)
        core.apply(.started(second))
        core.apply(.started(second))
        core.commit(second)
        core.commit(second)
        core.apply(.failed(first))
        core.apply(.finished(first))
        XCTAssertEqual(transport.activations.count, 2)
        XCTAssertEqual(core.generation, 2)
        transport.activations[0].1(.failure(BridgeError(.transportError)))
        XCTAssertEqual(core.state, .activating)
        let (session, complete) = transport.activations[1]
        let document = Syntax.id()
        let handshake: JSONValue = .object([
            "v": .number(1), "kind": .string("ready"), "document": .string(document),
            "session": .string(session.id), "generation": .number(2), "capabilities": .array([]),
        ])
        _ = try await core.receive(handshake, origin: origin) { _ in }
        let request: JSONValue = .object([
            "v": .number(1), "kind": .string("confirm"), "document": .string(document),
            "session": .string(session.id), "generation": .number(2),
        ])
        let reply = try await core.receive(request, origin: origin) { _ in }
        XCTAssertEqual(try Wire.result(reply), .null)
        XCTAssertThrowsError(try core.checkOutgoing(name: "web.echo", kind: .call))
        complete(.success(document))
        XCTAssertNoThrow(try core.checkOutgoing(name: "web.echo", kind: .call))
        core.apply(.processTerminated)
        XCTAssertEqual(core.state, .failed(.processTerminated))
        XCTAssertEqual(transport.retired, 1)
    }

    func testObserverReleaseCanInvalidateAfterClearingOrReplacing() throws {
        for replace in [false, true] {
            let bridge = try WebBridge(allowedOrigins: [BridgeOrigin("https://shop.example")])
            var states: [BridgeState] = []
            let close: @MainActor @Sendable () -> Void = { [weak bridge] in
                XCTAssertEqual(bridge?.onStateChange != nil, replace)
                bridge?.invalidate()
            }
            bridge.onStateChange = { [cleanup = ObserverCleanup(close)] _ in
                withExtendedLifetime(cleanup) { XCTFail("旧观察者已移除") }
            }
            if replace {
                bridge.onStateChange = { [weak bridge] state in
                    states.append(state)
                    XCTAssertNil(bridge?.onStateChange)
                    bridge?.invalidate()
                }
            } else {
                bridge.onStateChange = nil
            }
            XCTAssertEqual(bridge.state, .invalidated)
            XCTAssertNil(bridge.onStateChange)
            bridge.invalidate()
            XCTAssertEqual(states, replace ? [.invalidated] : [])
        }
    }

    func testObserverMayInvalidateBeforeFirstActivation() throws {
        let transport = Transport()
        let core = BridgeRuntime(
            transport: transport, origins: [try XCTUnwrap(transport.origin)], duration: 10_000_000_000)
        let navigation = NavigationID.sequence(1)
        var states: [BridgeState] = []
        core.observer = { state in
            states.append(state)
            if state == .activating { core.invalidate() }
        }
        core.apply(.started(navigation))
        core.commit(navigation)
        core.invalidate()
        XCTAssertEqual(states, [.navigation, .activating, .invalidated])
        XCTAssertEqual(core.state, .invalidated)
        XCTAssertTrue(transport.activations.isEmpty)
    }

    func testCommitWithoutStartAndNullCommitStillFail() throws {
        let transport = Transport()
        let core = BridgeRuntime(
            transport: transport, origins: [try XCTUnwrap(transport.origin)], duration: 10_000_000_000)
        let navigation = NavigationID.sequence(1)
        var states: [BridgeState] = []
        core.observer = { states.append($0) }
        core.commit(.unknown)
        XCTAssertEqual(states, [.failed(.navigationChanged)])
        XCTAssertEqual(core.generation, 0)
        core.apply(.started(navigation))
        core.apply(.processTerminated)
        core.commit(navigation)
        XCTAssertEqual(states, [.failed(.navigationChanged), .navigation, .failed(.processTerminated)])
        core.commit(nil)
        XCTAssertEqual(states.last, .failed(.navigationChanged))
        XCTAssertEqual(states.count, 4)
        core.apply(.processTerminated)
        core.commit(.unknown)
        XCTAssertEqual(states.last, .failed(.navigationChanged))
        XCTAssertEqual(states.count, 6)
        XCTAssertEqual(core.generation, 3)
        XCTAssertTrue(transport.activations.isEmpty)
    }
}
