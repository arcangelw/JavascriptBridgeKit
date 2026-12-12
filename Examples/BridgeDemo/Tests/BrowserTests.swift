import WebKit
import XCTest

@testable import BridgeDemo
@testable import JavascriptBridgeKit

final class WeakOwner<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value?) { self.value = value }
}

@MainActor final class HostChannel: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) { ("host", nil) }
}

@MainActor final class FixtureNavigation: NavigationForwarder {
    let anchor: SecCertificate
    private(set) var challenges: [Int] = []
    private(set) var completions: [Int] = []

    init(anchor: SecCertificate) { self.anchor = anchor }

    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        let index = challenges.count
        challenges.append(space.port)
        var credential: URLCredential?
        defer {
            completions.append(index)
            completionHandler(credential == nil ? .cancelAuthenticationChallenge : .useCredential, credential)
        }
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            ["localhost", "127.0.0.1"].contains(space.host), let trust = space.serverTrust,
            SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
            SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
        else { return }
        var diagnostic: CFError?
        guard SecTrustEvaluateWithError(trust, &diagnostic) else {
            XCTFail("回环证书校验失败 \(String(describing: diagnostic))")
            return
        }
        credential = URLCredential(trust: trust)
    }
}

@MainActor final class BrowserTests: XCTestCase {
    @MainActor final class ResponseFixture {
        var units: [Int] = []
    }

    let allowed = "https://bridge-demo.invalid"

    func wait(_ predicate: @MainActor () -> Bool, seconds: Int = 5, file: StaticString = #filePath, line: UInt = #line)
        async throws
    {
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(seconds) * 1_000_000_000
        while !predicate() {
            if DispatchTime.now().uptimeNanoseconds >= end {
                XCTFail("条件未在 \(seconds) 秒内满足", file: file, line: line)
                throw BridgeError(.timedOut)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
    @discardableResult func js(
        _ view: WKWebView, _ body: String,
        _ arguments: [String: Any] = [:]
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            view.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                continuation.resume(with: result.map { $0 as? String ?? "" })
            }
        }
    }
    @discardableResult func load(
        _ bridge: WebBridge, _ path: String = "/a", origin: String? = nil,
        html: String = "<html><title>离线</title></html>"
    ) -> WKNavigation? {
        bridge.webView.loadSimulatedRequest(
            URLRequest(url: URL(string: (origin ?? allowed) + path)!), responseHTML: html)
    }
    func demo() async throws -> DemoSession {
        let model = try DemoSession("测试")
        try await wait { model.bridge.state == .ready }
        return model
    }
    func expectCode(_ code: BridgeError.Code, _ body: @MainActor () async throws -> Void) async {
        do {
            try await body()
            XCTFail("期望 \(code)")
        } catch { XCTAssertEqual((error as? BridgeError)?.code, code) }
    }
}
