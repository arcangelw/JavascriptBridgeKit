import JavascriptBridgeKit
import WebKit

struct Echo: Codable, Sendable, Equatable {
    let text: String

    private var preview: String {
        let prefix = text.prefix(96)
        return prefix.count == text.count ? text : "\(prefix)…"
    }

    func result(_ reply: Echo, method: String) -> String {
        let outcome = self == reply ? "回显一致" : "回显不符"
        return "\(preview) → \(reply.preview) · \(method) \(outcome)"
    }
}

@MainActor func makeEchoBridge() throws -> WebBridge {
    try makeEchoBridge(onEcho: nil)
}

@MainActor private func makeEchoBridge(onEcho: (@MainActor @Sendable (Echo) -> Void)?) throws -> WebBridge {
    let origin = try BridgeOrigin("https://bridge-demo.invalid")
    let bridge = try WebBridge(
        allowedOrigins: [origin], configuration: BridgeConfiguration(websiteDataStore: .nonPersistent()))
    do {
        try bridge.register("native.echo", input: Echo.self, output: Echo.self) { request in
            onEcho?(request)
            return request
        }
        try bridge.register("native.pause", input: BridgeNull.self, output: BridgeNull.self) { _ in
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return BridgeNull()
        }
        return bridge
    } catch {
        bridge.invalidate()
        throw error
    }
}

@MainActor func roundTrip(using bridge: WebBridge) async throws -> Echo {
    try await bridge.call("web.echo", Echo(text: "你好"), as: Echo.self)
}

@MainActor final class DemoCalls {
    var log: ((String) -> Void)?
    private var operation: Task<Void, Never>?

    func makeBridge() throws -> WebBridge {
        try makeEchoBridge { [weak self] request in
            self?.log?("Web → Swift · " + request.result(request, method: "native.echo"))
        }
    }

    func perform(_ action: DemoAction, input: String, on bridge: WebBridge) {
        switch action {
        case .echo:
            send("web.echo", on: bridge) { bridge in
                let request = Echo(text: input)
                let reply = try await bridge.call("web.echo", request, as: Echo.self)
                return request.result(reply, method: "web.echo")
            }
        case .event:
            send("app.notice", on: bridge) { bridge in
                try await bridge.emit("app.notice", BridgeNull())
                return "app.notice 已投递"
            }
        case .pause, .missing:
            let method = action == .pause ? "web.pause" : "web.missing"
            send(method, on: bridge) { bridge in
                _ = try await bridge.call(method, BridgeNull(), as: BridgeNull.self)
                return "\(method) 已完成"
            }
        case .cancel:
            guard operation != nil else { return }
            cancel()
            log?("Swift → Web · 已取消 · cancelled")
        default:
            break
        }
    }

    private func send(
        _ method: String, on bridge: WebBridge, work: @escaping @MainActor (WebBridge) async throws -> String
    ) {
        cancel()
        let generation = bridge.generation
        operation = Task { [weak self, weak bridge] in
            guard let bridge, !Task.isCancelled, generation == bridge.generation else { return }
            let result: String
            do {
                result = try await work(bridge)
            } catch {
                result = "\(method) · \(demoError(error))"
            }
            guard !Task.isCancelled, generation == bridge.generation, bridge.state != .invalidated else { return }
            self?.operation = nil
            self?.log?("Swift → Web · \(result)")
        }
    }

    func cancel() {
        let pending = operation
        operation = nil
        pending?.cancel()
    }

    deinit { operation?.cancel() }
}
