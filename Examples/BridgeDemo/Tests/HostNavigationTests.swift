import JavascriptBridgeKit
import WebKit
import XCTest

@MainActor private final class HostNavigation: BridgeNavigationDelegate {
    private(set) var events: [String] = []
    override func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        super.webView(webView, didStartProvisionalNavigation: navigation)
        events.append("start")
    }
    override func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        super.webView(webView, didCommit: navigation)
        events.append("commit")
    }
    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(webView, didFinish: navigation)
        events.append("finish")
    }
    override func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        super.webView(webView, didFail: navigation, withError: error)
        events.append("fail")
    }
    override func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        super.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
        events.append("provisionalFail")
    }
    override func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        super.webViewWebContentProcessDidTerminate(webView)
        events.append("terminated")
    }
}

extension BrowserTests {
    func testHostNavigationHandoffAndLateFailure() async throws {
        let config = WKWebViewConfiguration()
        let handle = try WebBridge.prepare(in: config.userContentController, allowedOrigins: [BridgeOrigin(allowed)])
        let original = HostNavigation()
        let replacement = HostNavigation()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = original
        let bridge = try handle.bind(to: view)
        original.track(bridge, for: view)
        defer { bridge.invalidate() }
        let old = try XCTUnwrap(load(bridge))
        try await wait { bridge.state == .ready && original.events.contains("finish") }
        replacement.track(bridge, for: view)
        view.navigationDelegate = replacement
        let current = try XCTUnwrap(load(bridge, "/second"))
        try await wait { bridge.generation == 2 && bridge.state == .ready && replacement.events.contains("finish") }
        replacement.webView(view, didFailProvisionalNavigation: old, withError: URLError(.cancelled))
        XCTAssertEqual(bridge.state, .ready)
        replacement.webView(view, didFail: current, withError: URLError(.networkConnectionLost))
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
        replacement.webViewWebContentProcessDidTerminate(view)
        XCTAssertEqual(bridge.state, .failed(.processTerminated))
        XCTAssertEqual(replacement.events, ["start", "commit", "finish", "provisionalFail", "fail", "terminated"])
        XCTAssertEqual(original.events, ["start", "commit", "finish"])
    }
}
