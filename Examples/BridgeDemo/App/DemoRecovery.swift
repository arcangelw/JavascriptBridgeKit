import JavascriptBridgeKit
import WebKit

@MainActor final class DemoRecovery {
    private final class Hold {
        let generation: Int
        var continuation: CheckedContinuation<String?, Never>?

        init(generation: Int) { self.generation = generation }

        func resume(_ value: String?) {
            let pending = continuation
            continuation = nil
            pending?.resume(returning: value)
        }

        deinit { continuation?.resume(returning: nil) }
    }

    var log: ((String) -> Void)?
    private var holds: [String: Hold] = [:]
    private var deniedCalls = 0
    private var visit = 0

    func install(on bridge: WebBridge, allowHolds: Bool) throws {
        try bridge.register("native.denied", input: BridgeNull.self, output: Int.self) { [weak self] _ in
            guard let self else { throw BridgeError(.invalidated) }
            self.deniedCalls += 1
            return self.deniedCalls
        }
        guard allowHolds else { return }
        try bridge.register("native.held", input: String.self, output: String.self) { [weak self, weak bridge] id in
            let generation = bridge?.generation
            let visit = self?.visit
            let value = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                guard let self, let bridge, bridge.state == .ready, let hold = self.holds[id],
                    hold.generation == bridge.generation, hold.continuation == nil
                else {
                    continuation.resume(returning: nil)
                    return
                }
                hold.continuation = continuation
                self.log?("Web → Swift · native.held 等待")
            }
            guard let value else { throw BridgeError(.cancelled) }
            if let bridge, bridge.generation == generation, bridge.state == .ready, self?.visit == visit,
                !Task.isCancelled
            {
                self?.log?("Web → Swift · native.held · \(value)")
            }
            return value
        }
    }

    func hold(on bridge: WebBridge) {
        guard bridge.state == .ready else { return }
        // 连续点击会创建多次独立调用，每次都要保留自己的恢复点。
        let id = UUID().uuidString
        holds[id] = Hold(generation: bridge.generation)
        bridge.webView.callAsyncJavaScript(
            "return await JavascriptBridge.call('native.held', id)", arguments: ["id": id], in: nil, in: .page
        ) { [weak self] _ in
            if self?.holds[id]?.continuation == nil { self?.holds.removeValue(forKey: id) }
        }
    }

    func release() {
        let pending = holds
        holds.removeAll()
        for hold in pending.values { hold.resume("旧代结果") }
    }

    func navigationStarted() {
        visit += 1
        // 未进入业务的请求随换页丢弃。已挂起的请求留到手动释放，演示迟到结果不会写回新页。
        holds = holds.filter { $0.value.continuation != nil }
    }

    func reset() {
        holds.removeAll()
        deniedCalls = 0
    }

    func showDenial(in view: WKWebView) -> String {
        // 这是主文档提交时的授权结果和计数快照。网页单独报告 SDK 是否发出了调用。
        let code = BridgeError.Code.forbiddenOrigin.rawValue
        let count = deniedCalls
        view.callAsyncJavaScript(
            """
            if (location.origin !== 'https://denied.invalid') return
            window.hostDenial = {code, count}
            dispatchEvent(new Event('host-denial'))
            """, arguments: ["code": code, "count": count],
            in: nil, in: .page, completionHandler: nil)
        return "主文档来源被拒 · \(code) · 原生业务进入 \(count) 次"
    }
}
