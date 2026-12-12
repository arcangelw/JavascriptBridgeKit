import Foundation

/// 标识一次成功的批量注册。句柄弱引用方法表，释放句柄不会自动卸载。
@MainActor public final class BridgeRegistration {
    private weak var registry: MethodRegistry?
    private let identity: UUID

    init(registry: MethodRegistry, identity: UUID) {
        self.registry = registry
        self.identity = identity
    }

    /// 在 MainActor 同步移除仍属于本批次的方法，可重复调用。
    ///
    /// 已重新注册的同名方法、其他批次和正在执行的处理器均不受影响。实例失效后调用没有副作用。
    public func uninstall() {
        let owner = registry
        registry = nil
        owner?.remove(identity: identity)
    }
}
