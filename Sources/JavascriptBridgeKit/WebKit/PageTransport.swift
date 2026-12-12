import WebKit

typealias PageEvaluation =
    @MainActor (
        WKWebView, String, [String: Any], WKFrameInfo?,
        @escaping @MainActor @Sendable (Result<Any, Error>) -> Void
    ) -> Void

@MainActor final class PageTransport: DocumentTransport {
    static let evaluatePage: PageEvaluation = { view, body, arguments, frame, complete in
        view.callAsyncJavaScript(body, arguments: arguments, in: frame, in: .page, completionHandler: complete)
    }

    private static let lookup = """
        const own = key => Object.getOwnPropertyDescriptor(window, key);
        const installed = own(slot);
        const candidate = installed?.value;
        const owner = candidate && typeof candidate === 'object' && Object.getOwnPropertyDescriptor(candidate,'__jbkOwner');
        const sdk = owner && 'value' in owner && owner.value === stamp ? candidate : null;
        """
    private static let activation = """
        if (location.protocol !== 'https:' || location.origin !== expectedOrigin) return null;
        \(lookup)
        if (!sdk) return 'missing';
        return await sdk._activate(generation, session);
        """
    private static let delivery = """
        if (location.protocol !== 'https:' || location.origin !== expectedOrigin) return null;
        \(lookup)
        if (!sdk || sdk._documentID !== documentID || sdk._sessionID !== session) return null;
        return await sdk._receive(wire);
        """

    let webView: WKWebView
    let installation: ContentInstallation
    var defaultObserver: BridgeNavigationDelegate?
    var origin: BridgeOrigin? { BridgeOrigin.from(webView.url) }
    private var target: (session: SessionKey, frame: WKFrameInfo)?
    private let slots = TransportSlots()
    private let evaluate: PageEvaluation

    init(view: WKWebView, installation: ContentInstallation, evaluate: @escaping PageEvaluation) {
        webView = view
        self.installation = installation
        self.evaluate = evaluate
    }

    func bind(_ frame: WKFrameInfo, to session: SessionKey) {
        target = (session, frame)
    }

    func detach(_ session: DocumentSession) -> Retirement? {
        guard let target, target.session == session.key else { return nil }
        // 发退役通知前宿主可能已重入并绑定新页面。闭包只保留旧 frame，不能再次查询当前目标。
        self.target = nil
        return { [self] wire in
            try deliver(wire, to: session, frame: target.frame, lane: .control) { _ in }
        }
    }

    func retireSlots() { slots.retire() }
    func uninstall() {
        if let defaultObserver, webView.navigationDelegate === defaultObserver { webView.navigationDelegate = nil }
        installation.remove()
    }

    func activate(_ session: DocumentSession, completion: @escaping TransportReply) throws {
        try submit(
            Self.activation,
            arguments: [
                "expectedOrigin": session.origin.serialized, "session": session.id,
                "generation": session.generation, "slot": installation.slot, "stamp": installation.stamp,
            ], frame: nil, lane: .handshake, completion: completion)
    }

    func deliver(_ wire: String, to session: DocumentSession, lane: Lane, completion: @escaping TransportReply) throws {
        // 缺失或失效的 frame 不得回退到 nil，WebKit 会把 nil 解释成当前主文档。
        guard let target, target.session == session.key else { throw BridgeError(.navigationChanged) }
        try deliver(wire, to: session, frame: target.frame, lane: lane, completion: completion)
    }

    private func deliver(
        _ wire: String, to session: DocumentSession, frame: WKFrameInfo, lane: Lane,
        completion: @escaping TransportReply
    ) throws {
        guard let document = session.document else { throw BridgeError(.navigationChanged) }
        try submit(
            Self.delivery,
            arguments: [
                "expectedOrigin": session.origin.serialized, "session": session.id,
                "documentID": document, "wire": wire, "slot": installation.slot, "stamp": installation.stamp,
            ], frame: frame, lane: lane, completion: completion)
    }

    private func submit(
        _ body: String, arguments: [String: Any], frame: WKFrameInfo?, lane: Lane,
        completion: @escaping TransportReply
    ) throws {
        let token = try slots.acquire(lane)
        evaluate(webView, body, arguments, frame) { [slots] result in
            // 逻辑超时不归还物理名额。迟到回调只释放它最初取得的令牌。
            guard slots.release(lane, token) else { return }
            switch result {
            case .success(let value):
                do {
                    completion(.success(value is NSNull ? nil : try Wire.webKitText(value)))
                } catch {
                    completion(.failure(error as? BridgeError ?? BridgeError(.invalidMessage)))
                }
            case .failure:
                completion(.failure(BridgeError(.transportError)))
            }
        }
    }
}
