import JavascriptBridgeKit
import UIKit
import WebKit

@MainActor final class ShopWebView: WKWebView {}

@MainActor final class ShopNavigationDelegate: NavigationForwarder {
    private(set) var decisions: [String: Int] = [:]
    private(set) var finishes = 0
    var log: ((String) -> Void)?

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(webView, didFinish: navigation)
        finishes += 1
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, url.scheme == "shop-action" else { return .allow }
        decisions[url.lastPathComponent, default: 0] += 1
        log?("Web → 宿主 · 已拦截业务链接")
        return .cancel
    }
}

@MainActor final class ShopPresenter: NSObject, WKUIDelegate {
    private(set) var completions: [String: Int] = [:]
    var log: ((String) -> Void)?
    private weak var dialog: UIAlertController?
    private var pending: (@MainActor @Sendable () -> Void)?

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        guard pending == nil, let owner = webView.window?.rootViewController, owner.presentedViewController == nil
        else {
            completionHandler()
            return
        }
        let alert = UIAlertController(title: "宿主对话框", message: message, preferredStyle: .alert)
        dialog = alert
        pending = completionHandler
        alert.addAction(
            UIAlertAction(title: "关闭", style: .default) { [weak self, weak alert] _ in
                guard let self, let alert, self.dialog === alert else { return }
                self.completions[message, default: 0] += 1
                self.finish()
                self.log?("Web → 宿主 · 已关闭网页对话框")
            })
        owner.present(alert, animated: true)
    }

    func dismiss() {
        dialog?.dismiss(animated: false)
        finish()
    }

    private func finish() {
        // 用户关窗和页面退出都可能到达这里。先取走回调，防止回调重入时重复完成。
        let completion = pending
        pending = nil
        dialog = nil
        completion?()
    }
}

@MainActor private final class ShopStatus: NSObject, WKScriptMessageHandlerWithReply {
    weak var view: WKWebView?
    let navigation: ShopNavigationDelegate
    let presenter: ShopPresenter

    init(view: WKWebView, navigation: ShopNavigationDelegate, presenter: ShopPresenter) {
        self.view = view
        self.navigation = navigation
        self.presenter = presenter
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage)
        async -> (Any?, String?)
    {
        guard let view, message.webView === view, message.frameInfo.isMainFrame else { return (nil, "页面无效") }
        guard let key = message.body as? String else { return (nil, "点击标识无效") }
        return (
            ["policy": navigation.decisions[key, default: 0], "dialog": presenter.completions[key, default: 0]], nil
        )
    }
}

@MainActor final class ShopPage {
    let view: ShopWebView
    let navigation = ShopNavigationDelegate()
    let presenter = ShopPresenter()
    let inventory = InventoryModule()
    private(set) var bridge: WebBridge?

    init(configuration: WKWebViewConfiguration = WKWebViewConfiguration()) throws {
        let controller = configuration.userContentController
        let installation = try WebBridge.prepare(
            in: controller, allowedOrigins: [BridgeOrigin("https://bridge-demo.invalid")])
        // 绑定成功会移交安装，之后 cancel 无副作用。绑定前抛错则在这里撤掉待用通道。
        defer { installation.cancel() }
        for source in ["window.shopScripts=['目录']", "window.shopScripts.push('收银')"] {
            controller.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        view = ShopWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = navigation
        view.uiDelegate = presenter
        let candidate = try installation.bind(to: view)
        do {
            try inventory.install(on: candidate)
        } catch {
            candidate.invalidate()
            throw error
        }
        controller.addScriptMessageHandler(
            ShopStatus(view: view, navigation: navigation, presenter: presenter), contentWorld: .page,
            name: "shopStatus")
        navigation.route(candidate)
        bridge = candidate
    }

    func disconnect() {
        guard let candidate = bridge else { return }
        // 只撤下桥接。页面继续使用两个宿主代理、shopStatus 和自己的脚本。
        bridge = nil
        navigation.unroute(candidate)
        inventory.uninstall()
        candidate.invalidate()
    }

    deinit {
        let view = view
        let bridge = bridge
        let presenter = presenter
        Task { @MainActor in
            bridge?.invalidate()
            presenter.dismiss()
            view.configuration.userContentController.removeScriptMessageHandler(
                forName: "shopStatus", contentWorld: .page)
        }
    }
}
