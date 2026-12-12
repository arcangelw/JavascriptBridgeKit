import WebKit

/// 在 MainActor 按视图弱路由六处生命周期事件，页面须强持有代理与 bridge。
///
/// 将代理赋给 `webView.navigationDelegate` 并调用 ``track(_:for:)``。覆写回调时先调用 `super`，
/// 由基类完成转发。已有独立代理的宿主也可直接调用 ``WebBridge/handleNavigation(_:from:)``。
@MainActor open class BridgeNavigationDelegate: NSObject, WKNavigationDelegate {
    private let routes = NSMapTable<WKWebView, WebBridge>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory)

    /// 为已绑定视图记录桥接实例。此操作仅更新弱映射，不会设置视图的导航代理。
    /// - Parameters:
    ///   - bridge: 由页面强持有的有效实例。
    ///   - view: 绑定时使用的视图，错配时忽略。
    public func track(_ bridge: WebBridge, for view: WKWebView) {
        guard bridge.webView === view else { return }
        routes.setObject(bridge, forKey: view)
    }

    /// 同步转发开始导航，子类覆盖时先调用 super。
    /// - Parameters:
    ///   - webView: 回调来源。
    ///   - navigation: WebKit 的原始导航。
    open func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        routes.object(forKey: webView)?.handleNavigation(.started(navigation), from: webView)
    }

    /// 同步转发主文档提交，子类覆盖时先调用 super。
    /// - Parameters:
    ///   - webView: 回调来源。
    ///   - navigation: 已提交的导航。
    open func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        routes.object(forKey: webView)?.handleNavigation(.committed(navigation), from: webView)
    }

    /// 同步转发完成事件，子类覆盖时先调用 super。
    /// - Parameters:
    ///   - webView: 回调来源。
    ///   - navigation: 已完成的导航。
    open func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        routes.object(forKey: webView)?.handleNavigation(.finished(navigation), from: webView)
    }

    /// 同步转发提交前失败，子类覆盖时先调用 super。
    /// - Parameters:
    ///   - webView: 回调来源。
    ///   - navigation: 失败导航。
    ///   - error: WebKit 报告的错误。
    open func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        routes.object(forKey: webView)?.handleNavigation(.failed(navigation), from: webView)
    }

    /// 同步转发提交后的失败，子类覆盖时先调用 super。
    /// - Parameters:
    ///   - webView: 回调来源。
    ///   - navigation: 失败导航。
    ///   - error: WebKit 报告的错误。
    open func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        routes.object(forKey: webView)?.handleNavigation(.failed(navigation), from: webView)
    }

    /// 转发内容进程终止，子类覆盖时先调用 super。
    /// - Parameter webView: 发生终止的视图。
    open func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        routes.object(forKey: webView)?.handleNavigation(.processTerminated, from: webView)
    }
}
