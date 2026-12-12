import WebKit
import XCTest

@testable import BridgeDemo
@testable import JavascriptBridgeKit

extension BrowserTests {
    func testDeniedOriginsAndChildFrame() async throws {
        let bridge = try makeEchoBridge()
        defer { bridge.invalidate() }
        var calls = 0
        try bridge.register("native.count", input: BridgeNull.self, output: BridgeNull.self) {
            calls += 1
            return $0
        }
        let html = """
            <script>addEventListener("message",e=>window.childResult=e.data)</script>
            <iframe srcdoc="<script>webkit.messageHandlers['\(bridge.channelName)'].postMessage('{}').then(w=>parent.postMessage(JSON.parse(w).error.code,'*'))</script>"></iframe>
            """
        load(bridge, html: html)
        try await wait { bridge.state == .ready }
        let child = try await js(
            bridge.webView,
            """
            for(let n=0;n<100 && !window.childResult;n++) await new Promise(r=>setTimeout(r,10));return window.childResult
            """)
        XCTAssertEqual(child, "forbiddenFrame")
        for origin in [
            "https://bridge-demo.invalid.other.invalid", "https://bridge-demo.invalid:444",
            "http://bridge-demo.invalid",
        ] {
            let before = bridge.generation
            load(bridge, origin: origin, html: "<script>window.deliveries=0</script>")
            try await wait { bridge.generation > before && bridge.state == .failed(.forbiddenOrigin) }
            let denied = try await js(
                bridge.webView,
                "return JSON.parse(await webkit.messageHandlers[\"\(bridge.channelName)\"].postMessage('{}')).error.code"
            )
            XCTAssertEqual(denied, "forbiddenOrigin")
            await expectCode(.notReady) { try await bridge.emit("app.notice", true) }
        }
        XCTAssertEqual(calls, 0)
        let generation = bridge.generation
        load(bridge, "/recovered")
        try await wait { bridge.generation > generation && bridge.state == .ready }
        try await js(bridge.webView, "await JavascriptBridge.call('native.count', null)")
        XCTAssertEqual(calls, 1)
    }

    func testChangedPageOriginRetiresSessionDuringAuthorization() async throws {
        for inbound in [false, true] {
            let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(allowed), BridgeOrigin("https://other.invalid")])
            let view = bridge.webView
            defer { bridge.invalidate() }
            load(bridge)
            try await wait { bridge.state == .ready }
            view.navigationDelegate = nil
            load(bridge, origin: "https://other.invalid")
            try await wait { !view.isLoading && view.url?.host == "other.invalid" }
            XCTAssertEqual(bridge.state, .ready)
            if inbound {
                let code = try await js(
                    view,
                    """
                    return JSON.parse(await webkit.messageHandlers[\"\(bridge.channelName)\"].postMessage('{}')).error.code
                    """)
                XCTAssertEqual(code, "forbiddenOrigin")
            } else {
                await expectCode(.navigationChanged) { try await bridge.emit("app.notice", true) }
            }
            XCTAssertEqual(bridge.state, .failed(.navigationChanged))
            await expectCode(.notReady) { try await bridge.emit("app.notice", true) }
        }
    }

    func testControlledHTTPSRedirects() async throws {
        struct Fixture: Decodable {
            let port: Int
            let afterPort: Int
            let anchor: Data
        }
        let path = try XCTUnwrap(
            ProcessInfo.processInfo.environment["BRIDGE_TEST_HTTPS_FIXTURE_PATH"],
            "用 Scripts/verify-ios.sh 启动回环 HTTPS fixture")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let origin = "https://localhost:\(fixture.port)"
        let delegate = FixtureNavigation(
            anchor: try XCTUnwrap(SecCertificateCreateWithData(nil, fixture.anchor as CFData)))
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let installation = try WebBridge.prepare(
            in: configuration.userContentController, allowedOrigins: [BridgeOrigin(origin)])
        defer { installation.cancel() }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = delegate
        let bridge = try installation.bind(to: view)
        defer { bridge.invalidate() }
        delegate.route(bridge)
        defer { withExtendedLifetime(delegate) {} }
        bridge.webView.load(URLRequest(url: URL(string: origin + "/to-allowed")!))
        try await wait { bridge.state == .ready }
        let count = try await bridge.call("web.check", BridgeNull(), as: Int.self)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(bridge.webView.url?.path, "/page")
        bridge.webView.load(URLRequest(url: URL(string: origin + "/to-denied")!))
        try await wait { bridge.state == .failed(.forbiddenOrigin) }
        XCTAssertEqual(bridge.webView.url?.host, "127.0.0.1")
        let denied = try await js(
            bridge.webView,
            """
            for(let n=0;n<100 && !window.probe;n++) await new Promise(r=>setTimeout(r,10));
            return (await window.probe(channel))+':'+window.deliveries
            """, ["channel": bridge.channelName])
        XCTAssertEqual(denied, "forbiddenOrigin:0")
        XCTAssertTrue(delegate.challenges.contains(fixture.port))
        XCTAssertEqual(delegate.completions, Array(delegate.challenges.indices))

        bridge.invalidate()
        XCTAssertTrue(view.navigationDelegate === delegate)
        let finished = delegate.challenges.count
        let fresh = try XCTUnwrap(URL(string: "https://localhost:\(fixture.afterPort)/after"))
        view.load(URLRequest(url: fresh))
        try await wait { view.url == fresh && !view.isLoading && delegate.challenges.count > finished }
        XCTAssertTrue(delegate.challenges.dropFirst(finished).contains(fixture.afterPort))
        XCTAssertEqual(delegate.completions, Array(delegate.challenges.indices))
        let page = try await js(view, "return document.title + ':' + typeof window.JavascriptBridge")
        XCTAssertEqual(page, "HTTPS fixture:undefined")
    }

    func testDeliveryTemplatesAcrossSameOriginAndBlobDocuments() async throws {
        var activation = ""
        var delivery = ""
        var delayed: [() -> Void] = []
        var staleResults: [String] = []
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 10_000_000_000
        ) { view, body, args, frame, done in
            if args["wire"] == nil {
                activation = body
                view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
            } else {
                delivery = body
                delayed.append {
                    view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page) { result in
                        switch result {
                        case .success(let value): staleResults.append(value is NSNull ? "closed" : "delivered")
                        case .failure: staleResults.append("closed")
                        }
                        done(result)
                    }
                }
            }
        }
        let view = bridge.webView
        defer { bridge.invalidate() }
        let html = "<script>window.calls=0;JavascriptBridge.register('web.count',()=>++calls)</script>"
        load(bridge, html: html)
        try await wait { bridge.state == .ready }
        let before = bridge.generation
        let task = Task { try await bridge.call("web.count", false, as: Int.self) }
        try await wait { delayed.count == 1 }
        load(bridge, "/b", html: html)
        await expectCode(.navigationChanged) { _ = try await task.value }
        try await wait { bridge.state == .ready && bridge.generation > before }
        XCTAssertEqual(delayed.count, 2)
        for deliver in delayed { deliver() }
        try await wait { staleResults.count == 2 }
        XCTAssertEqual(staleResults, ["closed", "closed"])
        let count = try await js(view, "await JavascriptBridge.ready();return String(calls)")
        XCTAssertEqual(count, "0")
        try await js(
            view,
            "setTimeout(()=>location.assign(URL.createObjectURL(new Blob(['<title>blob</title>'],{type:'text/html'}))),0)"
        )
        try await wait { bridge.state == .failed(.forbiddenOrigin) }
        let origin = try await js(view, "return location.protocol+'|'+location.origin")
        XCTAssertEqual(origin, "blob:|" + allowed)
        let document = try await js(view, "return JavascriptBridge._documentID")
        let activated = try await js(
            view, activation, ["expectedOrigin": allowed, "generation": 42, "session": Syntax.id()])
        let delivered = try await js(
            view, delivery,
            [
                "expectedOrigin": allowed, "documentID": document,
                "session": NSNull(), "wire": "{}",
            ])
        XCTAssertEqual(activated, "")
        XCTAssertEqual(delivered, "")
    }

    func testPublicNumericArrayDecodingAndWireBudget() async throws {
        let bridge = try makeEchoBridge()
        var calls = 0
        try bridge.register("native.count", input: [Double].self, output: Int.self) { values in
            calls += 1
            return values.count
        }
        defer { bridge.invalidate() }
        load(
            bridge,
            html: """
                <script>window.values=small=>small?Array(11500).fill(1e-7):Array(4000).fill(1e15);
                JavascriptBridge.register("web.array",small=>values(small));
                JavascriptBridge.register("web.large",()=>Array(15000).fill(1e-7));</script>
                """)
        try await wait { bridge.state == .ready }
        for small in [true, false] {
            let expected = small ? 11_500 : 4_000
            let inbound = try await js(
                bridge.webView, "return String(await JavascriptBridge.call('native.count',values(small)))",
                ["small": small])
            XCTAssertEqual(inbound, String(expected))
            let numbers = try await bridge.call("web.array", small, as: [Double].self)
            XCTAssertEqual(numbers, Array(repeating: small ? 1e-7 : 1e15, count: expected))
        }
        let oversized = try await js(
            bridge.webView,
            """
            return JavascriptBridge.call('native.count',Array(15000).fill(1e-7)).then(()=>"success",e=>e.code)
            """)
        XCTAssertEqual(oversized, "payloadTooLarge")
        await expectCode(.payloadTooLarge) { _ = try await bridge.call("web.large", true, as: [Double].self) }
        XCTAssertEqual(calls, 2)
    }

    func testLiteralUTF16AtMessageAndCompletionBoundaries() async throws {
        var runs = 0
        let response = ResponseFixture()
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 10_000_000_000
        ) { view, body, args, frame, done in
            if let wire = args["wire"] as? String, (try? Wire.parse(wire)["name"]?.text) == "web.units" {
                view.callAsyncJavaScript(
                    """
                    return '{"v":1,"ok":true,"value":"'+String.fromCharCode(...units)+'"}'
                    """, arguments: ["units": response.units], in: frame, in: .page, completionHandler: done)
            } else {
                view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
            }
        }
        try bridge.register("native.text", input: String.self, output: String.self) {
            runs += 1
            return $0
        }
        defer { bridge.invalidate() }
        load(bridge)
        try await wait { bridge.state == .ready }
        try await js(
            bridge.webView,
            """
            window.webRuns=0;JavascriptBridge.register('native.text',s=>{webRuns++;return s});
            window.check=async units=>{
              const sdk=JavascriptBridge, id='64008d77-b362-4eaa-aee8-a99a22a758e1';
              const head=JSON.stringify({v:1,kind:'call',name:'native.text',session:sdk._sessionID,document:sdk._documentID,id}).slice(0,-1);
              const wire=head+',"payload":"'+String.fromCharCode(...units)+'"}';
              const value=raw=>{const res=JSON.parse(raw);return res.ok?res.value:res.error.code};
              return [value(await sdk._receive(wire)),value(await webkit.messageHandlers[\"\(bridge.channelName)\"].postMessage(wire)),webRuns].join('|')
            }
            """)
        for (units, expected, count) in [
            ([0xd800], "invalidMessage", 0), ([0xdc00], "invalidMessage", 0),
            ([0xd83d, 0xde00], "😀", 1), ([0xfffd], "�", 2),
        ] {
            let observed = try await js(bridge.webView, "return await check(units)", ["units": units])
            XCTAssertEqual(observed, "\(expected)|\(expected)|\(count)")
            XCTAssertEqual(runs, count)
            response.units = units
            if count == 0 {
                await expectCode(.invalidMessage) { _ = try await bridge.call("web.units", true, as: String.self) }
            } else {
                let result = try await bridge.call("web.units", true, as: String.self)
                XCTAssertEqual(result, expected)
            }
        }
    }

    func testASCIILabelsInBothDirections() async throws {
        let dns = "https://xn--bcher-kva.example"
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(dns), BridgeOrigin(dns + ":8443")])
        try bridge.register("native.text", input: String.self, output: String.self) { $0 }
        defer { bridge.invalidate() }
        for origin in [dns, dns + ":8443"] {
            let previous = bridge.generation
            load(
                bridge, origin: origin,
                html: "<script>JavascriptBridge.register('web.origin',()=>location.origin)</script>")
            try await wait { bridge.generation > previous && bridge.state == .ready }
            let page = try await bridge.call("web.origin", BridgeNull(), as: String.self)
            XCTAssertEqual(page, origin)
            let native = try await js(
                bridge.webView, "return await JavascriptBridge.call('native.text',location.origin)")
            XCTAssertEqual(native, origin)
        }
        for denied in [dns + ":9443", "https://xn--bcher-kva.other"] {
            let previous = bridge.generation
            load(bridge, origin: denied)
            try await wait { bridge.generation > previous && bridge.state == .failed(.forbiddenOrigin) }
        }
    }
}
