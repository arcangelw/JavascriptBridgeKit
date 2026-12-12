import JavascriptBridgeKit
import WebKit

@MainActor class NavigationForwarder: NSObject, WKNavigationDelegate {
    // 同一代理可以服务多个视图。用对象身份区分同 URL 的页面，两个弱映射都不延长页面寿命。
    private let routes = NSMapTable<WKWebView, WebBridge>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory)
    private let presentations = NSMapTable<WKWebView, DemoPageLoading>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory)

    func route(_ bridge: WebBridge) {
        routes.setObject(bridge, forKey: bridge.webView)
        if bridge.webView.navigationDelegate !== self {
            bridge.webView.navigationDelegate = self
        }
    }

    func unroute(_ bridge: WebBridge) {
        guard routes.object(forKey: bridge.webView) === bridge else { return }
        routes.removeObject(forKey: bridge.webView)
    }

    func observe(_ presentation: DemoPageLoading?, for view: WKWebView) {
        presentations.setObject(presentation, forKey: view)
    }

    private func forward(_ event: BridgeNavigationEvent, _ view: WKWebView) {
        // 商店解绑后仍会加载新页面，显示进度需要继续接收导航事件。
        presentations.object(forKey: view)?.receive(event, in: view)
        routes.object(forKey: view)?.handleNavigation(event, from: view)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        forward(.started(navigation), webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        forward(.committed(navigation), webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        forward(.finished(navigation), webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        forward(.failed(navigation), webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        forward(.failed(navigation), webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        forward(.processTerminated, webView)
    }
}
