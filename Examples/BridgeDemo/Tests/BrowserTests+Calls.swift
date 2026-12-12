import WebKit
import XCTest

@testable import BridgeDemo
@testable import JavascriptBridgeKit

extension BrowserTests {
    func testSharedSignalUsesAbortStateRegardlessOfEventDelivery() async throws {
        let bridge = try makeEchoBridge()
        var finish: CheckedContinuation<String, Never>?
        var entries = 0
        defer {
            finish?.resume(returning: "done")
            bridge.invalidate()
        }
        try bridge.register("native.wait", input: BridgeNull.self, output: String.self) { _ in
            entries += 1
            return await withCheckedContinuation { finish = $0 }
        }
        load(bridge)
        try await wait { bridge.state == .ready }
        for mode in ["normal", "stopped", "synthetic"] {
            try await js(
                bridge.webView,
                """
                const control = new AbortController();
                window.control = control;
                if (mode === "stopped") {
                  control.signal.addEventListener("abort", event => event.stopImmediatePropagation(), true);
                }
                window.reply = JavascriptBridge.call("native.wait", null, {signal: control.signal})
                  .catch(error => error.code);
                """, ["mode": mode])
            try await wait { finish != nil }
            try await js(
                bridge.webView,
                """
                if (mode === "synthetic") control.signal.dispatchEvent(new Event("abort"));
                else control.abort();
                """, ["mode": mode])
            finish?.resume(returning: "done")
            finish = nil
            let reply = try await js(bridge.webView, "return [control.signal.aborted, await reply].join(':')")
            XCTAssertEqual(reply, mode == "synthetic" ? "false:done" : "true:cancelled", mode)
        }
        XCTAssertEqual(entries, 3)
        XCTAssertEqual(bridge.state, .ready)
    }

    func testBlockedSharedSignalFromSameOriginFrameOnDisconnect() async throws {
        for first in [0, 1] {
            let bridge = try makeEchoBridge()
            defer { bridge.invalidate() }
            load(bridge)
            try await wait { bridge.state == .ready && !bridge.webView.isLoading }
            let result = try await js(
                bridge.webView,
                """
                const frame = document.createElement("iframe");
                document.body.appendChild(frame);
                const controller = new frame.contentWindow.AbortController();
                const signal = controller.signal;
                signal.addEventListener("abort", event => event.stopImmediatePropagation());
                const handler = webkit.messageHandlers[channel];
                const send = handler.postMessage.bind(handler);
                const pending = [], controls = [];
                handler.postMessage = raw => {
                  const packet = JSON.parse(raw);
                  if (packet.kind === "call") {
                    return new Promise((_, reject) => pending.push({id: packet.id, reject}));
                  }
                  if (packet.kind === "cancel") controls.push(packet.id);
                  return send(raw);
                };
                let settled = 0;
                const calls = [1, 2].map(value => JavascriptBridge.call("native.wait", value, {signal})
                  .catch(error => error.code).finally(() => settled++));
                controller.abort();
                await new Promise(resolve => setTimeout(resolve, 0));
                const before = [signal instanceof AbortSignal, signal.aborted, pending.length,
                                settled, !!JavascriptBridge._sessionID];
                pending[first].reject(Error("closed"));
                pending[1 - first].reject(Error("closed"));
                const replies = await Promise.all(calls);
                return [...before, ...replies, !!JavascriptBridge._sessionID,
                        controls.length, controls[0] === pending[first].id].join(":");
                """, ["channel": bridge.channelName, "first": first])
            XCTAssertEqual(result, "false:true:2:0:true:cancelled:cancelled:false:1:true")
        }
    }

    func testNativeExecutionRetainsIDAfterTimeoutAndAllowsReuseAfterExit() async throws {
        let model = try await demo()
        let bridge = model.bridge
        defer { bridge.invalidate() }
        var resume: CheckedContinuation<Void, Never>?
        var executions = 0
        try bridge.register("native.hold", input: BridgeNull.self, output: BridgeNull.self) { _ in
            executions += 1
            await withCheckedContinuation { resume = $0 }
            return BridgeNull()
        }
        let prepare = """
            window.submit = async () => JSON.parse(await webkit.messageHandlers[\"\(bridge.channelName)\"].postMessage(JSON.stringify({
              v:1,kind:"call",id:"64008d77-b362-4eaa-aee8-a99a22a758e1",name:"native.hold",payload:null,
              document:JavascriptBridge._documentID,session:JavascriptBridge._sessionID})));
            return (await submit()).error.code
            """
        let timeout = try await js(bridge.webView, prepare)
        XCTAssertEqual(timeout, "timedOut")
        let duplicate = try await js(bridge.webView, "return (await submit()).error.code")
        XCTAssertEqual(duplicate, "duplicateRequest")
        XCTAssertEqual(executions, 1)
        resume?.resume()
        let next = Task { try await js(bridge.webView, "return String((await submit()).ok)") }
        try await wait { executions == 2 }
        resume?.resume()
        let succeeded = try await next.value
        XCTAssertEqual(succeeded, "true")
    }

    func testRealCapacityCancellationAndNavigation() async throws {
        let model = try await demo()
        let bridge = model.bridge
        defer { bridge.invalidate() }
        try await js(
            bridge.webView,
            """
            window.started=0;window.aborted=0;
            JavascriptBridge.register('web.hold',(_, {signal})=>new Promise(resolve=>{
              started++;signal.onabort=()=>{aborted++;resolve(null)}
            }))
            """)
        let tasks = (0..<32).map { _ in Task { try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) } }
        let filled = try await js(
            bridge.webView,
            """
            for(let n=0;n<200 && started<32;n++) await new Promise(r=>setTimeout(r,10));return String(started)
            """)
        XCTAssertEqual(filled, "32")
        await expectCode(.busy) { _ = try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) }
        tasks[0].cancel()
        await expectCode(.cancelled) { _ = try await tasks[0].value }
        let cancelled = try await js(
            bridge.webView,
            """
            for(let n=0;n<100 && !aborted;n++) await new Promise(r=>setTimeout(r,10));return String(aborted)
            """)
        XCTAssertEqual(cancelled, "1")
        let generation = bridge.generation
        try model.load()
        for task in tasks.dropFirst() { await expectCode(.navigationChanged) { _ = try await task.value } }
        try await wait { bridge.generation > generation && bridge.state == .ready }
        var count = 0
        var stopped = 0
        try bridge.register("native.hold", input: BridgeNull.self, output: BridgeNull.self) { _ in
            count += 1
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch {
                stopped += 1
                throw error
            }
            return BridgeNull()
        }
        let reached = try await js(
            bridge.webView,
            """
            window.ac=new AbortController();window.pending=Array.from({length:32},(_,i)=>
              JavascriptBridge.call('native.hold',null,{signal:i===0?ac.signal:undefined}).catch(e=>e.code));
            try{await JavascriptBridge.call('native.hold',null)}catch(e){return e.code}
            """)
        XCTAssertEqual(reached, "busy")
        try await wait { count == 32 }
        let result = try await js(bridge.webView, "ac.abort();return await pending[0]")
        XCTAssertEqual(result, "cancelled")
        try await wait { stopped == 1 }
        bridge.invalidate()
        try await wait { stopped == 32 }
    }

    func testInvalidationClosesBothDirectionsInVisibleDocument() async throws {
        let bridge = try makeEchoBridge()
        let view = bridge.webView
        var nativeStarted = false
        var nativeAborted = false
        try bridge.register("native.hold", input: BridgeNull.self, output: BridgeNull.self) { input in
            nativeStarted = true
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch {
                nativeAborted = true
                throw error
            }
            return input
        }
        defer { bridge.invalidate() }
        load(
            bridge,
            html: """
                <script>window.started=false;window.aborted=false;
                JavascriptBridge.register("web.hold",(_, {signal})=>new Promise(resolve=>{
                  started=true;signal.onabort=()=>{aborted=true;resolve(null)}
                }));</script>
                """)
        try await wait { bridge.state == .ready }
        try await js(view, "window.pending=JavascriptBridge.call('native.hold',null).catch(e=>e.code)")
        let outgoing = Task { try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) }
        try await wait { nativeStarted }
        try await js(view, "while(!started)await new Promise(r=>setTimeout(r,5))")
        bridge.invalidate()
        XCTAssertEqual(bridge.state, .invalidated)
        await expectCode(.invalidated) { _ = try await outgoing.value }
        let result = try await js(
            view,
            """
            const sdk=JavascriptBridge, code=promise=>promise.then(()=>"ready",e=>e.code);
            return [await pending,await code(sdk.ready()),await code(sdk.call('native.echo',null)),aborted].join("|")
            """)
        XCTAssertEqual(result, "invalidated|invalidated|invalidated|true")
        try await wait { nativeAborted }
    }

    func testOccupiedControlSlotBoundsRetirementAndReadyConfirmsLoss() async throws {
        try await checkOccupiedControlSlot(invalidate: false)
        try await checkOccupiedControlSlot(invalidate: true)
    }

    private func checkOccupiedControlSlot(invalidate: Bool) async throws {
        var controls = 0
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 10_000_000_000
        ) { view, body, args, frame, done in
            if let wire = args["wire"] as? String, let kind = try? Wire.parse(wire)["kind"]?.text,
                ["cancel", "retire"].contains(kind)
            {
                controls += 1
                return
            }
            view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
        }
        defer { bridge.invalidate() }
        load(
            bridge,
            html: """
                <script>window.started=false;window.aborted=false;
                JavascriptBridge.register("web.hold",(_, {signal})=>new Promise(r=>{
                  started=true;signal.onabort=()=>{aborted=true;r(null)}
                }));</script>
                """)
        try await wait { bridge.state == .ready }
        let task = Task { try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) }
        try await js(bridge.webView, "while(!started)await new Promise(r=>setTimeout(r,5))")
        task.cancel()
        await expectCode(.cancelled) { _ = try await task.value }
        try await wait { controls == 1 }
        if invalidate { bridge.invalidate() } else { bridge.handleNavigation(.failed(nil), from: bridge.webView) }
        let after = try await js(
            bridge.webView,
            """
            const code=await JavascriptBridge.ready().then(()=>"ready",e=>e.code);
            return [code,aborted,JavascriptBridge._sessionID].join("|")
            """)
        XCTAssertEqual(after, (invalidate ? "transportError" : "navigationChanged") + "|true|")
        XCTAssertEqual(controls, 1)
    }

    func testAbsoluteDeadlinesAfterMainActorStalls() async throws {
        struct SlowInput: Codable, Sendable {
            init(from decoder: Decoder) throws {
                _ = try decoder.singleValueContainer().decode(Bool.self)
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
        let duration: UInt64 = 600_000_000
        var resumed: UInt64 = 0
        let blocked = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: duration
        ) { _, _, _, _, _ in XCTFail("过期的握手不应提交") }
        blocked.onStateChange = { state in
            if state == .activating {
                Thread.sleep(forTimeInterval: 0.8)
                resumed = DispatchTime.now().uptimeNanoseconds
            }
        }
        load(blocked)
        try await wait { blocked.state == .failed(.timedOut) }
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - resumed, duration / 2)
        blocked.invalidate()
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: duration
        ) { view, body, args, frame, done in
            if let wire = args["wire"] as? String, (try? Wire.parse(wire)["name"]?.text) == "web.hold" {
                Thread.sleep(forTimeInterval: 0.8)
                resumed = DispatchTime.now().uptimeNanoseconds
            } else {
                view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
            }
        }
        defer { bridge.invalidate() }
        var invocations = 0
        try bridge.register("native.slow", input: SlowInput.self, output: Bool.self) { _ in
            invocations += 1
            return true
        }
        load(bridge)
        try await wait { bridge.state == .ready }
        await expectCode(.timedOut) { _ = try await bridge.call("web.hold", true, as: Bool.self) }
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - resumed, duration / 2)
        let code = try await js(
            bridge.webView, "return await JavascriptBridge.call('native.slow',true).then(()=>'ok',e=>e.code)")
        XCTAssertEqual(code, "timedOut")
        XCTAssertEqual(invocations, 0)
    }

    func testHeldBusinessCompletionsAcrossReloadAndInstances() async throws {
        var held: [() -> Void] = []
        var cancels = 0
        let bridge = try WebBridge(
            origins: [BridgeOrigin(allowed)], configuration: BridgeConfiguration(),
            duration: 10_000_000_000
        ) { view, body, args, frame, done in
            guard let raw = args["wire"] as? String else {
                view.callAsyncJavaScript(body, arguments: args, in: frame, in: .page, completionHandler: done)
                return
            }
            if (try? Wire.parse(raw)["kind"]) == .string("cancel") { cancels += 1 }
            held.append { done(.success(#"{"v":1,"ok":true,"value":null}"#)) }
        }
        load(bridge)
        try await wait { bridge.state == .ready }
        let tasks = (0..<32).map { _ in Task { try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) } }
        try await wait { held.count == 32 }
        for task in tasks { task.cancel() }
        for task in tasks { await expectCode(.cancelled) { _ = try await task.value } }
        XCTAssertEqual(cancels, 1)
        let before = bridge.generation
        load(bridge, "/b")
        try await wait { bridge.generation > before && bridge.state == .ready }
        await expectCode(.busy) { _ = try await bridge.call("web.hold", BridgeNull(), as: BridgeNull.self) }
        XCTAssertEqual(held.count, 33)
        bridge.invalidate()
        let fresh = try await demo()
        for complete in held { complete() }
        let result = try await roundTrip(using: fresh.bridge)
        XCTAssertEqual(result.text, "你好")
        fresh.bridge.invalidate()
    }

    func testUnfinishedExecutionsBoundNewDocumentAndRejectMalformedPayload() async throws {
        let bridge = try makeEchoBridge()
        var replies: [CheckedContinuation<Void, Never>] = []
        var count = 0
        defer {
            bridge.invalidate()
            for reply in replies { reply.resume() }
        }
        try bridge.register("native.hold", input: BridgeNull.self, output: BridgeNull.self) { value in
            count += 1
            await withCheckedContinuation { replies.append($0) }
            return value
        }
        let submit = """
            window.request=idx=>{const id="00000000-0000-4000-8000-"+String(idx).padStart(12,"0");
              return JSON.stringify({v:1,kind:"call",id,name:"native.hold",document:JavascriptBridge._documentID,
                session:JavascriptBridge._sessionID,payload:null})};
            window.raw=async text=>JSON.parse(await webkit.messageHandlers[\"\(bridge.channelName)\"].postMessage(text));
            """
        load(bridge)
        try await wait { bridge.state == .ready }
        let malformed = try await js(
            bridge.webView,
            submit + """
                return (await raw(request(0).replace('"payload":null','"payload":{"a":1,"\\\\u0061":2}'))).error.code
                """)
        XCTAssertEqual(malformed, "invalidMessage")
        XCTAssertEqual(count, 0)
        try await js(bridge.webView, "window.batch=Array.from({length:32},(_,idx)=>raw(request(idx)))")
        try await wait { count == 32 }
        let before = bridge.generation
        load(bridge, "/b")
        try await wait { bridge.generation > before && bridge.state == .ready }
        let busy = try await js(bridge.webView, submit + "return (await raw(request(0))).error.code")
        XCTAssertEqual(busy, "busy")
        XCTAssertEqual(count, 32)
        replies.removeLast().resume()
        let pending = Task { try await js(bridge.webView, "return String((await raw(request(0))).ok)") }
        try await wait { count == 33 }
        replies.removeLast().resume()
        let result = try await pending.value
        XCTAssertEqual(result, "true")
    }
}
