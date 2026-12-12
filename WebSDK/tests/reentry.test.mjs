import assert from "node:assert/strict"
import { getEventListeners } from "node:events"
import test from "node:test"
import ts from "typescript"
import { host, ok, other, read, session, tick } from "./host.mjs"

test("读取 options.signal 前固定会话，getter 内退役不能改投或改写原因", async () => {
  const env = host()
  await env.activate()
  const call = env.bridge.call("native.echo", null, {
    get signal() {
      env.retire()
      env.hide()
      env.activate(2, other)
    }
  })
  await assert.rejects(call, { code: "invalidated" })
  assert.equal(await env.activate(2, other), env.bridge._documentID)
  assert.equal(await env.bridge.call("native.echo", true), true)
  assert.deepEqual(env.sent.filter(item => item.kind === "call").map(item => item.session), [other])
})

test("业务 signal 的读取、订阅与解除可重入，取消或退役后不投递", async () => {
  for (const stage of ["aborted", "add", "abort", "throw"]) {
    const env = host()
    await env.activate()
    let removed = 0, aborted = false
    const signal = {
      get aborted() {
        if (stage === "aborted") env.hide()
        return aborted
      },
      addEventListener(name, abort) {
        if (stage === "add") env.retire()
        if (stage === "abort") {
          aborted = true
          abort()
        }
        if (stage === "throw") throw new Error()
      },
      removeEventListener() {
        removed++
        throw new Error()
      }
    }
    const code = { aborted: "navigationChanged", add: "invalidated", abort: "cancelled", throw: "invalidPayload" }[stage]
    await assert.rejects(env.bridge.call("native.echo", null, { signal }), { code })
    assert.equal(env.sent.length, 1, stage)
    assert.equal(removed, stage === "aborted" ? 0 : 1)
    assert.equal(env.timers.size, 0)
  }
})

test("共享信号按真实状态中止，单独派发事件不消耗监听，结束时解除订阅", async () => {
  for (const mode of ["normal", "stopped", "synthetic", "syntheticThenAbort"]) {
    let release
    const env = host(packet => {
      if (packet.kind === "ready") return ok({ capabilities: ["cancel"] })
      return packet.kind === "call" ? new Promise(resolve => { release = resolve }) : ok(null)
    })
    await env.activate()
    const controller = new AbortController()
    const { signal } = controller
    if (mode === "stopped") signal.addEventListener("abort", event => event.stopImmediatePropagation())
    const initial = getEventListeners(signal, "abort")
    const result = env.bridge.call("native.wait", null, { signal }).catch(error => error.code)
    if (mode.startsWith("synthetic")) signal.dispatchEvent(new Event("abort"))
    assert.equal(getEventListeners(signal, "abort").length, initial.length + 1)
    if (mode !== "synthetic") controller.abort()
    assert.equal(env.sent.length, mode === "normal" || mode === "syntheticThenAbort" ? 3 : 2)
    release(ok("delivered"))
    assert.equal(await result, signal.aborted ? "cancelled" : "delivered", mode)
    assert.deepEqual(getEventListeners(signal, "abort"), initial)
    controller.abort()
    env.advance(10000)
    const controls = env.sent.filter(packet => packet.kind === "cancel")
    assert.deepEqual(controls.map(packet => packet.id), mode === "synthetic" ? [] : [env.sent[1].id])
    assert.equal(env.timers.size, 0)
    assert.equal(env.bridge._sessionID, session)
  }
})

test("支持独立跟随的信号即使传播受阻也能在回复前取消共享的两次等待", async () => {
  const env = host(packet => packet.kind === "ready" ? ok({ capabilities: ["cancel"] }) : new Promise(() => {}))
  env.run("constructor => { window.AbortSignal = constructor }")(AbortSignal)
  await env.activate()
  const controller = new AbortController()
  const { signal } = controller
  signal.addEventListener("abort", event => event.stopImmediatePropagation())
  const results = [1, 2].map(value => env.bridge.call("native.wait", value, { signal }).catch(error => error.code))
  controller.abort()
  await tick()
  assert.equal(env.timers.size, 0)
  assert.deepEqual(await Promise.all(results), ["cancelled", "cancelled"])
  assert.deepEqual(env.sent.map(packet => packet.kind), ["ready", "call", "call", "cancel"])
})

test("无独立跟随时，传播受阻的中止在到期、解析回复和收到错误时优先且只通知一次", async () => {
  for (const stage of ["timer", "deadline", "parse", "error", "disconnect"]) {
    const controller = new AbortController()
    const { signal } = controller
    signal.addEventListener("abort", event => event.stopImmediatePropagation())
    let release, disconnect
    const env = host(packet => {
      if (packet.kind === "ready") return ok({ capabilities: ["cancel"] })
      return packet.kind === "call" ? new Promise((resolve, reject) => {
        release = resolve
        disconnect = reject
      }) : ok(null)
    })
    await env.activate()
    const result = env.bridge.call("native.wait", null, { signal })
    if (stage === "parse") {
      env.run(`abort => {
        const parse = JSON.parse
        JSON.parse = text => { JSON.parse = parse; abort(); return parse(text) }
      }`)(() => controller.abort())
    } else controller.abort()
    if (stage === "timer" || stage === "deadline") env.advance(10000, stage === "timer")
    if (stage === "timer") await assert.rejects(result, { code: "cancelled" })
    if (stage === "disconnect") disconnect(new Error())
    else release(stage === "error" ? '{"v":1,"ok":false,"error":{"code":"handlerFailed","message":""}}' : ok(true))
    await assert.rejects(result, { code: "cancelled" })
    await tick()
    assert.equal(getEventListeners(signal, "abort").length, 1)
    assert.equal(env.timers.size, 0)
    assert.deepEqual(env.sent.map(packet => packet.kind), ["ready", "call", "cancel"])
    assert.equal(env.sent[2].id, env.sent[1].id)
    assert.equal(env.bridge._sessionID, stage === "disconnect" ? null : session)
  }
})

test("直接监听受阻时，断联逐笔核对共享信号，拒绝顺序和控制槽不改变结果", async () => {
  for (const mode of ["forward", "reverse", "occupied", "disconnectFirst"]) {
    const pending = []
    let releaseControl
    const env = host(packet => {
      if (packet.kind === "ready") return ok({ capabilities: ["cancel"] })
      if (packet.kind === "call") return new Promise((_, reject) => pending.push(reject))
      return new Promise(resolve => { releaseControl = resolve })
    })
    await env.activate()
    const controller = new AbortController()
    const { signal } = controller
    signal.addEventListener("abort", event => event.stopImmediatePropagation())
    const initial = getEventListeners(signal, "abort")
    const submit = (label, signal) => env.bridge.call("native.wait", label, { signal }).catch(error => error.code)
    const unrelated = new AbortController()
    const results = [submit(1, signal), submit(2, signal), submit(3, unrelated.signal)]
    assert.equal(pending.length, 3)
    assert.equal(getEventListeners(signal, "abort").length, initial.length + 2)
    const calls = env.sent.filter(packet => packet.kind === "call")
    const first = mode === "reverse" ? 1 : 0
    if (mode === "occupied") unrelated.abort()
    if (mode !== "disconnectFirst") controller.abort()
    await tick()
    assert.equal(env.timers.size, mode === "occupied" ? 2 : 3)
    assert.equal(env.bridge._sessionID, session)
    pending[first](Error("closed"))
    pending[1 - first](Error("closed"))
    await tick()
    assert.equal(env.bridge._sessionID, null)
    assert.equal(env.timers.size, 0)
    assert.deepEqual(getEventListeners(signal, "abort"), initial)
    assert.equal(getEventListeners(unrelated.signal, "abort").length, 0)
    controller.abort()
    unrelated.abort()
    pending[2](Error("late"))
    releaseControl?.(ok(null))
    const shared = mode === "disconnectFirst" ? "transportError" : "cancelled"
    assert.deepEqual(await Promise.all(results), [shared, shared, mode === "occupied" ? "cancelled" : "transportError"])
    await tick()
    const controls = env.sent.filter(packet => packet.kind === "cancel")
    const expected = mode === "disconnectFirst" ? [] : [calls[mode === "occupied" ? 2 : first].id]
    assert.deepEqual(controls.map(packet => packet.id), expected)
    await assert.rejects(env.bridge.ready(), { code: "transportError" })
  }
})

test("断联批量读取中止状态时重入恢复，旧回调不触及新驻留", async () => {
  const pending = []
  const env = host(packet => {
    if (packet.kind === "ready") return ok({ capabilities: ["cancel"] })
    if (packet.session === other) return ok(packet.payload)
    return new Promise((_, reject) => pending.push(reject))
  })
  await env.activate()
  let armed = false, listener, restored, removed = 0
  const signal = {
    get aborted() {
      if (!armed) return false
      listener()
      env.hide()
      restored = env.activate(2, other)
      return true
    },
    addEventListener(_, callback) { listener = callback },
    removeEventListener(_, callback) {
      removed++
      callback()
    }
  }
  const first = env.bridge.call("native.wait", 1).catch(error => error.code)
  const second = env.bridge.call("native.wait", 2, { signal }).catch(error => error.code)
  const third = env.bridge.call("native.wait", 3).catch(error => error.code)
  armed = true
  pending[0](Error("closed"))
  assert.deepEqual(await Promise.all([first, second, third]), ["transportError", "cancelled", "transportError"])
  assert.equal(await restored, env.bridge._documentID)
  listener()
  pending[1](Error("late"))
  pending[2](Error("late"))
  await tick()
  assert.equal(removed, 1)
  assert.deepEqual(env.sent.map(packet => packet.kind), ["ready", "call", "call", "call", "ready"])
  assert.equal(env.bridge._sessionID, other)
  assert.equal(await env.bridge.call("native.echo", 4), 4)
  assert.equal(env.timers.size, 0)
})

test("完成、事件或超时读取中止状态时同步退役，旧等待不得重写结果或取消新会话", async () => {
  for (const stage of ["reply", "abort", "timer"]) {
    const env = host()
    await env.activate()
    let armed = false, listener, restored, removed = 0
    const signal = {
      get aborted() {
        if (!armed) return false
        listener()
        env.retire()
        env.hide()
        restored = env.activate(2, other)
        return true
      },
      addEventListener(_, callback) { listener = callback },
      removeEventListener(_, callback) {
        removed++
        callback()
      }
    }
    const result = env.bridge.call("native.echo", true, { signal })
    armed = true
    if (stage === "abort") listener()
    if (stage === "timer") env.advance(10000)
    await assert.rejects(result, { code: "invalidated" })
    assert.equal(await restored, env.bridge._documentID)
    assert.equal(removed, 1)
    assert.equal(env.timers.size, 0)
    assert.deepEqual(env.sent.map(packet => packet.kind), ["ready", "call", "ready"])
    assert.equal(env.bridge._sessionID, other)
  }
})

test("编码代理和获取 postMessage 时再次核对会话、取消及绝对期限", async () => {
  for (const stage of ["encode", "channel"]) {
    for (const code of ["navigationChanged", "cancelled", "timedOut"]) {
      const env = host()
      await env.activate()
      const controller = new AbortController()
      const interrupt = () => {
        if (code === "navigationChanged") env.hide()
        if (code === "cancelled") controller.abort()
        if (code === "timedOut") env.advance(10000, false)
      }
      let payload = null
      if (stage === "encode") {
        payload = new Proxy(Object.create(null), { ownKeys() { interrupt(); return [] } })
      } else {
        const send = env.channel.postMessage
        Object.defineProperty(env.channel, "postMessage", { get() { interrupt(); return send } })
      }
      await assert.rejects(env.bridge.call("native.echo", payload, { signal: controller.signal }), { code })
      assert.equal(env.sent.length, 1, `${stage} ${code}`)
      assert.equal(env.timers.size, 0)
    }
  }
})

test("同步传输重入共享激活和确认，业务投递内取消只通知一次", async () => {
  const controller = new AbortController()
  let nested
  const env = host(request => {
    if (request.kind === "ready") {
      nested = env.activate()
      return ok({ capabilities: ["cancel"] })
    }
    if (request.kind === "confirm") nested = env.bridge.ready()
    if (request.kind === "call") controller.abort()
    return ok(null)
  })
  const activation = env.activate()
  assert.equal(activation, nested)
  await activation
  const confirmation = env.bridge.ready()
  assert.equal(confirmation, nested)
  await confirmation
  await assert.rejects(env.bridge.call("native.echo", null, { signal: controller.signal }), { code: "cancelled" })
  assert.deepEqual(env.sent.map(item => item.kind), ["ready", "confirm", "call", "cancel"])
  assert.equal(env.sent[2].id, env.sent[3].id)
})

test("网页方法取得 signal 时已退役或到期，处理器进入次数为零", async () => {
  for (const code of ["invalidated", "timedOut"]) {
    const env = host()
    await env.activate()
    let calls = 0
    env.bridge.register("web.echo", () => ++calls)
    const controller = env.run("new AbortController()")
    const interrupt = () => code === "invalidated" ? env.retire() : env.advance(10000, false)
    env.run("globalThis.AbortController = class { constructor() { return globalThis.makeController() } }")
    env.run("fn => globalThis.makeController = fn")(() => ({
      get signal() { interrupt(); return controller.signal },
      abort() { controller.abort() }
    }))
    const result = await env.receive("null")
    assert.equal(calls, 0)
    assert.equal(result.error.code, code)
    assert.ok(controller.signal.aborted)
    assert.equal(env.timers.size, 0)
  }
})

test("事件逐次复核执行身份，首个监听退役、换页、取消或超时即停止", async () => {
  for (const code of ["invalidated", "navigationChanged", "cancelled", "timedOut"]) {
    const env = host()
    await env.activate()
    let count = 0
    env.bridge.on("app.notice", () => {
      if (code === "invalidated") env.retire()
      if (code === "navigationChanged") {
        env.hide()
        env.activate(2, other)
      }
      if (code === "cancelled") env.receive("null", "cancel")
      if (code === "timedOut") env.advance(10000, false)
    })
    env.bridge.on("app.notice", () => count++)
    const result = await env.receive("null", "event", "app.notice")
    assert.equal(count, 0, code)
    assert.equal(result.error.code, code)
  }
})

test("pagehide 先固定旧驻留，业务中止内同步恢复不被外层清理覆盖", async () => {
  const env = host()
  await env.activate()
  const cancelled = []
  const releases = []
  let restored
  env.bridge.register("web.echo", (value, { signal }) => new Promise(resolve => {
    releases.push(resolve)
    signal.onabort = () => {
      cancelled.push(value)
      if (value === 1) {
        env.show()
        restored = env.activate(2, other)
      }
    }
  }))
  const first = env.receive("1")
  const second = env.receive("2", "call", "web.echo", session)
  env.hide()
  assert.equal(await restored, env.bridge._documentID)
  assert.equal((await first).error.code, "navigationChanged")
  assert.equal((await second).error.code, "navigationChanged")
  assert.deepEqual(cancelled, [1, 2])
  env.show()
  assert.equal(await env.bridge.call("native.echo", 3), 3)
  for (const release of releases) release(null)
  await tick()
  assert.equal(env.bridge._sessionID, other)
  assert.equal(env.timers.size, 0)
})

test("同步业务抛出的外部错误和返回的非 Promise 不能触发隐式 getter", async () => {
  const env = host()
  await env.activate()
  env.run(`
    var getters = 0
    class Business {
      get then() { getters++; return resolve => resolve(7) }
    }
    JavascriptBridge.register("web.throw", () => { throw { get code() { getters++; return "timedOut" } } })
    JavascriptBridge.register("web.value", () => new Business())
    JavascriptBridge.on("app.notice", () => ({ get then() { getters++; return null } }))
  `)
  assert.equal((await env.receive("null", "call", "web.throw")).error.code, "handlerFailed")
  assert.equal((await env.receive("null", "call", "web.value")).error?.code, "invalidPayload")
  assert.equal((await env.receive("null", "event", "app.notice")).ok, true)
  assert.equal(env.run("getters"), 0)
})

function nativeCall(env) {
  return JSON.stringify({
    v: 1, kind: "call", name: "web.echo", payload: null, id: other, document: env.bridge._documentID, session
  })
}

test("确认到期后原生实际投递模板首次即返回裸 null，与定时器先后无关", async () => {
  const source = read("../../Sources/JavascriptBridgeKit/WebKit/PageTransport.swift")
  const template = name => source.split(`static let ${name} = """`)[1].split('"""')[0]
  const delivery = template("delivery").replace("\\(lookup)", template("lookup"))
  for (const fired of [false, true]) {
    const env = host(packet => packet.kind === "ready" ? ok({ capabilities: [] }) : new Promise(() => {}))
    await env.activate()
    let entered = 0
    env.bridge.register("web.echo", () => ++entered)
    env.run('globalThis.location = { protocol: "https:", origin: "https://shop.example" }')
    const invoke = env.run(`(async (slot, stamp, expectedOrigin, session, documentID, wire) => {${delivery}})`)
    const wire = nativeCall(env)
    const deliver = () => invoke("__jbk_test", "test-owner", "https://shop.example", session, env.bridge._documentID, wire)
    const check = env.bridge.ready().catch(error => error.code)
    env.advance(10000, fired)
    assert.equal(await deliver(), null)
    assert.equal(await deliver(), null)
    assert.equal(await check, "timedOut")
    assert.equal(entered, 0)
  }
})

test("确认先于业务到期，定时器前后到达的成功回复均不能兑现", async () => {
  for (const fired of [false, true]) {
    let release
    const env = host(packet => {
      if (packet.kind === "ready") return ok({ capabilities: [] })
      if (packet.kind === "call") return new Promise(resolve => { release = resolve })
      return new Promise(() => {})
    })
    await env.activate()
    const check = env.bridge.ready().catch(error => error.code)
    env.advance(1000, false)
    const result = env.bridge.call("native.echo", 7).catch(error => error.code)
    env.advance(9001, fired)
    release(ok(7))
    assert.equal(await result, "timedOut")
    assert.equal(await check, "timedOut")
    assert.equal(env.bridge._sessionID, null)
    await assert.rejects(env.bridge.call("native.echo", 8), { code: "timedOut" })
  }
})

for (const [label, reply, expected] of [
  ["成功", ok(7), "timedOut"],
  ["业务失败", JSON.stringify({ v: 1, ok: false, error: { code: "methodNotFound", message: "" } }), "timedOut"],
  ["格式错误", JSON.stringify({ v: 1, ok: false }), "timedOut"],
  ["明确退役", JSON.stringify({ v: 1, ok: false, retired: true, error: { code: "invalidated", message: "" } }), "invalidated"]
]) {
  test(`解析${label}回复期间跨过确认期限，保留最先确定的退役原因`, async () => {
    const env = host(packet => {
      if (packet.kind === "ready") return ok({ capabilities: [] })
      return packet.kind === "call" ? reply : new Promise(() => {})
    })
    await env.activate()
    let confirmation
    const check = env.bridge.ready().catch(error => { confirmation = error.code })
    env.advance(1000, false)
    const result = env.bridge.call("native.echo", 7)
    env.run(`advance => {
      const parse = JSON.parse
      JSON.parse = text => {
        JSON.parse = parse
        advance()
        return parse(text)
      }
    }`)(() => env.advance(9000, false))
    await assert.rejects(result, { code: expected })
    await tick()
    assert.equal(confirmation, expected)
    assert.equal(env.bridge._sessionID, null)
    await check
  })
}

test("读取会话标识触发退役时，中止回调同步恢复也不向旧投递暴露新会话", async () => {
  const env = host()
  await env.activate()
  let restored
  env.bridge.register("web.echo", (_, { signal }) => new Promise(resolve => {
    signal.onabort = () => {
      env.hide()
      restored = env.activate(2, other)
      resolve(null)
    }
  }))
  const business = env.receive("null")
  const check = env.bridge.ready().catch(error => error.code)
  await Promise.resolve()
  env.advance(10000, false)
  assert.equal(env.bridge._sessionID, null)
  assert.equal(env.bridge._sessionID, other)
  assert.equal(await check, "timedOut")
  assert.equal((await business).error.code, "timedOut")
  assert.equal(await restored, env.bridge._documentID)
  assert.equal(await env.bridge.call("native.echo", 8), 8)
})

test("单次业务到期保留会话并允许后续调用", async () => {
  const env = host(packet => {
    if (packet.kind === "ready") return ok({ capabilities: [] })
    return packet.payload === 7 ? new Promise(() => {}) : ok(packet.payload)
  })
  await env.activate()
  const business = env.bridge.call("native.echo", 7)
  env.advance(10000)
  await assert.rejects(business, { code: "timedOut" })
  assert.equal(env.bridge._sessionID, session)
  assert.equal(await env.bridge.call("native.echo", 8), 8)
})

test("库存示例旧挂载在 pagehide 清理时保留已交接的同名处理器", async () => {
  const source = read("../types/README.md").match(/```ts\n([\s\S]*?)```/)[1]
  const { outputText } = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
  })
  const env = host()
  const page = Object.assign(new EventTarget(), { JavascriptBridge: env.bridge })
  const elements = { "#quantity": {}, "#status": {}, "#reload": new EventTarget() }
  const run = env.run(`(exports, window, document) => {${outputText}}`)
  run({}, page, { querySelector: name => elements[name] })
  await env.activate()
  await tick()
  assert.equal((await env.receive("7")).value, 7)
  env.bridge.unregister("web.echo")
  env.bridge.register("web.echo", () => 8)
  assert.equal((await env.receive("7")).value, 8)
  env.hide()
  page.dispatchEvent(new Event("pagehide"))
  assert.equal(elements["#reload"].disabled, true)
  await env.activate(2, other)
  assert.equal((await env.receive("7")).value, 8)
})

test("确认到期即使定时器尚未调度也禁止业务入站和出站", async () => {
  const env = host(packet => packet.kind === "ready" ? ok({ capabilities: [] }) : new Promise(() => {}))
  await env.activate()
  let calls = 0
  env.bridge.register("web.echo", () => ++calls)
  const check = env.bridge.ready()
  env.advance(10000, false)
  assert.equal(JSON.parse(await env.bridge._receive(nativeCall(env))).error.code, "timedOut")
  await assert.rejects(check, { code: "timedOut" })
  await assert.rejects(env.bridge.call("native.echo", false), { code: "timedOut" })
  assert.equal(calls, 0)
  assert.deepEqual(env.sent.map(item => item.kind), ["ready", "confirm"])
})

test("中止回调内投递原会话、迟到的超时回调和旧回复均不能再次进入业务", async () => {
  const env = host()
  await env.activate()
  let late, calls = 0
  env.bridge.register("web.echo", (_, { signal }) => new Promise(resolve => {
    calls++
    const old = JSON.stringify({
      v: 1, kind: "call", session, document: env.bridge._documentID, name: "web.echo", id: session, payload: null
    })
    signal.onabort = () => {
      late = env.bridge._receive(old)
      resolve(null)
    }
  }))
  const pending = env.receive("null")
  const [timer] = env.timers.values()
  await env.retire()
  assert.equal((await pending).error.code, "invalidated")
  assert.equal(JSON.parse(await late).error.code, "navigationChanged")
  env.hide()
  await env.activate(2, other)
  timer.fn()
  await tick()
  assert.equal(env.bridge._sessionID, other)
  assert.equal(calls, 1)
})

test("传输同步退役之后抛错不覆盖终因，重入握手仍按物理占位拒绝", async () => {
  let reactivated
  const env = host(packet => {
    if (packet.generation === 1) {
      env.retire()
      env.hide()
      reactivated = env.activate(2, other)
      throw Error()
    }
    return ok({ capabilities: [] })
  })
  const original = env.activate()
  assert.equal(await original, "invalidated")
  assert.equal(await reactivated, "busy")
  assert.equal(env.bridge._sessionID, null)
  assert.equal(env.sent.length, 1)
  env.hide()
  assert.equal(await env.activate(3, session), env.bridge._documentID)
})
