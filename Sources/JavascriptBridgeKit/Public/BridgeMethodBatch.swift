/// 在 MainActor 暂存一批原生方法，直到 ``WebBridge/install(_:)`` 成功返回才对网页可见。
@MainActor public struct BridgeMethodBatch {
    private(set) var methods: [String: BridgeMethod] = [:]

    init() {}

    /// 在当前批次中登记一个由 MainActor 异步执行的方法。
    ///
    /// - Parameters:
    ///   - name: 至少两段的 ASCII 点分名称，限 96 字节，各段以小写字母开头，`bridge.` 为保留前缀。
    ///   - input: 输入 DTO 类型，无参数可使用 ``BridgeNull``。
    ///   - output: 成功结果 DTO 类型，无返回值可使用 ``BridgeNull``。
    ///   - handler: 接收已解码输入的可发送闭包，负责业务授权和协作响应取消。卸载不打断已开始的执行。
    /// - Throws: 名称无效或批内重名时抛出 ``BridgeError``。与已安装方法的冲突在整批提交时检查。
    public mutating func register<Input: Codable & Sendable, Output: Codable & Sendable>(
        _ name: String, input: Input.Type, output: Output.Type,
        handler: @escaping @MainActor @Sendable (Input) async throws -> Output
    ) throws {
        guard Syntax.validName(name) else { throw BridgeError(.invalidName) }
        guard methods[name] == nil else { throw BridgeError(.duplicateMethod) }
        methods[name] = BridgeMethod(input: input, output: output, handler: handler)
    }
}
