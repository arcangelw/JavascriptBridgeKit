@MainActor final class Executions {
    private struct Key: Hashable {
        let session: SessionKey
        let id: String
    }

    private let clock: RuntimeClock
    private let duration: UInt64
    private var records: [Key: Execution] = [:]

    init(clock: RuntimeClock, duration: UInt64) {
        self.clock = clock
        self.duration = duration
    }

    func take(_ session: SessionKey, reason: BridgeError.Code) -> [Settlement] {
        records.compactMap { key, record in
            key.session == session ? record.take(reason, retired: true) : nil
        }
    }

    func cancel(_ id: String, in session: SessionKey) {
        records[Key(session: session, id: id)]?.stop(.cancelled)
    }

    func run(
        _ name: String, payload: JSONValue, id: String, in session: SessionKey, methods: MethodRegistry,
        authorize: @escaping BridgeMethod.Check
    ) async throws -> String {
        let key = Key(session: session, id: id)
        guard Syntax.validName(name) else { throw BridgeError(.invalidName) }
        guard records[key] == nil else { throw BridgeError(.duplicateRequest) }
        guard records.count < 32 else { throw BridgeError(.busy) }
        guard let method = methods[name] else { throw BridgeError(.methodNotFound) }
        return await withCheckedContinuation { continuation in
            let gate = ReplyGate(clock: clock) { result in
                continuation.resume(returning: (try? result.get()) ?? Wire.failure(.handlerFailed))
            }
            let record = Execution(gate: gate)
            records[key] = record
            gate.arm(duration) { [weak record] in record?.stop(.timedOut) }
            record.task = Task { [weak self, weak record] in
                guard let record else { return }
                defer {
                    // 结束等待或取消不释放执行名额。跨代共享容量，只有原任务退出才能归还。
                    if self?.records[key] === record { self?.records[key] = nil }
                    record.task = nil
                }
                let check: BridgeMethod.Check = {
                    // 自定义编解码和异步处理器都可能跨过换页或取消。来源检查也可能结束会话，
                    // 最后再核对回复权和绝对期限，避免业务在等待已经结束后才开始。
                    guard self?.records[key] === record, gate.pending, !Task.isCancelled else {
                        throw BridgeError(.cancelled)
                    }
                    try authorize()
                    guard record.begin() else { throw BridgeError(.timedOut) }
                }
                let reply: String
                do {
                    try check()
                    let value = try await method.invoke(payload, check)
                    try check()
                    reply = try Wire.success(value)
                } catch let error as BridgeError {
                    reply = Wire.failure(error.code)
                } catch is CancellationError {
                    reply = Wire.failure(.cancelled)
                } catch {
                    reply = Wire.failure(.handlerFailed)
                }
                guard gate.pending else { return }
                gate.finish(.success(gate.expired ? Wire.failure(.timedOut) : reply))
            }
        }
    }
}
