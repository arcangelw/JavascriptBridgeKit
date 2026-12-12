// 往返缓存可恢复同一份 Document。等待、执行和投递目标按本次导航的会话归属，不能只按文档 ID 查找。
struct SessionKey: Hashable, Sendable {
    let generation: Int
    let id: String
}

struct DocumentSession: Equatable, Sendable {
    struct Binding: Equatable, Sendable {
        let document: String
        let capabilities: Set<String>
    }

    let key: SessionKey
    let origin: BridgeOrigin
    // 从提交时起算，首次激活与补试共用。就绪后每次业务调用另行计时。
    let deadline: UInt64
    var binding: Binding?

    var generation: Int { key.generation }
    var id: String { key.id }
    var document: String? { binding?.document }
    var capabilities: Set<String> { binding?.capabilities ?? [] }

    func checkGeneration(_ generation: Double) throws {
        guard Syntax.validGeneration(generation) else { throw BridgeError(.invalidMessage) }
        guard generation == Double(key.generation) else { throw BridgeError(.navigationChanged) }
    }
}

enum NavigationID: Equatable, Sendable {
    case unknown
    case sequence(UInt64)
}
