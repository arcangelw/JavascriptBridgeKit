extension BridgeRuntime {
    @discardableResult
    func checkOutgoing(name: String, kind: OutgoingKind) throws -> DocumentSession {
        guard state != .invalidated else { throw BridgeError(.invalidated) }
        guard !Task.isCancelled else { throw BridgeError(.cancelled) }
        guard Syntax.validName(name) else { throw BridgeError(.invalidName) }
        guard state == .ready, let session = machine.session else { throw BridgeError(.notReady) }
        try validate(session.key)
        if kind == .event, !session.capabilities.contains("events") { throw BridgeError(.unsupportedFeature) }
        return session
    }

    func send<Input: Encodable & Sendable>(kind: OutgoingKind, name: String, input: Input) async throws -> String {
        // 编码器可重入导航。即使下一份文档已就绪，这次请求也只能发往编码前选定的会话。
        let session = try checkOutgoing(name: name, kind: kind)
        let deadline = clock.now() + duration
        let payload = try Wire.payload(input)
        try validate(session.key)
        guard !Task.isCancelled else { throw BridgeError(.cancelled) }
        guard clock.now() < deadline else { throw BridgeError(.timedOut) }
        return try await pending.send(
            kind, name: name, payload: payload, to: session, id: makeID(), deadline: deadline
        ) { [weak self] wire, lane, completion in
            guard let self else { throw BridgeError(.invalidated) }
            try self.validate(session.key)
            if lane == .business {
                guard !Task.isCancelled else { throw BridgeError(.cancelled) }
                guard self.clock.now() < deadline else { throw BridgeError(.timedOut) }
            }
            try self.transport.deliver(wire, to: session, lane: lane) { [weak self] result in
                guard lane == .business, let self, self.machine.session?.key == session.key else { return }
                do { try self.validate(session.key) } catch { return }
                switch result {
                case .success(let text?):
                    completion(.success(text))
                case .success(nil):
                    // 裸 null 是模板报告目标失配。信封内的 null 仍交给业务解码。
                    self.apply(.lostTarget(session.key))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }
}
