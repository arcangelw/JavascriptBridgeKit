extension BridgeRuntime {
    func authorize(frame: BridgeOrigin?, request: BridgeOrigin?) throws -> BridgeOrigin {
        let current = machine.session
        let page = transport.origin
        if let current, !machine.policy.matches(current, page: page) {
            apply(.lostTarget(current.key))
            throw BridgeError(.forbiddenOrigin)
        }
        return try machine.policy.authorize(frame: frame, request: request, page: page)
    }

    func receive(_ request: JSONValue, origin: BridgeOrigin, rememberFrame: (SessionKey) -> Void) async throws -> String
    {
        try Wire.version(request)
        guard request["ok"] == nil, let kind = request["kind"]?.text,
            let document = request["document"]?.text, Syntax.validID(document),
            let sessionID = request["session"]?.text, Syntax.validID(sessionID)
        else { throw BridgeError(.invalidMessage) }
        guard let session = machine.session, session.origin == origin, session.id == sessionID else {
            throw BridgeError(.navigationChanged)
        }
        do { try validate(session.key) } catch let error as BridgeError where error.code == .timedOut {
            return Wire.failure(.timedOut, retired: true)
        }
        if kind == "ready" {
            guard case .number(let generation) = request["generation"],
                case .array(let capabilities) = request["capabilities"], capabilities.allSatisfy({ $0.text != nil })
            else { throw BridgeError(.invalidMessage) }
            try session.checkGeneration(generation)
            return try bind(
                session.key, document: document, capabilities: Set(capabilities.compactMap(\.text)),
                rememberFrame: rememberFrame)
        }
        // 网页应用握手回复后即可发起调用，此时激活的 WebKit completion 可能尚未到达。
        guard session.document == document else { throw BridgeError(.navigationChanged) }
        if kind == "confirm" {
            guard case .number(let generation) = request["generation"] else { throw BridgeError(.invalidMessage) }
            try session.checkGeneration(generation)
            return try Wire.success(.null)
        }
        guard let id = request["id"]?.text, Syntax.validID(id) else { throw BridgeError(.invalidMessage) }
        if kind == "cancel" {
            guard session.capabilities.contains("cancel") else { throw BridgeError(.unsupportedFeature) }
            executions.cancel(id, in: session.key)
            return try Wire.success(.null)
        }
        guard kind == "call", let name = request["name"]?.text, let payload = request["payload"] else {
            throw BridgeError(.invalidMessage)
        }
        if let field = request["generation"] {
            guard case .number(let value) = field, Syntax.validGeneration(value) else {
                throw BridgeError(.invalidMessage)
            }
        }
        return try await executions.run(name, payload: payload, id: id, in: session.key, methods: methods) {
            [weak self] in
            guard let self else { throw BridgeError(.invalidated) }
            try self.validate(session.key)
        }
    }
}
