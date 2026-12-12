typealias Settlement = @MainActor () -> Void

@MainActor final class ReplyGate {
    private let clock: RuntimeClock
    private var reply: ((Result<String, BridgeError>) -> Void)?
    private var timer: Task<Void, Never>?
    private(set) var deadline: UInt64 = 0
    var pending: Bool { reply != nil }

    init(clock: RuntimeClock = RuntimeClock(), reply: @escaping (Result<String, BridgeError>) -> Void) {
        self.clock = clock
        self.reply = reply
    }

    func arm(_ duration: UInt64, timeout: @escaping @MainActor () -> Void) {
        arm(at: clock.now() + duration, timeout: timeout)
    }

    func arm(at deadline: UInt64, timeout: @escaping @MainActor () -> Void) {
        self.deadline = deadline
        timer = clock.schedule(deadline, action: timeout)
    }

    var expired: Bool { clock.now() >= deadline }

    // 先取走唯一的回复权，再由调用方执行返回的闭包。换页时可先收齐整批回复，
    // 避免第一个任务的取消处理器同步重入，改变其他旧请求的结束原因。
    func take(_ result: Result<String, BridgeError>) -> Settlement? {
        guard let reply else { return nil }
        let timer = timer
        self.reply = nil
        self.timer = nil
        return {
            timer?.cancel()
            reply(result)
        }
    }

    func finish(_ result: Result<String, BridgeError>) { take(result)?() }
}

@MainActor final class Execution {
    let gate: ReplyGate
    var task: Task<Void, Never>?
    init(gate: ReplyGate) {
        self.gate = gate
    }

    func take(_ code: BridgeError.Code, retired: Bool = false) -> Settlement? {
        guard let settle = gate.take(.success(Wire.failure(code, retired: retired))) else { return nil }
        let task = task
        return {
            settle()
            task?.cancel()
        }
    }

    func stop(_ code: BridgeError.Code) { take(code)?() }

    func begin() -> Bool {
        // 解码等同步工作可能占用 MainActor 直到期限之后，此时定时任务还没有机会运行。
        if gate.expired { stop(.timedOut) }
        return gate.pending
    }
}
