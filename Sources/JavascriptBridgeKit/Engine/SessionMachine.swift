struct SessionMachine: Sendable {
    enum Attempt: Equatable, Sendable {
        case first
        case retry
    }

    enum Event: Sendable {
        case started(NavigationID?)
        case committed(NavigationID?, page: BridgeOrigin?, sessionID: String)
        case finished(NavigationID?)
        case failed(NavigationID?)
        case processTerminated
        case validate(SessionKey, page: BridgeOrigin?)
        case activated(SessionKey, Attempt, page: BridgeOrigin?, result: Result<String?, BridgeError>)
        case lostTarget(SessionKey)
        case invalidate
    }

    enum Scope: Sendable {
        case document
        case process
        case instance
    }

    enum Command: Equatable, Sendable {
        case end(DocumentSession?, BridgeError.Code, Scope)
        case arm(DocumentSession)
        case disarm
        case publish(BridgeState)
        case activate(DocumentSession, Attempt)
    }

    private enum Activation: Sendable {
        case first(finished: Bool)
        case waitingForFinish
        case retry
        case unavailable

        var attempt: Attempt? {
            switch self {
            case .first: return .first
            case .waitingForFinish, .unavailable: return nil
            case .retry: return .retry
            }
        }
    }

    private enum Phase: Sendable {
        case navigation(finished: Bool)
        case activating(DocumentSession, Activation)
        case ready(DocumentSession)
        case failed(BridgeError.Code)
        case invalidated
    }

    let policy: OriginPolicy
    private let duration: UInt64
    private var phase = Phase.navigation(finished: false)
    private var lastStart: UInt64 = 0
    private(set) var generation = 0
    private(set) var revision: UInt64 = 0

    init(origins: Set<BridgeOrigin>, duration: UInt64) {
        policy = OriginPolicy(allowed: origins)
        self.duration = duration
    }

    var state: BridgeState {
        switch phase {
        case .navigation: return .navigation
        case .activating: return .activating
        case .ready: return .ready
        case .failed(let code): return .failed(code)
        case .invalidated: return .invalidated
        }
    }

    var session: DocumentSession? {
        switch phase {
        case .activating(let session, _), .ready(let session): return session
        default: return nil
        }
    }

    private var navigation: NavigationID? {
        switch phase {
        case .failed, .invalidated: return nil
        default: return lastStart == 0 ? nil : .sequence(lastStart)
        }
    }

    func expects(_ key: SessionKey, attempt: Attempt) -> Bool {
        guard case .activating(let session, let progress) = phase else { return false }
        return session.key == key && progress.attempt == attempt
    }

    // 同步观察者可以在命令执行途中改变状态。只在对外发布新状态时递增 revision，
    // 让重入的导航淘汰旧命令，同时允许同一会话的握手和 finish 先于激活回调到达。
    mutating func handle(_ event: Event, now: UInt64) -> [Command] {
        guard state != .invalidated else { return [] }
        switch event {
        case .started(let identity):
            guard case .sequence(let sequence) = identity else { return fail(.navigationChanged) }
            guard sequence > lastStart else { return [] }
            lastStart = sequence
            generation += 1
            return end(.navigation(finished: false), reason: .navigationChanged)
        case .committed(let identity, let page, let sessionID):
            // 旧导航提交可按序号忽略。缺少对应开始事件时无法确认当前文档，继续沿用旧授权会误投。
            guard case .sequence(let sequence) = identity, sequence <= lastStart else {
                return fail(.navigationChanged)
            }
            guard identity == navigation, case .navigation(let finished) = phase else { return [] }
            guard let page, policy.allows(page) else { return fail(.forbiddenOrigin) }
            let session = DocumentSession(
                key: SessionKey(generation: generation, id: sessionID), origin: page,
                deadline: now + duration)
            phase = .activating(session, .first(finished: finished))
            revision += 1
            return [.arm(session), .publish(.activating), .activate(session, .first)]
        case .finished(let identity):
            guard let identity, identity == navigation else { return [] }
            if case .activating(let session, _) = phase, now >= session.deadline { return fail(.timedOut) }
            return finish()
        case .failed(let identity):
            return identity == nil || identity == navigation ? fail(.navigationChanged) : []
        case .processTerminated:
            generation += 1
            return end(.failed(.processTerminated), reason: .processTerminated, scope: .process)
        case .validate(let key, let page):
            return validate(key, page: page, now: now)
        case .activated(let key, let attempt, let page, let result):
            guard expects(key, attempt: attempt) else { return [] }
            let commands = validate(key, page: page, now: now)
            return commands.isEmpty ? complete(result) : commands
        case .lostTarget(let key):
            return key == session?.key ? fail(.navigationChanged) : []
        case .invalidate:
            return end(.invalidated, reason: .invalidated, scope: .instance)
        }
    }

    private mutating func validate(_ key: SessionKey, page: BridgeOrigin?, now: UInt64) -> [Command] {
        guard let session, session.key == key else { return [] }
        if state == .activating, now >= session.deadline { return fail(.timedOut) }
        return policy.matches(session, page: page) ? [] : fail(.navigationChanged)
    }

    private mutating func finish() -> [Command] {
        switch phase {
        case .navigation:
            phase = .navigation(finished: true)
        case .activating(let session, .first):
            phase = .activating(session, .first(finished: true))
        case .activating(let session, .waitingForFinish):
            return retry(session)
        default: break
        }
        return []
    }

    mutating func bind(_ key: SessionKey, document: String, capabilities: Set<String>) throws -> DocumentSession.Binding
    {
        guard let session, session.key == key else { throw BridgeError(.navigationChanged) }
        if let binding = session.binding {
            // 重复握手只能重取首次结果，不能更换目标文档或重新协商能力。
            guard binding.document == document else { throw BridgeError(.navigationChanged) }
            return binding
        }
        guard case .activating(var pending, let activation) = phase else { throw BridgeError(.navigationChanged) }
        let binding = DocumentSession.Binding(
            document: document, capabilities: capabilities.intersection(["events", "cancel"]))
        pending.binding = binding
        phase = .activating(pending, activation)
        return binding
    }

    private mutating func complete(_ result: Result<String?, BridgeError>) -> [Command] {
        guard case .activating(let session, let activation) = phase else { return [] }
        switch result {
        case .failure(let error):
            return fail(error.code)
        case .success(nil):
            return fail(.navigationChanged)
        case .success("missing"):
            // didFinish 和首次查找结果可能以任一顺序到达。两者都到齐才补试一次，再次缺失就等原期限结束。
            if case .first(finished: true) = activation { return retry(session) }
            phase = .activating(session, activation.attempt == .first ? .waitingForFinish : .unavailable)
            return []
        case .success(let text?):
            if let code = BridgeError.Code(rawValue: text) { return fail(code) }
            guard session.document == text else { return fail(.navigationChanged) }
            phase = .ready(session)
            revision += 1
            return [.disarm, .publish(.ready)]
        }
    }

    private mutating func retry(_ session: DocumentSession) -> [Command] {
        phase = .activating(session, .retry)
        return [.activate(session, .retry)]
    }

    private mutating func fail(_ reason: BridgeError.Code) -> [Command] {
        end(.failed(reason), reason: reason)
    }

    private mutating func end(_ next: Phase, reason: BridgeError.Code, scope: Scope = .document) -> [Command] {
        let previous = session
        phase = next
        revision += 1
        return [.end(previous, reason, scope), .publish(state)]
    }
}
