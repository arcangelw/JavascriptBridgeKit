import WebKit
import XCTest

@testable import BridgeDemo
@testable import JavascriptBridgeKit

extension BrowserTests {
    @MainActor private final class StockRead {
        var pending: CheckedContinuation<Int, Never>?
        var shouldHold = false

        func value() async -> Int {
            guard shouldHold else { return 7 }
            return await withCheckedContinuation { pending = $0 }
        }

        func release() {
            let continuation = pending
            pending = nil
            continuation?.resume(returning: 7)
        }
    }

    func testInventoryPreservesNewerEventAndRejectsMalformedSnapshots() async throws {
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(allowed)])
        let source = StockRead()
        defer {
            source.release()
            bridge.invalidate()
        }
        try bridge.register("native.identity", input: BridgeNull.self, output: String.self) { _ in "测试" }
        try bridge.register("inventory.read", input: InventoryQuery.self, output: InventoryResponse.self) { query in
            XCTAssertEqual(query.sku, "A1")
            return InventoryResponse(quantity: await source.value())
        }
        let file = try XCTUnwrap(Bundle.main.url(forResource: "index", withExtension: "html"))
        load(bridge, "/index?scene=inventory", html: try String(contentsOf: file, encoding: .utf8))
        try await wait { bridge.state == .ready }
        let view = bridge.webView
        let initial = try await js(
            view,
            """
            const quantity = document.querySelector('#quantity')
            for (let attempt = 0; attempt < 100 && !quantity.dataset.value; attempt++)
              await new Promise(resolve => setTimeout(resolve, 15))
            return quantity.textContent
            """)
        XCTAssertEqual(initial, "A1 库存 7")

        source.shouldHold = true
        try await js(view, "window.pendingStock = document.querySelector('#read').onclick()")
        try await wait { source.pending != nil }
        try await bridge.emit("inventory.changed", InventoryResponse(quantity: 8))
        source.release()
        let afterLateRead = try await js(
            view, "await window.pendingStock; return document.querySelector('#quantity').textContent")
        XCTAssertEqual(afterLateRead, "A1 库存 8")

        try await bridge.emit("inventory.changed", ["quantity": "9"])
        let rejected = try await js(
            view,
            """
            return document.querySelector('#quantity').dataset.value + ':' +
              document.querySelector('#stock-status').textContent
            """)
        XCTAssertTrue(rejected.hasPrefix("8:库存响应字段无效"), rejected)

        try await js(view, "window.pendingStock = document.querySelector('#read').onclick()")
        try await wait { source.pending != nil }
        bridge.unregister("inventory.read")
        try await bridge.emit("inventory.availability", false)
        source.release()
        let afterRemoval = try await js(
            view,
            """
            await window.pendingStock
            await document.querySelector('#read').onclick()
            return document.querySelector('#quantity').dataset.value + ':' +
              document.querySelector('#stock-status').textContent
            """)
        XCTAssertEqual(afterRemoval, "8:methodNotFound")
    }

    func testUnobservedInventoryWriteRequiresAReadBeforeAnotherWrite() async throws {
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(allowed)])
        let module = InventoryModule()
        let scene = InventoryScene(module)
        var history: [String] = []
        scene.log = { history.append($0) }
        try module.install(on: bridge)
        defer {
            scene.cancel()
            bridge.invalidate()
        }
        load(bridge, html: "<output id='quantity' data-value='7'>7</output>")
        try await wait { bridge.state == .ready }
        scene.perform(.stock, on: bridge)
        try await wait { history.contains { $0.contains("网页未同步") } }
        XCTAssertEqual(module.quantity, 8)
        scene.perform(.stock, on: bridge)
        try await wait { history.filter { $0.contains("网页未同步") }.count == 2 }
        XCTAssertEqual(module.quantity, 8)

        let displayed = try await js(
            bridge.webView,
            """
            const stock = await JavascriptBridge.call('inventory.read', {sku: 'A1'})
            const output = document.querySelector('#quantity')
            output.dataset.value = output.textContent = String(stock.quantity)
            return output.textContent
            """)
        XCTAssertEqual(displayed, "8")
        XCTAssertEqual(module.quantity, 8)
    }

    func testOfflinePagesApplyTheirOwnColorsWithoutAnSDK() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        for page in ["index", "shop", "denied"] {
            let file = try XCTUnwrap(Bundle.main.url(forResource: page, withExtension: "html"))
            let html = try String(contentsOf: file, encoding: .utf8)
            let url = try XCTUnwrap(URL(string: "\(allowed)/\(page)"))
            view.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
            try await wait { view.url == url && !view.isLoading }
            let result = try await js(
                view,
                """
                const canvas = getComputedStyle(document.documentElement)
                const status = document.body.textContent.includes('此页面需要 App')
                const enabled = document.querySelector('button:enabled')
                const dark = matchMedia('(prefers-color-scheme:dark)').matches
                const more = matchMedia('(prefers-contrast:more)').matches
                const colors = more ? ['#f3fff9','#0c2321'] : ['#e1f0eb','#1c3737']
                const tone = canvas.getPropertyValue('--canvas').trim()
                const fits = document.documentElement.scrollWidth <= window.innerWidth
                return [tone === colors[Number(dark)], fits, !enabled, status, typeof window.JavascriptBridge].join('|')
                """)
            XCTAssertEqual(result, "true|true|true|true|undefined", page)
        }
    }
}
