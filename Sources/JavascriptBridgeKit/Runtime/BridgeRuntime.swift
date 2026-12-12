@MainActor final class BridgeRuntime {
    typealias StateObserver = @MainActor (BridgeState) -> Void

    let methods = MethodRegistry()
    let pending: PendingCalls
    let executions: Executions
    let transport: any DocumentTransport
    let clock: RuntimeClock
    let makeID: @MainActor () -> String
    let duration: UInt64
    private(set) var machine: SessionMachine
    private var timer: Task<Void, Never>?
    private var storedObserver: StateObserver?

    var observer: StateObserver? {
        get { storedObserver }
        set {
            var replacement = newValue
            swap(&storedObserver, &replacement)
        }
    }

    var state: BridgeState { machine.state }
    var generation: Int { machine.generation }

    init(
        transport: any DocumentTransport, origins: Set<BridgeOrigin>, duration: UInt64,
        clock: RuntimeClock = RuntimeClock(), makeID: @escaping @MainActor () -> String = Syntax.id
    ) {
        self.transport = transport
        self.duration = duration
        self.clock = clock
        self.makeID = makeID
        machine = SessionMachine(origins: origins, duration: duration)
        pending = PendingCalls(clock: clock)
        executions = Executions(clock: clock, duration: duration)
    }

    func invalidate() { apply(.invalidate) }

    func commit(_ navigation: NavigationID?) {
        guard state != .invalidated else { return }
        // 读取宿主子类的 url 时可能同步发生另一次导航，不能把读到的来源交给已失效的提交。
        let revision = machine.revision
        let page = transport.origin
        let sessionID = makeID()
        guard revision == machine.revision else { return }
        apply(.committed(navigation, page: page, sessionID: sessionID))
    }

    @discardableResult
    func apply(_ event: SessionMachine.Event) -> BridgeState {
        let now = clock.now()
        let commands = machine.handle(event, now: now)
        let revision = machine.revision
        let committed = state
        for command in commands {
            // 先完整清理旧会话。取消处理器或状态观察者若同步换页，外层就不能再发布旧状态或启动旧激活。
            guard machine.revision == revision else { break }
            switch command {
            case .end(let previous, let reason, let scope):
                end(previous, reason: reason, scope: scope)
            case .arm(let session):
                timer = clock.schedule(session.deadline) { [weak self] in
                    guard let self, self.state == .activating else { return }
                    try? self.validate(session.key)
                }
            case .disarm:
                let timer = timer
                self.timer = nil
                timer?.cancel()
            case .publish(let state):
                let notify = observer
                if state == .invalidated { observer = nil }
                notify?(state)
            case .activate(let session, let attempt):
                activate(session, attempt: attempt)
            }
        }
        // 调用方需要本次转换的失败原因。观察者可能已让当前状态进入下一次导航。
        return committed
    }

    private func end(_ previous: DocumentSession?, reason: BridgeError.Code, scope: SessionMachine.Scope) {
        // Task.cancel() 可同步运行宿主代码。先固定旧代的目标和全部结算权，后续只清理这些局部值。
        let timer = timer
        self.timer = nil
        let outgoing = previous.map { pending.take($0.key, reason: reason) } ?? []
        let incoming = previous.map { executions.take($0.key, reason: reason) } ?? []
        let retire = previous.flatMap(transport.detach)
        if scope == .process { transport.retireSlots() }
        if scope == .instance { methods.invalidate() }
        if scope != .process, let previous, let retire, transport.origin == previous.origin {
            let fields: [String: JSONValue] = [
                "kind": .string("retire"), "generation": .number(Double(previous.generation)),
                "reason": .string(reason.rawValue),
            ]
            try? retire(Wire.envelope(fields, for: previous))
        }
        if scope == .instance {
            transport.retireSlots()
            transport.uninstall()
        }
        timer?.cancel()
        for settle in outgoing { settle() }
        for settle in incoming { settle() }
    }

    private func activate(_ session: DocumentSession, attempt: SessionMachine.Attempt) {
        let key = session.key
        guard machine.expects(key, attempt: attempt) else { return }
        do { try validate(key) } catch { return }
        let complete: TransportReply = { [weak self] result in
            guard let self, self.machine.expects(key, attempt: attempt) else { return }
            self.apply(.activated(key, attempt, page: self.transport.origin, result: result))
        }
        do {
            try transport.activate(session, completion: complete)
        } catch {
            complete(.failure(error as? BridgeError ?? BridgeError(.transportError)))
        }
    }

    func validate(_ key: SessionKey) throws {
        guard state != .invalidated else { throw BridgeError(.invalidated) }
        guard key == machine.session?.key else { throw BridgeError(.navigationChanged) }
        let committed = apply(.validate(key, page: transport.origin))
        if case .failed(let code) = committed { throw BridgeError(code) }
        guard key == machine.session?.key else { throw BridgeError(.navigationChanged) }
    }

    func bind(
        _ key: SessionKey, document: String, capabilities: Set<String>, rememberFrame: (SessionKey) -> Void
    ) throws -> String {
        let first = machine.session?.binding == nil
        let binding = try machine.bind(key, document: document, capabilities: capabilities)
        if first {
            // 只让首次握手选定投递 frame。保存目标可能调用外部代码，回复前再核对会话。
            rememberFrame(key)
            try validate(key)
        }
        return try Wire.success(.object(["capabilities": .array(binding.capabilities.sorted().map(JSONValue.string))]))
    }

}
