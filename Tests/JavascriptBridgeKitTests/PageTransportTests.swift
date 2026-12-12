import WebKit
import XCTest

@testable import JavascriptBridgeKit

@MainActor final class PageTransportTests: XCTestCase {
    private let site = "https://shop.example"
    private let other = "https://account.example"

    @discardableResult
    private func load(_ bridge: WebBridge, origin: String? = nil, html: String = "<title>测试</title>") throws
        -> WKNavigation
    {
        let request = URLRequest(url: try XCTUnwrap(URL(string: origin ?? site)))
        return try XCTUnwrap(bridge.webView.loadSimulatedRequest(request, responseHTML: html))
    }

    private func wait(_ predicate: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line)
        async throws
    {
        let deadline = DispatchTime.now().uptimeNanoseconds + 15_000_000_000
        while !predicate() {
            guard DispatchTime.now().uptimeNanoseconds < deadline else {
                XCTFail("WebKit 回调未按期到达", file: file, line: line)
                throw BridgeError(.timedOut)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func expect(_ code: BridgeError.Code, _ operation: @MainActor () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("应返回 \(code)")
        } catch {
            XCTAssertEqual((error as? BridgeError)?.code, code)
        }
    }

    func testHeldHandshakeSurvivesReloadButNotProcessRetirement() async throws {
        var held: [@MainActor () -> Void] = []
        let bridge = try WebBridge(
            origins: [BridgeOrigin(site)], configuration: BridgeConfiguration(), duration: 30_000_000_000
        ) { view, body, arguments, frame, complete in
            view.callAsyncJavaScript(body, arguments: arguments, in: frame, in: .page) { result in
                if arguments["wire"] == nil {
                    held.append { complete(result) }
                } else {
                    complete(result)
                }
            }
        }
        defer { bridge.invalidate() }
        let first = try load(bridge)
        try await wait { held.count == 1 }
        let view = bridge.webView
        try load(bridge)
        try await wait { bridge.state == .failed(.busy) }
        bridge.handleNavigation(.started(first), from: view)
        bridge.handleNavigation(.committed(first), from: view)
        XCTAssertEqual(bridge.generation, 2)
        XCTAssertEqual(bridge.state, .failed(.busy))
        held.removeFirst()()
        XCTAssertEqual(bridge.state, .failed(.busy))
        try load(bridge)
        try await wait { held.count == 1 }
        bridge.handleNavigation(.processTerminated, from: view)
        XCTAssertEqual(bridge.state, .failed(.processTerminated))
        try load(bridge)
        try await wait { held.count == 2 }
        held.removeFirst()()
        XCTAssertEqual(bridge.state, .activating)
        try load(bridge)
        try await wait { bridge.state == .failed(.busy) }
        held.removeFirst()()
        try load(bridge)
        try await wait { held.count == 1 }
        held.removeFirst()()
        XCTAssertEqual(bridge.state, .ready)
    }

    func testPhysicalBusinessAndControlLimitsOutliveCancelledWaits() async throws {
        var held: [@MainActor () -> Void] = []
        var controls: [String] = []
        let bridge = try WebBridge(
            origins: [BridgeOrigin(site)], configuration: BridgeConfiguration(), duration: 30_000_000_000
        ) { view, body, arguments, frame, complete in
            guard let wire = arguments["wire"] as? String, let message = try? Wire.parse(wire) else {
                view.callAsyncJavaScript(body, arguments: arguments, in: frame, in: .page, completionHandler: complete)
                return
            }
            XCTAssertNotNil(frame)
            if let kind = message["kind"]?.text, ["cancel", "retire"].contains(kind) {
                controls.append(kind)
                return
            }
            switch message["name"]?.text {
            case "web.hold": held.append { complete(.success(NSNull())) }
            case "web.gone": complete(.success(NSNull()))
            case "web.failure": complete(.failure(URLError(.networkConnectionLost)))
            case "web.rejected": complete(.success(Wire.failure(.navigationChanged)))
            default: complete(.success(#"{"v":1,"ok":true,"value":null}"#))
            }
        }
        defer { bridge.invalidate() }
        try load(bridge)
        try await wait { bridge.state == .ready }
        let calls = (0..<32).map { _ in
            Task { try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) }
        }
        try await wait { held.count == 32 }
        for call in calls { call.cancel() }
        for call in calls { await expect(.cancelled) { _ = try await call.value } }
        XCTAssertEqual(controls, ["cancel"])
        let generation = bridge.generation
        try load(bridge)
        try await wait { bridge.generation > generation && bridge.state == .ready }
        await expect(.busy) { try await bridge.emit("app.notice", true) }
        held.removeFirst()()
        try await bridge.emit("app.notice", true)
        await expect(.transportError) { _ = try await bridge.call("web.failure", true, as: Bool.self) }
        await expect(.navigationChanged) { _ = try await bridge.call("web.rejected", true, as: Bool.self) }
        XCTAssertEqual(bridge.state, .ready)
        await expect(.navigationChanged) { _ = try await bridge.call("web.gone", true, as: Bool.self) }
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
        await expect(.notReady) { try await bridge.emit("app.notice", true) }
        XCTAssertEqual(controls, ["cancel"])
        for complete in held { complete() }
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
    }

    func testChildFrameIsRejectedAndAllowedOriginChangeRetiresBinding() async throws {
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(site), BridgeOrigin(other)])
        let view = bridge.webView
        defer { bridge.invalidate() }
        var entries = 0
        try bridge.register("native.read", input: Bool.self, output: Bool.self) { value in
            entries += 1
            return value
        }
        let html = """
            <script>
            window.child = new Promise(resolve => addEventListener('message', event => resolve(event.data)));
            JavascriptBridge.register('web.child', () => child);
            JavascriptBridge.register('web.read', () => JavascriptBridge.call('native.read', true));
            </script>
            <iframe srcdoc="<script>
            webkit.messageHandlers['\(bridge.channelName)'].postMessage('{}')
              .then(raw => parent.postMessage(JSON.parse(raw).error.code, '*'))
            </script>"></iframe>
            """
        try load(bridge, html: html)
        try await wait { bridge.state == .ready }
        let child = try await bridge.call("web.child", BridgeNull(), as: String.self)
        XCTAssertEqual(child, "forbiddenFrame")
        XCTAssertEqual(bridge.state, .ready)
        XCTAssertEqual(entries, 0)
        let delegate = view.navigationDelegate
        view.navigationDelegate = nil
        try load(bridge, origin: other)
        try await wait { !view.isLoading && view.url?.host == "account.example" }
        await expect(.navigationChanged) { try await bridge.emit("app.notice", true) }
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
        XCTAssertEqual(entries, 0)
        view.navigationDelegate = delegate
        try load(bridge, origin: other, html: html)
        try await wait { bridge.state == .ready }
        let value = try await bridge.call("web.read", BridgeNull(), as: Bool.self)
        XCTAssertTrue(value)
        XCTAssertEqual(entries, 1)
    }

    func testDeniedDocumentDirectMessageCannotEnterBusinessAndNextPageRecovers() async throws {
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(site)])
        defer { bridge.invalidate() }
        var entries = 0
        try bridge.register("native.count", input: BridgeNull.self, output: Int.self) { _ in
            entries += 1
            return entries
        }
        let html = """
            <script>
            JavascriptBridge.register('web.packet', () => JSON.stringify({
              v: 1, kind: 'call', id: '\(Syntax.id())', name: 'native.count', payload: null,
              session: JavascriptBridge._sessionID, document: JavascriptBridge._documentID
            }));
            JavascriptBridge.register('web.count', () => JavascriptBridge.call('native.count', null));
            </script>
            """
        try load(bridge, html: html)
        try await wait { bridge.state == .ready }
        let packet = try await bridge.call("web.packet", BridgeNull(), as: String.self)
        try load(bridge, origin: "https://denied.example")
        try await wait { bridge.state == .failed(.forbiddenOrigin) && !bridge.webView.isLoading }
        // 拒绝页没有握手，直接调用宿主通道才能证明原生授权发生在业务和报文分派之前。
        let wire: String = try await withCheckedThrowingContinuation { continuation in
            bridge.webView.callAsyncJavaScript(
                "return await webkit.messageHandlers[channel].postMessage(packet)",
                arguments: ["channel": bridge.channelName, "packet": packet], in: nil, in: .page
            ) { result in
                continuation.resume(with: result.map { $0 as? String ?? "" })
            }
        }
        XCTAssertEqual(try Wire.parse(wire)["retired"], .bool(true))
        XCTAssertThrowsError(try Wire.result(wire)) { XCTAssertEqual(($0 as? BridgeError)?.code, .forbiddenOrigin) }
        XCTAssertEqual(entries, 0)
        try load(bridge, html: html)
        try await wait { bridge.state == .ready }
        let count = try await bridge.call("web.count", BridgeNull(), as: Int.self)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(entries, 1)
    }
}
