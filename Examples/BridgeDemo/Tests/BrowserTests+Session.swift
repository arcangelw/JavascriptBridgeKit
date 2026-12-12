import WebKit
import XCTest

@testable import BridgeDemo
@testable import JavascriptBridgeKit

extension BrowserTests {
    private func sceneWindow() throws -> UIWindow {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter {
            $0.session.role == .windowApplication && $0.activationState == .foregroundActive
        }
        XCTAssertEqual(scenes.count, 1)
        let scene = try XCTUnwrap(scenes.first)
        let delegate = try XCTUnwrap(scene.delegate as? DemoSceneDelegate)
        let window = try XCTUnwrap(delegate.window)
        XCTAssertTrue(scene.session.scene === scene)
        XCTAssertTrue(window.windowScene === scene)
        XCTAssertTrue(scene.windows.contains { $0 === window })
        XCTAssertTrue(window.isKeyWindow)
        XCTAssertFalse(window.isHidden)
        return window
    }

    func testSceneManifestConnectsVisibleCatalogWindow() throws {
        let manifest = try XCTUnwrap(Bundle.main.infoDictionary?["UIApplicationSceneManifest"] as? [String: Any])
        XCTAssertEqual(manifest["UIApplicationSupportsMultipleScenes"] as? Bool, false)
        let configurations = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: [[String: String]]])
        let roles = try XCTUnwrap(configurations[UISceneSession.Role.windowApplication.rawValue])
        XCTAssertEqual(roles.count, 1)
        let configuration = try XCTUnwrap(roles.first)
        XCTAssertEqual(configuration["UISceneClassName"], "UIWindowScene")
        XCTAssertEqual(configuration["UISceneDelegateClassName"], NSStringFromClass(DemoSceneDelegate.self))
        let window = try sceneWindow()
        XCTAssertEqual(window.windowScene?.session.configuration.name, configuration["UISceneConfigurationName"])
        let navigation = try XCTUnwrap(window.rootViewController as? UINavigationController)
        let catalog = try XCTUnwrap(navigation.topViewController as? DemoCatalog)
        XCTAssertTrue(catalog.view.window === window)
        XCTAssertEqual(catalog.scenarios, [.first, .events, .host, .inventory, .recovery, .pair])
        XCTAssertEqual(catalog.tableView.numberOfRows(inSection: 0), 6)
        let selector = catalog.implementationSelector
        XCTAssertTrue(selector.window === window)
        XCTAssertEqual(selector.numberOfSegments, 2)
        XCTAssertEqual(selector.titleForSegment(at: 0), "UIKit")
        XCTAssertEqual(selector.titleForSegment(at: 1), "SwiftUI")
    }

    func testRetiredCommitPreservesFailureAndObserverCount() async throws {
        let bridge = try makeEchoBridge()
        defer { bridge.invalidate() }
        var states: [BridgeState] = []
        bridge.onStateChange = { states.append($0) }
        let view = bridge.webView
        let denied = try XCTUnwrap(load(bridge, origin: "https://disallowed.example"))
        try await wait { bridge.state == .failed(.forbiddenOrigin) && !view.isLoading }

        func repeatCommit() {
            let generation = bridge.generation
            let state = bridge.state
            let notifications = states
            bridge.handleNavigation(.committed(denied), from: view)
            XCTAssertEqual(bridge.state, state)
            XCTAssertEqual(bridge.generation, generation)
            XCTAssertEqual(states, notifications)
        }
        repeatCommit()
        bridge.handleNavigation(.processTerminated, from: view)
        XCTAssertEqual(bridge.state, .failed(.processTerminated))
        repeatCommit()
        let next = try XCTUnwrap(load(bridge))
        bridge.handleNavigation(.started(next), from: view)
        XCTAssertEqual(bridge.state, .navigation)
        repeatCommit()
        try await wait { bridge.state == .ready }
        repeatCommit()
        bridge.handleNavigation(.committed(nil), from: view)
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
    }

    func testIndependentRapidHoldThenClose() async throws {
        try await checkRapidHold(count: 1)
        try await checkRapidHold(count: 2)
    }

    private func checkRapidHold(count: Int) async throws {
        var session: DemoSession? = try DemoSession("竞态", scenario: .recovery)
        let released = WeakOwner(session)
        try await wait { session?.bridge.state == .ready }
        for _ in 0..<count { session?.perform(.hold) }
        try await wait { session?.entries.filter { $0.contains("native.held 等待") }.count == count }
        session?.perform(.release)
        try await wait { session?.entries.contains { $0.hasSuffix("旧代结果") } ?? false }
        session?.close()
        session = nil
        try await Task.sleep(nanoseconds: 750_000_000)
        XCTAssertNil(released.value, "连续 \(count) 次挂起、一次释放、再关闭页面后仍持有 DemoSession")
    }

    func testDroppingPageDuringHoldReleasesModel() async throws {
        var session: DemoSession? = try DemoSession("断开场景", scenario: .recovery)
        let released = WeakOwner(session)
        try await wait({ session?.bridge.state == .ready }, seconds: 45)
        session?.perform(.hold)
        try await wait { session?.entries.contains { $0.contains("native.held 等待") } == true }
        session = nil
        try await wait { released.value == nil }
    }

    func testCloseBeforeAndAfterHoldEnters() async throws {
        for closeAfterEntry in [false, true] {
            var session: DemoSession? = try DemoSession("关闭", scenario: .recovery)
            let released = WeakOwner(session)
            let bridge = try XCTUnwrap(session?.bridge)
            try await wait({ bridge.state == .ready }, seconds: 45)
            session?.perform(.hold)
            if closeAfterEntry {
                try await wait { session?.entries.contains { $0.contains("native.held 等待") } == true }
            }
            session?.close()
            session?.close()
            XCTAssertEqual(bridge.state, .invalidated)
            session = nil
            try await wait { released.value == nil }
        }
    }

    func testReleaseBeforeHoldEntersAllowsNextHold() async throws {
        let session = try DemoSession("释放", scenario: .recovery)
        defer { session.close() }
        try await wait({ session.bridge.state == .ready }, seconds: 45)
        session.perform(.hold)
        session.perform(.release)
        session.perform(.hold)
        session.perform(.hold)
        try await wait { session.entries.filter { $0.contains("native.held 等待") }.count == 2 }
        session.perform(.release)
        session.perform(.release)
        try await wait { session.entries.filter { $0.hasSuffix("旧代结果") }.count == 2 }
        XCTAssertEqual(session.entries.filter { $0.contains("native.held 等待") }.count, 2)
    }

    func testImmediateFirstEventAndRepeatedReady() async throws {
        let bridge = try makeEchoBridge()
        defer { bridge.invalidate() }
        let html = """
            <script>window.received=0;JavascriptBridge.on('app.notice',()=>received++);
            JavascriptBridge.ready().then(()=>window.applied=true)</script>
            """
        var sent = false
        bridge.onStateChange = { state in
            if state == .ready {
                Task {
                    try await bridge.emit("app.notice", true)
                    sent = true
                }
            }
        }
        load(bridge, html: html)
        try await wait { sent }
        let result = try await js(
            bridge.webView,
            """
            const b=JavascriptBridge;
            const req={v:1,kind:"ready",session:b._sessionID,document:b._documentID,generation:gen,capabilities:[]};
            const send=async req=>JSON.parse(await webkit.messageHandlers[\"\(bridge.channelName)\"].postMessage(JSON.stringify(req)));
            const first=await send(req), stale=await send({...req,generation:gen+1});
            const changed=await send({...req,document:"64008d77-b362-4eaa-aee8-a99a22a758e1"});
            const bad=await send({...req,generation:null});
            return JSON.stringify([applied,received,first.value.capabilities,stale.error.code,changed.error.code,bad.error.code]);
            """, ["gen": bridge.generation])
        XCTAssertEqual(
            result, #"[true,1,["cancel","events"],"navigationChanged","navigationChanged","invalidMessage"]"#)
    }

    func testNavigationForwardingRecoveryAndIsolation() async throws {
        let router = NavigationForwarder()
        let first = try DemoSession("A", forwarder: router)
        let second = try DemoSession("B", forwarder: router)
        defer {
            first.bridge.invalidate()
            second.bridge.invalidate()
        }
        try await wait { first.bridge.state == .ready && second.bridge.state == .ready }
        let before = second.bridge.generation
        let old = first.bridge
        first.perform(.denied)
        try await wait({ old.state == .failed(.forbiddenOrigin) }, seconds: 15)
        let diagnostic = try await js(
            old.webView,
            """
            for (let n = 0; n < 100; n++) {
              if (window.hostDenial && document.querySelector('#attempt')?.textContent) break
              await new Promise(resolve => setTimeout(resolve, 10))
            }
            return ['reason', 'calls', 'attempt'].map(id => document.getElementById(id)?.textContent).join('|')
            """)
        XCTAssertEqual(diagnostic, "主文档来源被拒 · forbiddenOrigin|来源检查时原生业务进入 0 次|业务调用未发送 · notReady")
        XCTAssertTrue(first.entries.first?.hasSuffix("主文档来源被拒 · forbiddenOrigin · 原生业务进入 0 次") == true)
        XCTAssertFalse(first.entries.contains { $0.contains("Web → Swift · native.denied") })
        first.perform(.reload)
        try await wait { old.state == .ready }
        let count = try await js(old.webView, "return String(await JavascriptBridge.call('native.denied', null))")
        XCTAssertEqual(count, "1")
        old.handleNavigation(.processTerminated, from: second.bridge.webView)
        XCTAssertEqual(old.state, .ready)
        router.webViewWebContentProcessDidTerminate(old.webView)
        XCTAssertEqual(old.state, .failed(.processTerminated))
        first.perform(.rebuild)
        try await wait { first.bridge !== old && first.bridge.state == .ready }
        XCTAssertEqual(old.state, .invalidated)
        XCTAssertEqual(before, second.bridge.generation)
        let echo = try await roundTrip(using: second.bridge)
        XCTAssertEqual(echo.text, "你好")
    }

    func testHeldActivationNeverPublishesStaleReady() async throws {
        var completion: (() -> Void)?
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 1_000_000_000
        ) { view, body, arguments, frame, done in
            view.callAsyncJavaScript(body, arguments: arguments, in: frame, in: .page) { result in
                if arguments["wire"] == nil { completion = { done(result) } } else { done(result) }
            }
        }
        defer { bridge.invalidate() }
        var states: [BridgeState] = []
        bridge.onStateChange = { states.append($0) }
        load(bridge)
        try await wait { completion != nil }
        XCTAssertEqual(bridge.state, .activating)
        try await wait { bridge.state == .failed(.timedOut) }
        let page = try await js(
            bridge.webView,
            """
            const sdk=JavascriptBridge;
            const code=promise=>promise.then(()=>"ready",error=>error.code);
            return [await code(sdk.ready()),await code(sdk.call("native.echo",null)),await code(sdk.ready())].join("|")
            """)
        XCTAssertEqual(page, "timedOut|timedOut|timedOut")
        load(bridge, "/b")
        try await wait { bridge.state == .failed(.busy) }
        completion?()
        XCTAssertFalse(states.contains(.ready))
        let fresh = try await demo()
        XCTAssertEqual(fresh.bridge.state, .ready)
        fresh.bridge.invalidate()
    }

    func testFirstPageReadyTimeoutSurvivesDelayedFirstActivation() async throws {
        var activate: (() -> Void)?
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 30_000_000_000
        ) { view, body, args, frame, done in
            activate = {
                view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
            }
        }
        defer { bridge.invalidate() }
        load(bridge, html: "<script>window.first=JavascriptBridge.ready().then(()=>'ready',e=>e.code)</script>")
        try await wait { activate != nil }
        let initial = try await js(bridge.webView, "return await window.first")
        XCTAssertEqual(initial, "timedOut")
        activate?()
        try await wait { bridge.state == .failed(.timedOut) }
        let again = try await js(bridge.webView, "return await JavascriptBridge.ready().then(()=>'ready',e=>e.code)")
        XCTAssertEqual(again, "timedOut")
    }

    func testConfirmationTimeoutRetiresNativeSessionOnFirstDelivery() async throws {
        let bridge = try WebBridge(allowedOrigins: [BridgeOrigin(allowed)])
        let view = bridge.webView
        let window = try sceneWindow()
        view.frame = window.bounds
        window.addSubview(view)
        defer {
            bridge.invalidate()
            view.removeFromSuperview()
        }
        var states: [BridgeState] = []
        bridge.onStateChange = { states.append($0) }
        load(bridge, html: "<script>JavascriptBridge.register('web.echo',value=>value)</script>")
        try await wait { bridge.state == .ready }
        try await js(
            view,
            """
            window.confirmation=new Promise(resolve=>setTimeout(resolve,100))
              .then(()=>JavascriptBridge.ready()).then(()=>'ready',error=>error.code);
            return 'armed'
            """)
        await MainActor.run { Thread.sleep(forTimeInterval: 11.5) }
        let page = try await js(view, "return [await confirmation,JavascriptBridge._sessionID===null].join('|')")
        XCTAssertEqual(page, "timedOut|true")
        await expectCode(.navigationChanged) { _ = try await bridge.call("web.echo", true, as: Bool.self) }
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
        await expectCode(.notReady) { _ = try await bridge.call("web.echo", true, as: Bool.self) }
        XCTAssertEqual(states, [.navigation, .activating, .ready, .failed(.navigationChanged)])
    }

    func testDeliveryMismatchRespectsSessionAndReplyType() async throws {
        var held: (() -> Void)?
        var retireCount = 0
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 10_000_000_000
        ) { view, body, args, frame, done in
            let request = (args["wire"] as? String).flatMap { try? Wire.parse($0) }
            if request?["kind"]?.text == "retire" {
                retireCount += 1
                done(.success(NSNull()))
                return
            }
            switch request?["name"]?.text {
            case "web.hold": held = { done(.success(NSNull())) }
            case "app.gone": done(.success(NSNull()))
            case "web.unavailable": done(.failure(URLError(.networkConnectionLost)))
            default: view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
            }
        }
        defer { bridge.invalidate() }
        var states: [BridgeState] = []
        bridge.onStateChange = { states.append($0) }
        let html = """
            <script>JavascriptBridge.register('web.echo',value=>value);
            JavascriptBridge.register('web.error',()=>{
              dispatchEvent(new PageTransitionEvent('pagehide'));return true
            });</script>
            """
        load(bridge, html: html)
        try await wait { bridge.state == .ready }
        await expectCode(.transportError) { _ = try await bridge.call("web.unavailable", true, as: Bool.self) }
        XCTAssertEqual(bridge.state, .ready)
        await expectCode(.navigationChanged) { _ = try await bridge.call("web.error", true, as: Bool.self) }
        XCTAssertEqual(bridge.state, .ready)
        let old = Task { try await bridge.call("web.hold", true, as: Bool.self) }
        try await wait { held != nil }
        let oldCompletion = try XCTUnwrap(held)
        held = nil
        let generation = bridge.generation
        load(bridge, "/b", html: html)
        await expectCode(.navigationChanged) { _ = try await old.value }
        try await wait { bridge.generation > generation && bridge.state == .ready }
        oldCompletion()
        let echo = try await bridge.call("web.echo", true, as: Bool.self)
        XCTAssertTrue(echo)

        let pending = Task { try await bridge.call("web.hold", true, as: Bool.self) }
        try await wait { held != nil }
        let before = retireCount
        await expectCode(.navigationChanged) { try await bridge.emit("app.gone", true) }
        await expectCode(.navigationChanged) { _ = try await pending.value }
        held?()
        XCTAssertEqual(retireCount, before + 1)
        XCTAssertEqual(states.filter { $0 == .failed(.navigationChanged) }.count, 1)
        XCTAssertEqual(bridge.state, .failed(.navigationChanged))
    }

    func testBackForwardCacheSettlesPagehideAndRestoresIdentity() async throws {
        try await checkBackForwardCache()
    }

    func testBackForwardCacheWithPageGlobalEvent() async throws {
        try await checkBackForwardCache(eventOwner: .page)
    }

    func testBackForwardCacheWithHostGlobalEventBeforeInstallation() async throws {
        try await checkBackForwardCache(eventOwner: .host)
    }

    private enum EventOwner { case host, page }

    private func checkBackForwardCache(eventOwner: EventOwner? = nil) async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        let purchase = #"var event = {type: "purchase"}; window.purchase = event;"#
        let script = """
            \(eventOwner == .host ? purchase : "")
            window.restored = [];
            function observeRestore(label, capture) {
              addEventListener("pageshow", event => {
                if (!event.persisted) return;
                restored.push(JavascriptBridge.ready()
                  .then(() => JavascriptBridge.call("native.echo", {text: label}))
                  .then(reply => reply.text, error => label + ":" + error.code));
              }, capture);
            }
            observeRestore("宿主捕获", true);
            observeRestore("宿主普通", false);
            """
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let installation = try WebBridge.prepare(in: controller, allowedOrigins: [BridgeOrigin(allowed)])
        let view = WKWebView(frame: .zero, configuration: configuration)
        let bridge = try installation.bind(to: view)
        let delegate = NavigationForwarder()
        delegate.route(bridge)
        defer {
            bridge.invalidate()
            view.removeFromSuperview()
            withExtendedLifetime(delegate) {}
        }
        var entries: [String] = []
        try bridge.register("native.echo", input: Echo.self, output: Echo.self) { input in
            entries.append(input.text)
            return input
        }
        let window = try sceneWindow()
        view.frame = window.bounds
        window.addSubview(view)
        let html = """
            <script>
            \(eventOwner == .page ? purchase : "")
            window.wasCached=false;window.abortCount=0;window.pending=false;
            window.restoration=new Promise(resolve=>window.didRestore=resolve);
            observeRestore("网页捕获", true);
            observeRestore("网页普通", false);
            addEventListener("pagehide",()=>{
              window.hiddenReady=JavascriptBridge.ready().then(()=>"ready",error=>error.code);
            });
            addEventListener("pageshow",e=>{
              window.wasCached=e.persisted;
              if(e.persisted) window.didRestore();
            });
            JavascriptBridge.register("web.hold",(_, {signal})=>new Promise(resolve=>{
              window.pending=true;window.finishOld=resolve;signal.onabort=()=>abortCount++
            }));
            </script>
            """
        let first = try XCTUnwrap(load(bridge, html: html))
        try await wait { bridge.state == .ready }
        let identity = try await js(view, "history.pushState({},'','#part');return JavascriptBridge._documentID")
        let initial = bridge.generation
        let waiting = Task { try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) }
        try await js(view, "while(!window.pending) await new Promise(r=>setTimeout(r,10));return 'started'")
        XCTAssertEqual(initial, bridge.generation)
        load(bridge, "/b")
        await expectCode(.navigationChanged) { _ = try await waiting.value }
        try await wait { bridge.state == .ready && bridge.generation > initial }
        bridge.handleNavigation(.failed(first), from: view)
        XCTAssertEqual(bridge.state, .ready)
        let second = bridge.generation
        XCTAssertNotNil(view.goBack())
        try await wait { bridge.generation > second && view.url?.path == "/a" }
        let restored = try await js(
            view,
            """
            await window.restoration;
            const replies = await Promise.all(window.restored);
            window.finishOld(null);
            return [wasCached, abortCount, ...replies, JavascriptBridge._documentID].join(':')
            """)
        XCTAssertEqual(restored, "true:1:宿主捕获:网页捕获:宿主普通:网页普通:" + identity)
        XCTAssertEqual(entries.sorted(), ["宿主捕获", "网页捕获", "宿主普通", "网页普通"].sorted())
        let hidden = try await js(view, "return await window.hiddenReady")
        XCTAssertEqual(hidden, "navigationChanged")
        if eventOwner != nil {
            let preserved = try await js(view, "return window.event === purchase && purchase.type")
            XCTAssertEqual(preserved, "purchase")
        }
        try await wait { bridge.state == .ready }
    }
}
