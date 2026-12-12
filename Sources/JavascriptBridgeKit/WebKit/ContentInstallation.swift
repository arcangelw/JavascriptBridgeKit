import WebKit

@MainActor final class ContentInstallation {
    // 宿主控制器会保留启动脚本，解绑后仍不能再次安装。按对象身份弱记录，避免延长控制器的生命周期。
    private static let used = NSHashTable<WKUserContentController>(options: [.weakMemory, .objectPointerPersonality])
    let controller: WKUserContentController
    let origins: Set<BridgeOrigin>
    let channel: String
    let slot = "__jbk_" + Syntax.id().replacingOccurrences(of: "-", with: "")
    let stamp = Syntax.id()
    let endpoint = MessageEndpoint()
    private let script: WKUserScript
    private let ownsController: Bool
    private var installed = true

    init(controller: WKUserContentController, origins: Set<BridgeOrigin>, ownsController: Bool) throws {
        guard !origins.isEmpty, !Self.used.contains(controller),
            let url = Bundle.module.url(forResource: "bridge", withExtension: "js"),
            let template = try? String(contentsOf: url, encoding: .utf8)
        else { throw BridgeError(.invalidConfiguration) }
        self.controller = controller
        self.origins = origins
        self.ownsController = ownsController
        channel = ownsController ? "javascriptBridgeKit" : "jbk_" + Syntax.id().replacingOccurrences(of: "-", with: "")
        let source = template.replacingOccurrences(of: "__JBK_CHANNEL__", with: channel)
            .replacingOccurrences(of: "__JBK_SLOT__", with: slot)
            .replacingOccurrences(of: "__JBK_STAMP__", with: stamp)
        script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
        Self.used.add(controller)
        controller.addScriptMessageHandler(endpoint, contentWorld: .page, name: channel)
        controller.addUserScript(script)
    }

    func remove() {
        guard installed else { return }
        installed = false
        endpoint.core = nil
        controller.removeScriptMessageHandler(forName: channel, contentWorld: .page)
        // WebKit 只支持整组移除脚本。宿主的脚本和排列由宿主独占管理。
        if ownsController {
            let external = controller.userScripts.filter { $0 !== script }
            controller.removeAllUserScripts()
            for script in external { controller.addUserScript(script) }
        }
    }
}
