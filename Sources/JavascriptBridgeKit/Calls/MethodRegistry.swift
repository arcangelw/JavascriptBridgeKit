import Foundation

@MainActor struct BridgeMethod {
    typealias Check = @MainActor () throws -> Void
    let invoke: @MainActor (JSONValue, Check) async throws -> JSONValue

    init<Input: Codable & Sendable, Output: Codable & Sendable>(
        input: Input.Type, output: Output.Type,
        handler: @escaping @MainActor @Sendable (Input) async throws -> Output
    ) {
        invoke = { payload, check in
            let decoded = try Wire.decode(input, payload)
            // 自定义 init(from:) 可同步关闭实例或切换文档。检查与进入业务之间不能再有挂起点。
            try check()
            let result = try await handler(decoded)
            try check()
            return try Wire.payload(result)
        }
    }
}

@MainActor final class MethodRegistry {
    private struct Entry {
        let identity: UUID
        let method: BridgeMethod
    }

    private var entries: [String: Entry] = [:]
    private var closed = false

    subscript(_ name: String) -> BridgeMethod? { entries[name]?.method }

    func install(_ build: (inout BridgeMethodBatch) throws -> Void) throws -> BridgeRegistration {
        guard !closed else { throw BridgeError(.invalidated) }
        var batch = BridgeMethodBatch()
        try build(&batch)
        // 构造闭包可重入注册、注销或关闭。只对返回时的活动表做一次冲突检查。
        guard !closed else { throw BridgeError(.invalidated) }
        var next = entries
        let identity = UUID()
        for (name, method) in batch.methods {
            guard next[name] == nil else { throw BridgeError(.duplicateMethod) }
            next[name] = Entry(identity: identity, method: method)
        }
        entries = next
        return BridgeRegistration(registry: self, identity: identity)
    }

    func register<Input: Codable & Sendable, Output: Codable & Sendable>(
        _ name: String, input: Input.Type, output: Output.Type,
        handler: @escaping @MainActor @Sendable (Input) async throws -> Output
    ) throws {
        _ = try install { try $0.register(name, input: input, output: output, handler: handler) }
    }

    func remove(_ name: String) { entries.removeValue(forKey: name) }

    func remove(identity: UUID) {
        // 先交换整张表再释放旧闭包，避免捕获对象的析构观察到部分卸载。
        var remaining = entries.filter { $0.value.identity != identity }
        swap(&entries, &remaining)
    }

    func invalidate() {
        closed = true
        var empty: [String: Entry] = [:]
        swap(&entries, &empty)
    }
}
