import test from "node:test"
import assert from "node:assert/strict"
import vm from "node:vm"
import { validator, validateEnvelope } from "../contract-validator.mjs"
import { host, ok, other, read, session, tick } from "./host.mjs"

const vectors = JSON.parse(read("../../Tests/JavascriptBridgeKitTests/Fixtures/v1.json"))

test("五个公开方法与冻结的同名属性", () => {
  const env = host()
  assert.equal(env.run("Object.keys(JavascriptBridge).filter(n=>!n.startsWith('_')).sort().join(',')"),
    "call,on,ready,register,unregister")
  assert.equal(env.run("Reflect.set(window, 'JavascriptBridge', {})"), false)
  assert.equal(env.run("Object.isFrozen(JavascriptBridge) && JavascriptBridge === window.__jbk_test"), true)
})

test("正式离线页在普通浏览器的首次注册之前降级", () => {
  const elements = new Map()
  const context = vm.createContext({ URL, location: { href: "https://example.test/" }, document: {
    querySelector(key) { if (!elements.has(key)) elements.set(key, {}); return elements.get(key) },
    querySelectorAll() { return [] }
  } })
  vm.runInContext("globalThis.window=globalThis", context)
  vm.runInContext(read("../../Examples/BridgeDemo/App/Web/index.html").match(/<script>([\s\S]*?)<\/script>/)[1], context)
  assert.equal(elements.get("#status").textContent, "此页面需要 App")
})

test("拒绝页分别展示主文档授权和本地 notReady，未向宿主投递业务", async () => {
  const source = read("../../Examples/BridgeDemo/App/Web/denied.html").match(/<script>([\s\S]*?)<\/script>/)[1]
  for (const early of [true, false]) {
    const env = host()
    const elements = { "#reason": {}, "#calls": {}, "#attempt": {} }
    const snapshot = () => env.run('window.hostDenial = { code: "forbiddenOrigin", count: 0 }')
    if (early) snapshot()
    let notify
    const run = env.run(`(document, addEventListener) => {${source}}`)
    run({ querySelector: key => elements[key] }, (name, handler) => {
      if (name === "host-denial") notify = handler
    })
    await tick()
    assert.equal(elements["#attempt"].textContent, "业务调用未发送 · notReady")
    assert.deepEqual(env.sent, [])
    if (!early) {
      snapshot()
      notify()
    }
    assert.equal(elements["#reason"].textContent, "主文档来源被拒 · forbiddenOrigin")
    assert.equal(elements["#calls"].textContent, "来源检查时原生业务进入 0 次")
  }
})

test("两端共用原始 wire，非法输入不执行业务", async () => {
  const env = host()
  await env.activate()
  env.run('var calls=0; JavascriptBridge.register("web.echo", value => { calls++; return value })')
  for (const fixture of vectors) {
    const before = env.run("calls")
    const raw = fixture.raw ?? String.fromCharCode(...fixture.units)
    const result = await env.receive(raw)
    if (fixture.error) {
      assert.equal(result.error.code, fixture.error, fixture.raw)
      assert.equal(env.run("calls"), before)
    } else assert.deepEqual(result.value, JSON.parse(fixture.normalized), fixture.raw)
  }
})

test("激活共享结果，迟到确认与迟到错误不能复活旧代", async () => {
  let complete
  const env = host(() => new Promise(resolve => { complete = resolve }))
  const first = env.activate()
  assert.equal(env.activate(), first)
  const ready = env.bridge.ready()
  env.advance(10001, false)
  complete(ok({ capabilities: [] }))
  assert.equal(await first, "timedOut")
  await assert.rejects(ready, { code: "timedOut" })
  assert.equal(await env.activate(), "navigationChanged")
  env.hide()
  const second = env.activate(2, other)
  env.hide()
  assert.equal(await second, "navigationChanged")
  const blocked = await env.activate(3, session)
  assert.equal(blocked, "busy")
  complete(ok({ capabilities: [] }))
  await tick()
  env.hide()
  const fourth = env.activate(4, other)
  complete(ok({ capabilities: [] }))
  assert.equal(await fourth, env.bridge._documentID)
  assert.equal((await env.receive("null", "event")).error.code, "unsupportedFeature")
})

test("超时、取消及 pagehide 先结算回复，ID 直到业务退出才能复用", async () => {
  const env = host()
  await env.activate()
  env.run('var release, calls=0, aborted=0; JavascriptBridge.register("web.echo", (_, {signal}) => { calls++; signal.onabort=()=>aborted++; return new Promise(resolve => release=resolve) })')
  const first = env.receive("null")
  env.advance(10000)
  assert.equal((await first).error.code, "timedOut")
  assert.equal((await env.receive("null")).error.code, "duplicateRequest")
  assert.equal(env.run("calls"), 1)
  env.run("release(null)")
  await tick()
  const second = env.receive("null")
  assert.equal((await env.receive("null", "cancel")).value, null)
  assert.equal((await second).error.code, "cancelled")
  env.run("release(null)")
  await tick()
  const third = env.receive("null")
  env.hide()
  assert.equal((await third).error.code, "navigationChanged")
  assert.equal(env.run("aborted"), 3)
})

test("业务、取消、握手各自受物理容量限制", async () => {
  const physical = []
  const env = host(request => request.kind === "ready" ? ok({ capabilities: ["cancel"] }) :
    new Promise(resolve => physical.push(resolve)))
  await env.activate()
  const aborted = new AbortController()
  aborted.abort()
  await assert.rejects(env.bridge.call("native.echo", null, {signal:aborted.signal}), {code:"cancelled"})
  const controllers = Array.from({length:32}, () => new AbortController())
  const waits = controllers.map(controller => env.bridge.call("native.echo", null, {signal:controller.signal})
    .catch(error => error.code))
  await assert.rejects(env.bridge.call("native.echo", null), {code:"busy"})
  for (const controller of controllers) controller.abort()
  assert.ok((await Promise.all(waits)).every(code => code === "cancelled"))
  assert.equal(env.sent.filter(request => request.kind === "cancel").length, 1)
  env.hide()
  await env.activate(2, other)
  await assert.rejects(env.bridge.call("native.echo", null), {code:"busy"})
  physical[0](ok(null))
  await tick()
  const next = env.bridge.call("native.echo", null)
  physical.at(-1)(ok(false))
  assert.equal(await next, false)
})

test("事件隔离异常，撤销单次监听，发出前检查 JSON", async () => {
  const env = host()
  await env.activate()
  env.run(`var calls=0; const sdk=JavascriptBridge;
    sdk.on("app.notice", () => { throw Error() }); sdk.on("app.notice", async () => { throw Error() });
    const off=sdk.on("app.notice", () => calls++); sdk.on("app.notice", () => calls++)`)
  assert.equal((await env.receive("null", "event", "app.notice")).value, null)
  env.run("off();off()")
  await env.receive("null", "event", "app.notice")
  assert.equal(env.run("calls"), 3)
  for (const input of ["undefined", "NaN", "Infinity", "1n", "new Date()", "[,]", "Symbol()", "({fn(){}})", "({ get a(){return 1} })"]) {
    await assert.rejects(env.run(`sdk.call("native.echo", ${input})`), {code:"invalidPayload"})
  }
  assert.equal(env.sent.length, 1)
  await tick()
})

test("机器契约核对实际请求、结果和双向 echo 示例", async () => {
  const envelope = validateEnvelope
  const echo = JSON.parse(read("../../Contracts/v1/echo.json"))
  const env = host()
  await env.activate()
  await env.bridge.ready()
  env.run(`JavascriptBridge.register("web.echo",value=>value)`)
  const nativeResult = await env.run(`JavascriptBridge.call("native.echo",${JSON.stringify(echo.example.input)})`)
  const webResult = await env.receive(JSON.stringify(echo.example.input))
  for (const request of env.sent) assert.ok(envelope(request), JSON.stringify(envelope.errors))
  assert.ok(envelope(webResult))
  assert.ok(validator.validate(echo.outputSchema, nativeResult))
  assert.deepEqual(webResult.value, echo.example.output)
  assert.ok(envelope(await env.receive("null","call","web.missing")))
  assert.equal(envelope({v:1,ok:true}),false)
  assert.equal(envelope({...env.sent[0],generation:1.5}),false)
})

test("驻留首次等待超时保持原因，恢复支持 pageshow 与激活的两种顺序", async () => {
  const env = host()
  const first = env.bridge.ready()
  env.advance(10000)
  await assert.rejects(first, {code:"timedOut"})
  await assert.rejects(env.bridge.ready(), {code:"timedOut"})
  assert.equal(await env.activate(), "timedOut")
  assert.equal(env.sent.length, 0)
  env.hide()
  env.show()
  const restored = env.bridge.ready()
  await env.activate(2, other)
  assert.deepEqual(Array.from((await restored).capabilities), ["cancel","events"])
  env.hide()
  const activating = env.activate(3, session)
  env.show()
  await env.bridge.ready()
  assert.equal(await activating, env.bridge._documentID)
})

async function checkRestoration(eventOwner) {
  const shadow = `
    const purchase = { type: "purchase" }
    Object.defineProperty(window, "event", { value: purchase, writable: true, configurable: true })
  `
  for (const order of ["show", "activating", "ready"]) {
    const env = host(undefined, `
      ${eventOwner === "host" ? shadow : ""}
      const waits = new Map()
      const replies = []
      function observe(label, capture) {
        addEventListener("pageshow", event => {
          if (!event.persisted) return
          const wait = JavascriptBridge.ready()
          waits.set(label, wait)
          replies.push(wait.then(() => JavascriptBridge.call("native.echo", label)).catch(error => error.code))
        }, capture)
      }
      observe("hostCapture", true)
      observe("host", false)
    `)
    if (eventOwner === "page") env.run(shadow)
    env.run('observe("capture", true); observe("business", false)')
    const listeners = env.listenerCount("pageshow")
    await env.activate()
    const previous = env.bridge.call("native.echo", "old")
    env.hide()
    const isolated = env.bridge.ready()
    let activation
    if (order !== "show") activation = env.activate(2, other)
    if (order === "ready") await activation
    env.show()
    const waits = env.run("waits")
    assert.deepEqual([...waits.keys()], ["hostCapture", "capture", "host", "business"])
    const deferred = eventOwner === "host" && order === "show"
    assert.equal(new Set(waits.values()).size, deferred ? 2 : 1)
    assert.equal(new Set([...waits.values()].slice(1)).size, 1)
    if (order === "show") activation = env.activate(2, other)
    await assert.rejects(previous, { code: "navigationChanged" })
    await assert.rejects(isolated, { code: "navigationChanged" })
    assert.equal(await activation, env.bridge._documentID)
    assert.equal(new Set(await Promise.all(waits.values())).size, 1)
    assert.deepEqual(await Promise.all(env.run("replies")), [...waits.keys()])
    const deliveries = deferred ? ["capture", "host", "business", "hostCapture"] : [...waits.keys()]
    assert.deepEqual(env.sent.filter(item => item.kind === "call" && item.session === other)
      .map(item => item.payload), deliveries)
    if (eventOwner) assert.equal(env.run('window.event === purchase && event.type'), "purchase")
    assert.deepEqual(env.sent.filter(item => item.kind === "ready").map(item => item.generation), [1, 2])
    assert.equal(env.sent.filter(item => item.kind === "confirm").length, order === "ready" ? 1 : 0)
    assert.equal(await env.bridge.call("native.echo", "new"), "new")
    assert.equal(env.sent.at(-1).session, other)
    assert.equal(env.listenerCount("pageshow"), listeners)
    assert.equal(env.timers.size, 0)
  }
}

test("恢复监听按捕获与注册顺序执行，宿主先注册也只等待一次新握手", () => checkRestoration())
test("网页遮蔽 window.event 后四个监听仍共享新握手，隐藏期调用独立结束", () => checkRestoration("page"))
test("宿主在安装前遮蔽 window.event，恢复与同轮隐藏调用按派发阶段区分", () => checkRestoration("host"))

test("隐藏期调用和非缓存 pageshow 不启动等待，也不覆盖退役原因", async () => {
  const env = host()
  await env.activate()
  await env.retire()
  env.hide()
  env.show(false)
  await assert.rejects(env.bridge.ready(), { code: "invalidated" })
  assert.equal(env.bridge._sessionID, null)
  assert.equal(env.activate(), "navigationChanged")
  assert.equal(env.sent.length, 1)
  assert.equal(env.timers.size, 0)
})

test("没有窗口当前事件时，仅同轮持久化 pageshow 能接收更早的等待", async () => {
  const env = host(undefined, `
    delete window.event
    let early
    addEventListener("pageshow", event => {
      if (event.persisted) early = JavascriptBridge.ready()
    }, true)
  `)
  assert.equal(env.run('"event" in window'), false)
  await env.activate()
  env.hide()
  const listeners = env.listenerCount("pageshow")
  const isolated = env.bridge.ready()
  env.advance(0)
  await assert.rejects(isolated, { code: "navigationChanged" })
  assert.equal(env.listenerCount("pageshow"), listeners)
  assert.equal(env.timers.size, 0)
  const hidden = env.bridge.ready()
  env.show(false)
  await env.activate(2, other)
  await assert.rejects(hidden, { code: "navigationChanged" })
  env.hide()
  env.show()
  const later = env.bridge.ready()
  await env.activate(3, session)
  assert.equal(await env.run("early"), await later)
  assert.deepEqual(env.sent.map(packet => packet.kind), ["ready", "ready", "ready"])
  assert.equal(env.listenerCount("pageshow"), listeners)
  assert.equal(env.timers.size, 0)
})

test("确认合并、退役身份与迟到的终态回复按会话隔离", async () => {
  let confirm, business
  const env = host(request => request.kind === "ready" ? ok({capabilities:[]}) :
    new Promise(resolve => { if (request.kind === "confirm") confirm = resolve; else business = resolve }))
  await env.activate()
  const first = env.bridge.ready()
  assert.equal(first, env.bridge.ready())
  assert.equal(env.sent.filter(request => request.kind === "confirm").length, 1)
  confirm(ok(null))
  await first
  const old = env.bridge.call("native.echo", null)
  const retirement = {v:1,kind:"retire",session,document:env.bridge._documentID,generation:1,reason:"invalidated"}
  assert.ok(validateEnvelope(retirement))
  assert.equal(JSON.parse(await env.bridge._receive(JSON.stringify({...retirement,generation:2}))).error.code, "navigationChanged")
  assert.equal(JSON.parse(await env.bridge._receive(JSON.stringify(retirement))).ok, true)
  await assert.rejects(old, {code:"invalidated"})
  await assert.rejects(env.bridge.ready(), {code:"invalidated"})
  env.hide()
  await env.activate(2, other)
  const terminal = JSON.stringify({v:1,ok:false,retired:true,error:{code:"timedOut",message:""}})
  assert.ok(validateEnvelope(JSON.parse(terminal)))
  business(terminal)
  await tick()
  assert.equal(JSON.parse(await env.bridge._receive(JSON.stringify(retirement))).error.code, "navigationChanged")
  const next = env.bridge.ready()
  confirm(terminal)
  await assert.rejects(next, {code:"timedOut"})
  await assert.rejects(env.bridge.call("native.echo",null), {code:"timedOut"})
})

test("确认断联有界，普通业务超时保持会话", async () => {
  const env = host(request => request.kind === "ready" ? ok({capabilities:[]}) : request.kind === "confirm" ?
    new Promise(() => {}) : JSON.stringify({v:1,ok:false,error:{code:"timedOut",message:""}}))
  await env.activate()
  await assert.rejects(env.bridge.call("native.echo",null), {code:"timedOut"})
  assert.equal(env.bridge._sessionID, session)
  const check = env.bridge.ready()
  env.advance(10001)
  await assert.rejects(check, {code:"timedOut"})
  assert.equal(env.bridge._sessionID,null)
  assert.equal(env.sent.filter(request=>request.kind==="confirm").length,1)
})

test("Schema 和公开 SDK 在相同 UTF-8 错误预算边界保留或拒绝原码", async () => {
  let reply
  const env = host(request => request.kind === "ready" ? ok({capabilities:[]}) : JSON.stringify(reply))
  await env.activate()
  const code96 = "错".repeat(32), message256 = "错".repeat(85) + "a"
  for (const [code,message,valid] of [
    [code96,message256,true], [code96+"a",message256,false], [code96,message256+"b",false],
    ["future","a".repeat(100),true], ["future","错".repeat(100),false], ["","",false]
  ]) {
    reply = {v:1,ok:false,error:{code,message}}
    assert.equal(validateEnvelope(reply),valid)
    await assert.rejects(env.bridge.call("native.echo",null), {code:valid ? code : "invalidMessage"})
  }
})

test("畸形和超限的回复在交给调用者前失败", async () => {
  let response
  const env = host(request => request.kind === "ready" ? ok({capabilities:[]}) : response)
  await env.activate()
  for (const [raw, code] of [
    ['{"v":1,"ok":true,"value":{"a":1,"\\u0061":2}}',"invalidMessage"],
    ['{"v":1,"ok":true,"value":1e-400}',"invalidPayload"],
    ['{"v":9,"ok":true,"value":null}',"unsupportedVersion"],
    [ok("x".repeat(65536)),"payloadTooLarge"],
    ['{"v":1,"ok":false,"error":{"message":"未知","code":"future"}}',"future"]
  ]) {
    response = raw
    await assert.rejects(env.bridge.call("native.echo",null),{code})
  }
})

test("冻结文档的新会话仍受未退出执行数限制", async () => {
  const env = host()
  await env.activate()
  env.run('var releases=[],calls=0;JavascriptBridge.register("web.echo",()=>{calls++;return new Promise(r=>releases.push(r))})')
  const id = index => "00000000-0000-4000-8000-" + String(index).padStart(12,"0")
  const pending = Array.from({length:32}, (_, index) => env.receive("null","call","web.echo",id(index)))
  assert.equal((await env.receive("null")).error.code,"busy")
  env.hide()
  assert.ok((await Promise.all(pending)).every(result => result.error.code === "navigationChanged"))
  await env.activate(2,other)
  assert.equal((await env.receive("null")).error.code,"busy")
  env.run("releases.pop()(null)")
  await tick()
  const next = env.receive("null","call","web.echo",id(0))
  env.run("releases.pop()(true)")
  assert.equal((await next).value,true)
  assert.equal(env.run("calls"),33)
  env.run("releases.splice(0).forEach(r=>r(null))")
})
