import JavascriptBridgeKit
import WebKit
import XCTest

@MainActor final class BridgeRegistrationTests: XCTestCase {
    private let site = "https://inventory.example"

    private final class BindingView: WKWebView {
        var onCheck: ((WKWebView) -> Void)?

        override var isLoading: Bool {
            let check = onCheck
            onCheck = nil
            check?(self)
            return super.isLoading
        }
    }

    private final class RemovingController: WKUserContentController {
        var onRemove: (() -> Void)?
        private(set) var removals = 0

        override func removeScriptMessageHandler(forName name: String, contentWorld: WKContentWorld) {
            removals += 1
            let remove = onRemove
            onRemove = nil
            remove?()
            super.removeScriptMessageHandler(forName: name, contentWorld: contentWorld)
        }
    }

    func testCancelDuringViewCheckPreventsBinding() throws {
        let configuration = WKWebViewConfiguration()
        let controller = RemovingController()
        configuration.userContentController = controller
        let installation = try WebBridge.prepare(in: controller, allowedOrigins: [BridgeOrigin(site)])
        let view = BindingView(frame: .zero, configuration: configuration)
        view.onCheck = { _ in installation.cancel() }
        XCTAssertThrowsError(try installation.bind(to: view)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
        XCTAssertEqual(controller.removals, 1)
        XCTAssertThrowsError(try installation.bind(to: view)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
    }

    func testBindingDuringViewCheckKeepsOnlyTheInnerBridge() async throws {
        let configuration = WKWebViewConfiguration()
        let installation = try WebBridge.prepare(
            in: configuration.userContentController, allowedOrigins: [BridgeOrigin(site)])
        let view = BindingView(frame: .zero, configuration: configuration)
        XCTAssertThrowsError(try installation.bind(to: WKWebView())) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
        var nested: Result<WebBridge, Error>?
        view.onCheck = { checked in nested = Result { try installation.bind(to: checked) } }
        XCTAssertThrowsError(try installation.bind(to: view)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
        let bridge = try XCTUnwrap(nested).get()
        let delegate = BridgeNavigationDelegate()
        defer {
            bridge.invalidate()
            withExtendedLifetime(delegate) {}
        }
        installation.cancel()
        XCTAssertThrowsError(try installation.bind(to: view)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
        view.navigationDelegate = delegate
        delegate.track(bridge, for: view)
        try bridge.register("native.echo", input: Int.self, output: Int.self) { $0 }
        let html = """
            <script>JavascriptBridge.register('web.echo', value => JavascriptBridge.call('native.echo', value));</script>
            """
        view.loadSimulatedRequest(URLRequest(url: try XCTUnwrap(URL(string: site))), responseHTML: html)
        let deadline = DispatchTime.now().uptimeNanoseconds + 15_000_000_000
        while bridge.state != .ready {
            guard DispatchTime.now().uptimeNanoseconds < deadline else {
                return XCTFail("内层绑定未完成握手，当前状态为 \(bridge.state)")
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let echo = try await bridge.call("web.echo", 7, as: Int.self)
        XCTAssertEqual(echo, 7)
    }

    func testBindingDuringChannelRemovalIsRejected() throws {
        let configuration = WKWebViewConfiguration()
        let controller = RemovingController()
        configuration.userContentController = controller
        let installation = try WebBridge.prepare(in: controller, allowedOrigins: [BridgeOrigin(site)])
        let view = WKWebView(frame: .zero, configuration: configuration)
        var nested: Result<WebBridge, Error>?
        controller.onRemove = { nested = Result { try installation.bind(to: view) } }
        installation.cancel()
        installation.cancel()
        XCTAssertEqual(controller.removals, 1)
        let result = try XCTUnwrap(nested)
        XCTAssertThrowsError(try result.get()) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
        XCTAssertThrowsError(try installation.bind(to: view)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
    }

    func testBatchFailuresLeaveNoPartialRegistration() throws {
        enum ConstructionError: Error { case aborted }
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(site)])
        defer { bridge.invalidate() }
        let first = "inventory.read"
        let second = "inventory.sample"

        func checkVacant() throws {
            try bridge.register(first, input: Bool.self, output: Bool.self) { $0 }
            bridge.unregister(first)
        }

        XCTAssertThrowsError(
            try bridge.install { batch in
                try batch.register(first, input: Bool.self, output: Bool.self) { $0 }
                try batch.register(first, input: Int.self, output: Int.self) { $0 }
            }
        ) { XCTAssertEqual(($0 as? BridgeError)?.code, .duplicateMethod) }
        try checkVacant()
        XCTAssertThrowsError(
            try bridge.install { batch in
                try batch.register(first, input: Bool.self, output: Bool.self) { $0 }
                try batch.register("bridge.reserved", input: Bool.self, output: Bool.self) { $0 }
            }
        ) { XCTAssertEqual(($0 as? BridgeError)?.code, .invalidName) }
        try checkVacant()
        XCTAssertThrowsError(
            try bridge.install { batch in
                try batch.register(first, input: Bool.self, output: Bool.self) { $0 }
                throw ConstructionError.aborted
            }
        ) { XCTAssertTrue($0 is ConstructionError) }
        try checkVacant()

        for reentrant in [false, true] {
            if !reentrant { try bridge.register(second, input: Int.self, output: Int.self) { $0 } }
            XCTAssertThrowsError(
                try bridge.install { batch in
                    try batch.register(first, input: Bool.self, output: Bool.self) { $0 }
                    try batch.register(second, input: Bool.self, output: Bool.self) { $0 }
                    if reentrant { try bridge.register(second, input: Int.self, output: Int.self) { $0 } }
                }
            ) { XCTAssertEqual(($0 as? BridgeError)?.code, .duplicateMethod) }
            try checkVacant()
            XCTAssertThrowsError(try bridge.register(second, input: Int.self, output: Int.self) { $0 }) {
                XCTAssertEqual(($0 as? BridgeError)?.code, .duplicateMethod)
            }
            bridge.unregister(second)
        }
    }

    func testClosingDuringBuildDiscardsBatchAndRejectsLaterBuilds() throws {
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(site)])
        let handle = try bridge.install { batch in
            try batch.register("inventory.sample", input: Bool.self, output: Bool.self) { $0 }
        }
        XCTAssertThrowsError(
            try bridge.install { batch in
                try batch.register("inventory.read", input: Bool.self, output: Bool.self) { $0 }
                bridge.invalidate()
            }
        ) { XCTAssertEqual(($0 as? BridgeError)?.code, .invalidated) }
        XCTAssertThrowsError(try bridge.install { _ in XCTFail("关闭后不应再执行构造闭包") }) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidated)
        }
        handle.uninstall()
        handle.uninstall()
        XCTAssertEqual(bridge.state, .invalidated)
    }

    func testHandleIsWeakAndUninstallIsExplicit() throws {
        var bridge: WebBridge? = try WebBridge(allowedOrigins: [BridgeOrigin(site)])
        let released = { [weak bridge] in bridge == nil }
        let handle = try bridge?.install { batch in
            try batch.register("inventory.sample", input: Bool.self, output: Bool.self) { $0 }
        }
        _ = try bridge?.install { batch in
            try batch.register("inventory.read", input: Bool.self, output: Bool.self) { $0 }
        }
        XCTAssertThrowsError(try bridge?.register("inventory.read", input: Bool.self, output: Bool.self) { $0 }) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .duplicateMethod)
        }
        bridge = nil
        XCTAssertTrue(released())
        handle?.uninstall()
    }

    func testHostViewReusesNameWhileOldHandlerFinishes() async throws {
        struct Query: Codable, Sendable { let sku: String }
        struct Stock: Codable, Sendable { let quantity: Int }
        let configuration = WKWebViewConfiguration()
        let installation = try WebBridge.prepare(
            in: configuration.userContentController, allowedOrigins: [BridgeOrigin(site)])
        let view = WKWebView(frame: .zero, configuration: configuration)
        let delegate = BridgeNavigationDelegate()
        view.navigationDelegate = delegate
        let bridge = try installation.bind(to: view)
        delegate.track(bridge, for: view)
        var held: CheckedContinuation<Void, Never>?
        defer {
            held?.resume()
            bridge.invalidate()
            withExtendedLifetime(delegate) {}
        }
        var quantity = 7
        let original = try bridge.install { batch in
            try batch.register("inventory.read", input: Query.self, output: Stock.self) { query in
                XCTAssertEqual(query.sku, "A1")
                let snapshot = Stock(quantity: quantity)
                await withCheckedContinuation { held = $0 }
                return snapshot
            }
            try batch.register("inventory.sample", input: Query.self, output: String.self) { $0.sku }
        }
        let html = """
            <script>
            window.read = name => JavascriptBridge.call(name, {sku: 'A1'})
              .then(value => String(value.quantity ?? value), error => error.code);
            window.old = JavascriptBridge.ready().then(() => read('inventory.read'));
            JavascriptBridge.register('web.read', read);
            JavascriptBridge.register('web.old', () => window.old);
            </script>
            """
        view.loadSimulatedRequest(URLRequest(url: try XCTUnwrap(URL(string: site))), responseHTML: html)
        let deadline = DispatchTime.now().uptimeNanoseconds + 15_000_000_000
        while held == nil || bridge.state != .ready {
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                XCTFail("未完成主文档握手和第一次库存读取，当前状态为 \(bridge.state)")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        func installReader() throws -> BridgeRegistration {
            try bridge.install { batch in
                try batch.register("inventory.read", input: Query.self, output: Stock.self) { _ in
                    Stock(quantity: quantity)
                }
            }
        }
        bridge.unregister("inventory.read")
        quantity += 1
        let replacement = try installReader()
        original.uninstall()
        original.uninstall()
        let current = try await bridge.call("web.read", "inventory.read", as: String.self)
        let removed = try await bridge.call("web.read", "inventory.sample", as: String.self)
        XCTAssertEqual(current, "8")
        XCTAssertEqual(removed, "methodNotFound")
        held?.resume()
        held = nil
        let old = try await bridge.call("web.old", BridgeNull(), as: String.self)
        XCTAssertEqual(old, "7")
        replacement.uninstall()
        let missing = try await bridge.call("web.read", "inventory.read", as: String.self)
        XCTAssertEqual(missing, "methodNotFound")
        let restored = try installReader()
        replacement.uninstall()
        let value = try await bridge.call("web.read", "inventory.read", as: String.self)
        XCTAssertEqual(value, "8")
        restored.uninstall()
        bridge.invalidate()
        XCTAssertTrue(view.navigationDelegate === delegate)
    }
}
