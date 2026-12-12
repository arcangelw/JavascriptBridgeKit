import WebKit

@MainActor final class NavigationAdapter {
    private let starts = NSMapTable<WKNavigation, NSNumber>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private var sequence: UInt64 = 0

    func forward(_ event: BridgeNavigationEvent, to runtime: BridgeRuntime) {
        switch event {
        case .started(let navigation):
            guard let navigation else {
                runtime.apply(.started(nil))
                return
            }
            // 只有首次开始才分配序号。弱键随导航对象消失，旧对象的迟到事件仍携带原序号。
            if starts.object(forKey: navigation) == nil {
                sequence += 1
                starts.setObject(NSNumber(value: sequence), forKey: navigation)
            }
            runtime.apply(.started(identity(navigation)))
        case .committed(let navigation): runtime.commit(identity(navigation))
        case .finished(let navigation): runtime.apply(.finished(identity(navigation)))
        case .failed(let navigation): runtime.apply(.failed(identity(navigation)))
        case .processTerminated: runtime.apply(.processTerminated)
        }
    }

    private func identity(_ navigation: WKNavigation?) -> NavigationID? {
        guard let navigation else { return nil }
        guard let number = starts.object(forKey: navigation) else { return .unknown }
        return .sequence(number.uint64Value)
    }
}
