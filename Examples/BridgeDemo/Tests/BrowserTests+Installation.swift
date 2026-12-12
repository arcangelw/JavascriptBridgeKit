import WebKit
import XCTest

@testable import BridgeDemo
@testable import JavascriptBridgeKit

extension BrowserTests {
    func testModuleRollbackPreservesExistingSecondMethod() async throws {
        let bridge = try makeEchoBridge()
        defer { bridge.invalidate() }
        try bridge.register("inventory.sample", input: InventoryQuery.self, output: String.self) { $0.sku }
        let module = InventoryModule()
        XCTAssertThrowsError(try module.install(on: bridge)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .duplicateMethod)
        }
        module.uninstall()
        load(bridge)
        try await wait { bridge.state == .ready }
        let result = try await js(
            bridge.webView,
            """
            const call=name=>JavascriptBridge.call(name,{sku:'A1'}).catch(e=>e.code);
            return [await call('inventory.read'),await call('inventory.sample')].join('|')
            """)
        XCTAssertEqual(result, "methodNotFound|A1")
    }

    func testLateBindingAndAutomaticBoundCleanup() async throws {
        let origins = try Set([BridgeOrigin(allowed)])
        let config = WKWebViewConfiguration()
        let handle = try WebBridge.prepare(in: config.userContentController, allowedOrigins: origins)
        let channel = try XCTUnwrap(handle.channelName)
        let view = WKWebView(frame: .zero, configuration: config)
        view.loadSimulatedRequest(URLRequest(url: URL(string: allowed)!), responseHTML: "<title>工厂提前加载</title>")
        try await wait { view.url != nil && !view.isLoading }
        XCTAssertThrowsError(try handle.bind(to: view)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidConfiguration)
        }
        let unbound = try await js(
            view, "return JSON.parse(await webkit.messageHandlers[name].postMessage('{}')).error.code",
            ["name": channel])
        XCTAssertEqual(unbound, "invalidated")
        handle.cancel()
        let other = WKWebViewConfiguration()
        let ready = try WebBridge.prepare(in: other.userContentController, allowedOrigins: origins)
        let fresh = WKWebView(frame: .zero, configuration: other)
        var candidate: WebBridge? = try ready.bind(to: fresh)
        let active = try XCTUnwrap(candidate?.channelName)
        let delegate = BridgeNavigationDelegate()
        delegate.track(try XCTUnwrap(candidate), for: fresh)
        fresh.navigationDelegate = delegate
        let weakBridge = WeakOwner(candidate)
        candidate = nil
        try await wait { weakBridge.value == nil }
        let retired = try await js(
            fresh,
            """
            for(let i=0;i<100 && window.webkit?.messageHandlers?.[name];i++)await new Promise(r=>setTimeout(r,10));
            return typeof window.webkit?.messageHandlers?.[name]
            """, ["name": active])
        XCTAssertEqual(retired, "undefined")
        XCTAssertTrue(fresh.navigationDelegate === delegate)
        XCTAssertEqual(other.userContentController.userScripts.count, 1)
        XCTAssertThrowsError(try WebBridge.prepare(in: other.userContentController, allowedOrigins: origins))
    }
    func testDemoBothDirectionsEventsUnsubscribeAndErrors() async throws {
        let model = try await demo()
        let bridge = model.bridge
        let view = bridge.webView
        defer { bridge.invalidate() }
        let source = Echo(text: "\"\\\n\u{2028}🧭你好")
        let reply = try await bridge.call("web.echo", source, as: Echo.self)
        XCTAssertEqual(reply, source)
        let inbound = try await js(
            view, "return (await JavascriptBridge.call('native.echo',{text:value})).text", ["value": source.text])
        XCTAssertEqual(inbound, source.text)
        try await js(view, "document.querySelector('#echo').click()")
        try await bridge.emit("app.notice", BridgeNull())
        let first = try await js(
            view, "document.querySelector('#remove').click();return document.querySelector('#count').textContent")
        XCTAssertEqual(first, "事件 1")
        try await bridge.emit("app.notice", BridgeNull())
        let second = try await js(view, "return document.querySelector('#count').textContent")
        XCTAssertEqual(first, second)
        await expectCode(.methodNotFound) { _ = try await bridge.call("web.unknown", false, as: Bool.self) }
        await expectCode(.handlerFailed) { _ = try await bridge.call("web.echo", false, as: Bool.self) }
        let third = try await js(view, "return document.querySelector('#status').textContent")
        XCTAssertEqual(third, "native.echo 回显一致")
        try bridge.register("native.empty", input: BridgeNull.self, output: BridgeNull.self) { $0 }
        XCTAssertThrowsError(try bridge.register("native.empty", input: Bool.self, output: Bool.self) { $0 })
        let empty = try await js(view, "return String(await JavascriptBridge.call('native.empty',null))")
        XCTAssertEqual(empty, "null")
        bridge.unregister("native.empty")
        let missing = try await js(view, "try{await JavascriptBridge.call('native.empty',null)}catch(e){return e.code}")
        XCTAssertEqual(missing, "methodNotFound")
    }

    func testHostOwnedViewRoundTripDisconnectAndRelease() async throws {
        let (view, bridge, controller) = try await exerciseShop()
        try await wait { view.value == nil }
        try await wait { bridge.value == nil }
        try await wait { controller.value == nil }
    }

    private func exerciseShop() async throws -> (
        WeakOwner<ShopWebView>, WeakOwner<WebBridge>, WeakOwner<WKUserContentController>
    ) {
        var config: WKWebViewConfiguration? = WKWebViewConfiguration()
        config?.applicationNameForUserAgent = "ShopHost"
        config?.websiteDataStore = .nonPersistent()
        let weakController = WeakOwner(config?.userContentController)
        var page: ShopPage? = try ShopPage(configuration: XCTUnwrap(config))
        var bridge = page?.bridge
        let weakBridge = WeakOwner(bridge)
        let weakView = WeakOwner(page?.view)
        do {
            let candidate = try XCTUnwrap(bridge)
            let host = try XCTUnwrap(page)
            XCTAssertTrue(host.view === candidate.webView)
            XCTAssertEqual(host.view.configuration.applicationNameForUserAgent, "ShopHost")
            XCTAssertTrue(host.view.configuration.websiteDataStore === config?.websiteDataStore)
            XCTAssertTrue(host.view.uiDelegate === host.presenter)
            XCTAssertTrue(host.view.navigationDelegate === host.navigation)
            XCTAssertNotNil(candidate.channelName.range(of: "^jbk_[a-f0-9]{32}$", options: .regularExpression))
            try candidate.register("native.echo", input: String.self, output: String.self) { $0 }
            load(candidate, html: "<script>JavascriptBridge.register('web.echo',value=>value)</script>")
            try await wait { candidate.state == .ready }
            let inbound = try await js(host.view, "return await JavascriptBridge.call('native.echo','网页')")
            let outbound = try await candidate.call("web.echo", "宿主", as: String.self)
            XCTAssertEqual(inbound, "网页")
            XCTAssertEqual(outbound, "宿主")
            let methods = try await js(
                host.view, "return Object.keys(JavascriptBridge).filter(k=>!k.startsWith('_')).sort().join(',')")
            XCTAssertEqual(methods, "call,on,ready,register,unregister")
            let immutable = try await js(
                host.view,
                "return String(!Reflect.set(window,'JavascriptBridge',{}) && Object.isFrozen(JavascriptBridge))")
            XCTAssertEqual(immutable, "true")
            let inventory = host.view.configuration.userContentController.userScripts.map(\.source)
            host.disconnect()
            XCTAssertEqual(inventory, host.view.configuration.userContentController.userScripts.map(\.source))
            XCTAssertTrue(host.view.uiDelegate === host.presenter)
            XCTAssertTrue(host.view.navigationDelegate === host.navigation)
            let closed = try await js(host.view, "return await JavascriptBridge.ready().then(()=>'ready',e=>e.code)")
            XCTAssertTrue(["invalidated", "transportError"].contains(closed))
            let before = host.navigation.finishes
            load(candidate, "/next")
            try await wait { host.navigation.finishes > before }
            let external = try await js(
                host.view,
                """
                const result=await webkit.messageHandlers.shopStatus.postMessage('next');
                return [shopScripts.join('/'),typeof window.JavascriptBridge,typeof webkit.messageHandlers[channel],result.policy].join('|')
                """, ["channel": candidate.channelName])
            XCTAssertEqual(external, "目录/收银|undefined|undefined|0")
        }
        page = nil
        bridge = nil
        config = nil
        return (weakView, weakBridge, weakController)
    }

    func testPreparationMismatchCancellationAndUnboundEndpoint() async throws {
        let origins = try Set([BridgeOrigin(allowed)])
        let config = WKWebViewConfiguration()
        let controller = config.userContentController
        XCTAssertThrowsError(try WebBridge.prepare(in: controller, allowedOrigins: []))
        XCTAssertTrue(controller.userScripts.isEmpty)
        let handle = try WebBridge.prepare(in: controller, allowedOrigins: origins)
        XCTAssertThrowsError(try WebBridge.prepare(in: controller, allowedOrigins: origins))
        XCTAssertThrowsError(try handle.bind(to: WKWebView()))
        let view = WKWebView(frame: .zero, configuration: config)
        let bridge = try handle.bind(to: view)
        XCTAssertThrowsError(try handle.bind(to: view))
        handle.cancel()
        let test = try await js(view, "return typeof webkit.messageHandlers[name]", ["name": bridge.channelName])
        XCTAssertEqual(test, "object")
        bridge.invalidate()
        XCTAssertEqual(controller.userScripts.count, 1)
        XCTAssertThrowsError(try WebBridge.prepare(in: controller, allowedOrigins: origins))

        for cancel in [true, false] {
            let settings = WKWebViewConfiguration()
            var pending: BridgeInstallation? = try WebBridge.prepare(
                in: settings.userContentController, allowedOrigins: origins)
            let other = WKWebView(frame: .zero, configuration: settings)
            let channel = try XCTUnwrap(pending?.channelName)
            let reply = try await js(
                other, "return JSON.parse(await webkit.messageHandlers[name].postMessage('{}')).error.code",
                ["name": channel])
            XCTAssertEqual(reply, "invalidated")
            if cancel {
                pending?.cancel()
                pending?.cancel()
                XCTAssertThrowsError(try pending?.bind(to: other))
            }
            pending = nil
            let removed = try await js(
                other,
                """
                for(let i=0;i<100 && window.webkit?.messageHandlers?.[name];i++)await new Promise(r=>setTimeout(r,10))
                return typeof window.webkit?.messageHandlers?.[name]
                """, ["name": channel])
            XCTAssertEqual(removed, "undefined")
            XCTAssertEqual(settings.userContentController.userScripts.count, 1)
            XCTAssertThrowsError(try WebBridge.prepare(in: settings.userContentController, allowedOrigins: origins))
        }
    }

    func testHostGlobalCollisionsPreserveDescriptorAndTimeout() async throws {
        let cases = [
            ("window", "JavascriptBridge", "{value:null}"), ("window", "JavascriptBridge", "{value:undefined}"),
            ("window", "JavascriptBridge", "{get(){hits++;return null}}"),
            ("Object.getPrototypeOf(window)", "JavascriptBridge", "{get(){hits++;return null}}"),
            ("window", "JavascriptBridge", "{value:{_activate(){hits++},_receive(){hits++}}}"),
            ("window", "slot", "{get(){hits++;return null}}"),
        ]
        var hosts: [ShopPage] = []
        var calls = 0
        for (target, key, descriptor) in cases {
            let config = WKWebViewConfiguration()
            let source = """
                window.hits=0;window.target=\(target);window.key='\(key)'==='slot'?location.hash.slice(1):'JavascriptBridge';
                Object.defineProperty(target,key,\(descriptor));window.before=Object.getOwnPropertyDescriptor(target,key);
                """
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let host = try ShopPage(configuration: config)
            hosts.append(host)
            let bridge = try XCTUnwrap(host.bridge)
            try bridge.register("native.count", input: BridgeNull.self, output: Int.self) { _ in
                calls += 1
                return calls
            }
            load(bridge, "/collision#\(bridge.slotName)")
        }
        defer { for host in hosts { host.disconnect() } }
        try await wait({ hosts.allSatisfy { $0.bridge?.state == .failed(.timedOut) } }, seconds: 20)
        for host in hosts {
            let result = try await js(
                host.view,
                """
                const after=Object.getOwnPropertyDescriptor(target,key);
                return [Reflect.ownKeys(before).every(k=>Object.is(before[k],after[k])),hits].join('|')
                """)
            XCTAssertEqual(result, "true|0")
        }
        XCTAssertEqual(calls, 0)
    }

    func testRebuildDiscardsPreviousOperationResult() async throws {
        let model = try await demo()
        let previous = model.bridge
        defer { model.bridge.invalidate() }
        try await js(
            previous.webView,
            """
            JavascriptBridge.unregister('web.pause');
            JavascriptBridge.register('web.pause', () => new Promise(resolve => { window.releasePause = resolve }));
            """)
        model.perform(.pause)
        let held = try await js(
            previous.webView,
            """
            for (let attempt = 0; attempt < 100 && !window.releasePause; attempt++)
              await new Promise(resolve => setTimeout(resolve, 10));
            return typeof window.releasePause
            """)
        XCTAssertEqual(held, "function")
        model.perform(.rebuild)
        try await js(previous.webView, "window.releasePause(null)")
        try await wait { model.bridge.state == .ready }
        XCTAssertFalse(previous === model.bridge)
        XCTAssertFalse(
            model.entries.contains { $0.hasSuffix("invalidated") || $0.hasSuffix("cancelled") }, "\(model.entries)")
    }

    func testFailedRebuildPreservesPendingEcho() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bundle")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let index = directory.appendingPathComponent("index.html")
        try files.copyItem(at: XCTUnwrap(Bundle.main.url(forResource: "index", withExtension: "html")), to: index)
        let model = try DemoSession("测试", resources: XCTUnwrap(Bundle(url: directory)))
        let original = model.bridge
        defer { model.bridge.invalidate() }
        try await wait { original.state == .ready }
        try await js(
            original.webView,
            """
            JavascriptBridge.unregister('web.echo');
            JavascriptBridge.register('web.echo', payload => new Promise(resolve => {
              window.releaseEcho = () => resolve(payload);
            }));
            """)
        model.perform(.echo)
        let held = try await js(
            original.webView,
            """
            for (let attempt = 0; attempt < 100 && !window.releaseEcho; attempt++)
              await new Promise(resolve => setTimeout(resolve, 10));
            return typeof window.releaseEcho
            """)
        XCTAssertEqual(held, "function")
        let generation = original.generation
        try files.removeItem(at: index)
        model.perform(.rebuild)
        let failure = try XCTUnwrap(model.entries.first)
        XCTAssertTrue(failure.hasSuffix("资源读取失败") || failure.hasSuffix("invalidConfiguration"), failure)
        XCTAssertTrue(model.bridge === original)
        XCTAssertEqual(original.generation, generation)
        XCTAssertEqual(original.state, .ready)
        XCTAssertEqual(model.status, "就绪")
        try await js(original.webView, "window.releaseEcho()")
        try await wait { model.entries.contains { $0.hasSuffix("web.echo 回显一致") } }
    }

    func testInvalidatePreservesHostScriptsAndReleasesOwners() async throws {
        let quick = try makeEchoBridge()
        XCTAssertEqual(quick.channelName, "javascriptBridgeKit")
        XCTAssertNotNil(quick.webView.navigationDelegate)
        let businessUI = ShopPresenter()
        quick.webView.uiDelegate = businessUI
        quick.invalidate()
        XCTAssertNil(quick.webView.navigationDelegate)
        XCTAssertTrue(quick.webView.uiDelegate === businessUI)
        XCTAssertTrue(quick.webView.configuration.userContentController.userScripts.isEmpty)
        var bridge: WebBridge? = try makeEchoBridge()
        let weakBridge = WeakOwner(bridge)
        var view: WKWebView? = bridge?.webView
        let weakView = WeakOwner(view)
        let controller = try XCTUnwrap(view?.configuration.userContentController)
        let first = WKUserScript(source: "window.one=1", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        let second = WKUserScript(source: "window.two=2", injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        controller.addUserScript(first)
        controller.addUserScript(second)
        controller.addScriptMessageHandler(HostChannel(), contentWorld: .page, name: "hostCheck")
        let forwarder = NavigationForwarder()
        forwarder.route(try XCTUnwrap(bridge))
        load(try XCTUnwrap(bridge))
        try await wait { bridge?.state == .ready }
        bridge?.invalidate()
        bridge?.invalidate()
        XCTAssertEqual(controller.userScripts.map(\.source), [first.source, second.source])
        XCTAssertTrue(view?.navigationDelegate === forwarder)
        let closed = try await js(
            try XCTUnwrap(view), "return typeof window.webkit?.messageHandlers?.javascriptBridgeKit")
        XCTAssertEqual(closed, "undefined")
        let host = try await js(try XCTUnwrap(view), "return await webkit.messageHandlers.hostCheck.postMessage('')")
        XCTAssertEqual(host, "host")
        bridge = nil
        view = nil
        try await wait { weakBridge.value == nil && weakView.value == nil }
    }
}
