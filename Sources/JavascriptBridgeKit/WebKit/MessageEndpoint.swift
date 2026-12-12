import WebKit

@MainActor final class MessageEndpoint: NSObject, WKScriptMessageHandlerWithReply {
    // 内容控制器持有端点。反向弱引用让宿主可以独立保留视图，也让待绑定和已解绑的端点拒绝调用。
    weak var core: BridgeRuntime?
    weak var transport: PageTransport?
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let core, let transport, core.state != .invalidated else {
            return (Wire.failure(.invalidated, retired: true), nil)
        }
        do {
            let frame = message.frameInfo
            guard userContentController === transport.installation.controller, message.webView === transport.webView,
                message.name == transport.installation.channel,
                message.world == .page, frame.isMainFrame, frame.webView === transport.webView
            else { throw BridgeError(.forbiddenFrame) }
            let origin = frame.securityOrigin
            let frameOrigin = try? BridgeOrigin(
                origin.protocol + "://" + origin.host + (origin.port == 0 ? "" : ":\(origin.port)"))
            // 页面能自行构造报文，来源必须先由 WebKit 的安全来源、frame 请求和当前视图地址共同确认。
            let authorized = try core.authorize(frame: frameOrigin, request: BridgeOrigin.from(frame.request.url))
            let request = try Wire.parse(Wire.webKitText(message.body))
            let reply = try await core.receive(request, origin: authorized) { session in
                transport.bind(frame, to: session)
            }
            return (reply, nil)
        } catch let error as BridgeError {
            let retired = [.invalidated, .navigationChanged, .processTerminated, .forbiddenOrigin].contains(error.code)
            return (Wire.failure(error.code, retired: retired), nil)
        } catch {
            return (Wire.failure(.invalidMessage), nil)
        }
    }
}
