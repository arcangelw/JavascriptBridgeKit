import assert from "node:assert/strict"
import test from "node:test"
import { validateEnvelope } from "../contract-validator.mjs"
import { host, ok, other, read, session, tick } from "./host.mjs"

const generations = JSON.parse(read("../../Tests/JavascriptBridgeKitTests/Fixtures/call-generation.json"))
const controls = JSON.parse(read("../../Tests/JavascriptBridgeKitTests/Fixtures/control-fields.json"))

async function checkSample(env, request, { fields, valid, error = "invalidMessage" }, value) {
  const packet = { ...request, ...fields }
  assert.equal(validateEnvelope(packet), valid, JSON.stringify(packet))
  const reply = JSON.parse(await env.bridge._receive(JSON.stringify(packet)))
  assert.ok(validateEnvelope(reply))
  assert.equal(reply.ok, valid, JSON.stringify(packet))
  if (valid) assert.equal(reply.value, value)
  else assert.equal(reply.error.code, error, JSON.stringify(packet))
}

test("call 的可选 generation 与 Schema 及原生共享样本一致", async () => {
  const env = host()
  await env.activate()
  let entered = 0
  env.bridge.register("native.hold", value => { entered++; return value })
  assert.equal(await env.bridge.call("native.hold", true), true)
  const request = env.sent.at(-1)
  assert.equal("generation" in request, false)
  for (const sample of generations) {
    const before = entered
    await checkSample(env, request, sample, true)
    assert.equal(entered, before + Number(sample.valid))
  }
})

test("event 在分发前校验可选 generation，非法请求不触发监听器", async () => {
  const env = host()
  await env.activate()
  const request = {
    v: 1, kind: "event", session, document: env.bridge._documentID, id: other, name: "app.notice", payload: true
  }
  const received = []
  env.bridge.on(request.name, value => received.push(value))
  for (const sample of generations) {
    const before = received.length
    await checkSample(env, request, sample, null)
    assert.deepEqual(received.slice(before), sample.valid ? [true] : [])
  }
})

test("ready 和 confirm 的最小报文和附加字段符合 Swift 共用的 Schema 样本", async () => {
  const env = host()
  await env.activate()
  await env.bridge.ready()
  assert.deepEqual(env.sent.map(packet => packet.kind), ["ready", "confirm"])
  for (const packet of env.sent) {
    for (const { fields, valid } of controls) {
      assert.equal(validateEnvelope({ ...packet, ...fields }), valid, JSON.stringify(fields))
    }
  }
})

function registerHold(env) {
  let signal, release
  env.bridge.register("web.hold", (value, context) => new Promise(resolve => {
    signal = context.signal
    release = () => resolve(value)
  }))
  return id => {
    const pending = env.receive("true", "call", "web.hold", id)
    assert.equal(signal.aborted, false)
    return { pending, signal, release }
  }
}

test("cancel 在中止前校验 id、name 和可选 generation，非法请求保留原调用及其回复", async () => {
  const env = host()
  await env.activate()
  const hold = registerHold(env)
  const request = { v: 1, kind: "cancel", session, document: env.bridge._documentID, id: other }
  for (const sample of [...generations, ...controls]) {
    const { pending, signal, release } = hold(sample.valid ? sample.fields.id ?? request.id : request.id)
    await checkSample(env, request, sample, null)
    assert.equal(signal.aborted, sample.valid)
    release()
    const result = await pending
    if (sample.valid) assert.equal(result.error.code, "cancelled")
    else assert.deepEqual(result, { v: 1, ok: true, value: true })
    await tick()
    assert.equal(env.bridge._sessionID, session)
  }
  await env.bridge.ready()
})

test("retire 在退役前校验附加字段，非法请求保留双向等待、挂起执行和会话", async () => {
  for (const sample of controls) {
    let reply
    const env = host(packet => {
      if (packet.kind === "ready") return ok({ capabilities: [] })
      if (packet.kind === "call") return new Promise(resolve => { reply = () => resolve(ok(packet.payload)) })
      return ok(null)
    })
    await env.activate()
    const request = {
      v: 1, kind: "retire", session, document: env.bridge._documentID, generation: 1, reason: "invalidated"
    }
    const hold = registerHold(env)
    const { pending, signal, release } = hold(other)
    const outgoing = env.bridge.call("native.hold", true).catch(error => error.code)
    await checkSample(env, request, sample, null)
    assert.equal(signal.aborted, sample.valid)
    release()
    reply()
    if (sample.valid) {
      assert.equal(await outgoing, "invalidated")
      assert.equal((await pending).error.code, "invalidated")
      await assert.rejects(env.bridge.ready(), { code: "invalidated" })
    } else {
      assert.equal(await outgoing, true)
      assert.deepEqual(await pending, { v: 1, ok: true, value: true })
      assert.equal(env.bridge._sessionID, session)
      await env.bridge.ready()
    }
  }
})

test("同一信封不得兼作请求和回复，非法终态不关闭当前驻留", async () => {
  const cases = JSON.parse(read("../../Tests/JavascriptBridgeKitTests/Fixtures/ambiguous-envelopes.json"))
  assert.equal(cases.length, 2)
  let reply
  const env = host(packet => packet.kind === "ready" ? ok({ capabilities: [] }) : reply)
  await env.activate()
  let calls = 0
  env.bridge.register("native.hold", input => { calls++; return input })
  for (const sample of cases) {
    const message = { ...sample, document: env.bridge._documentID, session: env.bridge._sessionID }
    assert.equal(validateEnvelope(message), false)
    reply = JSON.stringify(message)
    const result = JSON.parse(await env.bridge._receive(reply))
    assert.equal(result.error?.code, "invalidMessage")
    assert.equal(calls, 0)
    await assert.rejects(env.bridge.call("native.hold", true), { code: "invalidMessage" })
    assert.equal(env.bridge._sessionID, session)
  }
  assert.equal(validateEnvelope({ v: 1, ok: true, value: 1, kind: null }), false)
  assert.equal(validateEnvelope({ ...cases[0], ok: null }), false)
  reply = ok(8)
  assert.equal(await env.bridge.call("native.hold", true), 8)
  assert.equal((await env.receive("true", "call", "native.hold")).value, true)
  assert.equal(calls, 1)
})

test("安装保留公开名和专属槽上的自有、继承、空值与访问器描述符", () => {
  for (const key of ["JavascriptBridge", "__jbk_test"]) {
    for (const target of ["window", "Object.getPrototypeOf(window)"]) {
      for (const descriptor of ["value: null", "value: undefined", "get() { hits++; throw Error() }",
        "value: { _activate() { hits++ }, _receive() { hits++ } }"]) {
        const env = host(undefined, `
          var hits = 0
          const target = ${target}, key = "${key}"
          Object.defineProperty(target, key, { configurable: true, enumerable: true, ${descriptor} })
          const before = Object.getOwnPropertyDescriptor(target, key)
        `)
        assert.equal(env.run(`Object.keys(before).every(field =>
          before[field] === Object.getOwnPropertyDescriptor(target, key)[field])`), true)
        assert.equal(env.run("hits"), 0)
        assert.equal(env.run(`"${key === "JavascriptBridge" ? "__jbk_test" : "JavascriptBridge"}" in window`), false)
        assert.equal(env.sent.length, 0)
      }
    }
  }
})

test("子页面、已移除的通道和查找通道时发生的占名均不安装", () => {
  for (const code of [
    "window.top = {}",
    "delete webkit.messageHandlers.jbk_test",
    "delete window.webkit",
    `Object.defineProperty(webkit.messageHandlers, "jbk_test", { get() {
      Object.defineProperty(window, "__jbk_test", { value: null })
      return {}
    } })`
  ]) {
    const env = host(undefined, code)
    assert.equal(env.run('"JavascriptBridge" in window'), false)
    assert.equal(env.timers.size, 0)
    assert.deepEqual(env.sent, [])
  }
  const env = host()
  assert.equal(env.bridge.__jbkOwner, "test-owner")
  assert.equal(env.run('Reflect.deleteProperty(window, "__jbk_test")'), false)
  assert.equal(env.run('Reflect.set(JavascriptBridge, "__jbkOwner", "other")'), false)
})

test("公开方法严格校验名称、注册冲突和参数，握手前不投递", async () => {
  const env = host()
  const sdk = env.bridge
  await assert.rejects(sdk.call("native.echo", null), { code: "notReady" })
  await env.activate()
  for (const name of ["single", "a..b", "bridge.x", "Web.x", "web.X", "web.x_", "web.回显", "a.b\n",
    "a." + "a".repeat(95), null, 1, Symbol()]) {
    assert.throws(() => sdk.register(name, () => null), { code: "invalidName" })
    assert.throws(() => sdk.on(name, () => {}), { code: "invalidName" })
    await assert.rejects(sdk.call(name, null), { code: "invalidName" })
  }
  assert.throws(() => sdk.register("web.echo", true), { code: "invalidPayload" })
  assert.throws(() => sdk.on("app.notice", {}), { code: "invalidPayload" })
  const valid = "w." + "a".repeat(92) + "Z9"
  sdk.register(valid, value => value)
  assert.throws(() => sdk.register(valid, () => null), { code: "duplicateMethod" })
  assert.equal((await env.receive("7", "call", valid)).value, 7)
  sdk.unregister(valid)
  sdk.unregister(valid)
  assert.equal((await env.receive("7", "call", valid)).error.code, "methodNotFound")
  assert.equal(env.sent.length, 1)
})

test("事件按快照处理相同函数的独立订阅，零监听仍回执 null", async () => {
  const env = host()
  await env.activate()
  const notify = () => env.receive("8", "event", "inventory.changed")
  const values = []
  assert.deepEqual(await notify(), { v: 1, ok: true, value: null })
  const add = listener => env.bridge.on("inventory.changed", listener)
  const listener = value => values.push(value)
  const first = add(() => {
    first()
    second()
    add(() => values.push(9))
  })
  const second = add(listener)
  const third = add(listener)
  await notify()
  assert.deepEqual(values, [8, 8])
  second()
  third()
  await notify()
  assert.deepEqual(values, [8, 8, 9])
})

test("整段请求、结果和回复按 UTF-8 验证 65536 字节和 32 层临界值", async () => {
  const env = host()
  await env.activate()
  let calls = 0
  env.bridge.register("web.echo", value => { calls++; return value })
  const packet = { v: 1, kind: "call", session, document: env.bridge._documentID, id: other, name: "web.echo", payload: "" }
  const fill = bytes => "汉".repeat(Math.floor(bytes / 3)) + "a".repeat(bytes % 3)
  const inbound = fill(65536 - Buffer.byteLength(JSON.stringify(packet)))
  assert.equal((await env.receive(JSON.stringify(inbound))).value, inbound)
  assert.equal((await env.receive(JSON.stringify(inbound + "a"))).error.code, "payloadTooLarge")
  const outbound = fill(65536 - Buffer.byteLength(JSON.stringify({ ...packet, name: "native.echo" })))
  assert.equal(await env.bridge.call("native.echo", outbound), outbound)
  await assert.rejects(env.bridge.call("native.echo", outbound + "a"), { code: "payloadTooLarge" })
  const nested = depth => "[".repeat(depth) + "null" + "]".repeat(depth)
  assert.equal((await env.receive(nested(31))).ok, true)
  assert.equal((await env.receive(nested(32))).error.code, "payloadTooLarge")
  await env.run(`JavascriptBridge.call("native.echo", ${nested(31)})`)
  await assert.rejects(env.run(`JavascriptBridge.call("native.echo", ${nested(32)})`), { code: "payloadTooLarge" })
  assert.equal(calls, 2)
  const result = fill(65536 - Buffer.byteLength(ok("")))
  env.bridge.register("web.size", extra => result + extra)
  assert.equal((await env.receive('""', "call", "web.size")).value, result)
  assert.equal((await env.receive('"a"', "call", "web.size")).error.code, "payloadTooLarge")
  let response = ok(result)
  const remote = host(packet => packet.kind === "ready" ? ok({ capabilities: [] }) : response)
  await remote.activate()
  assert.equal(await remote.bridge.call("native.echo", null), result)
  response = ok(result + "a")
  await assert.rejects(remote.bridge.call("native.echo", null), { code: "payloadTooLarge" })
})

test("短数值表示保持 binary64，负零归一，超限数组拒绝发送", async () => {
  const env = host(packet => {
    if (packet.kind === "ready") return ok({ capabilities: [] })
    return ok(Array.isArray(packet.payload) ? packet.payload.length : packet.payload)
  })
  await env.activate()
  env.run('JavascriptBridge.register("web.echo", ([length, value]) => Array(length).fill(value))')
  for (const [length, value] of [[11500, 1e-7], [4000, 1e15]]) {
    assert.equal(await env.run(`JavascriptBridge.call("native.echo", Array(${length}).fill(${value}))`), length)
    assert.ok(env.sent.at(-1).payload.every(entry => entry === value))
    const { value: array } = await env.receive(JSON.stringify([length, value]))
    assert.equal(array.length, length)
    assert.ok(array.every(entry => entry === value))
  }
  await assert.rejects(env.run('JavascriptBridge.call("native.echo", Array(15000).fill(1e-7))'), { code: "payloadTooLarge" })
  assert.equal((await env.receive("[15000,1e-7]")).error.code, "payloadTooLarge")
  assert.equal(await env.bridge.call("native.echo", -0), 0)
  assert.equal(await env.bridge.call("native.echo", Number.MIN_VALUE), Number.MIN_VALUE)
  assert.equal(env.sent.length, 5)
})

test("纯 JSON 不求值 getter 或 toJSON，拒绝隐藏字段、循环、非法 UTF-16 和 NFC 重键", async () => {
  const env = host()
  await env.activate()
  env.run("var hits = 0")
  for (const expression of [
    '({get quantity(){ hits++; return 7 }})', '({ get then(){ hits++; return null } })',
    '({ toJSON(){ hits++; return null } })', 'Object.defineProperty({}, "secret", { value: 42 })',
    'Object.defineProperty([1], "0", { get(){ hits++; return 1 } })', 'Object.assign([,], { extra: true })',
    '({ [Symbol()]: "x" })', 'new (class Business { constructor() { this.quantity = 7 } })()',
    'new (class Business extends Array {})()',
    '(() => { const list = []; list.push(list); return list })()', '({ "\\ud800": 7 })', '"\\udfff"',
    'Number.MAX_SAFE_INTEGER + 1', '-Infinity', 'new Proxy({}, { ownKeys() { throw null } })'
  ]) {
    await assert.rejects(env.run(`JavascriptBridge.call("native.echo", ${expression})`), { code: "invalidPayload" }, expression)
  }
  await assert.rejects(env.run('JavascriptBridge.call("native.echo", { "é": 1, "e\\u0301": 2 })'), { code: "invalidMessage" })
  assert.equal(env.sent.length, 1)
  env.run(`JavascriptBridge.register("web.echo", () => ({ get then(){ hits++; return null } }))`)
  assert.equal((await env.receive("null")).error.code, "invalidPayload")
  assert.equal(env.run("hits"), 0)
  const reply = await env.run(`JavascriptBridge.call("native.echo", { ["__proto__"]: 1, constructor: null })`)
  assert.equal(Object.getPrototypeOf(reply), null)
  assert.equal(reply.__proto__, 1)
})

test("非法信封和会话身份不进入处理器，缺失 payload 与显式 null 分开处理", async () => {
  const env = host()
  for (const generation of [0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1, "1"]) {
    assert.equal(await env.activate(generation), "invalidMessage")
  }
  assert.equal(await env.activate(1, session.toUpperCase()), "invalidMessage")
  await env.activate()
  let calls = 0
  env.bridge.register("web.echo", value => { calls++; return value })
  const packet = { v: 1, kind: "call", session, document: env.bridge._documentID, id: other, name: "web.echo", payload: null }
  for (const kind of ["call", "event", "cancel"]) {
    const overflow = { ...packet, kind, generation: Number.MAX_SAFE_INTEGER + 1 }
    assert.equal(validateEnvelope(overflow), false)
    assert.equal(JSON.parse(await env.bridge._receive(JSON.stringify(overflow))).error.code, "invalidPayload")
  }
  for (const [change, code] of [
    [{ v: 2 }, "unsupportedVersion"], [{ v: "1" }, "invalidMessage"], [{ id: "wrong" }, "invalidMessage"],
    [{ document: other }, "navigationChanged"], [{ session: other }, "navigationChanged"],
    [{ kind: "cancel", generation: 0, session: other }, "navigationChanged"],
    [{ kind: "cancel", name: "bridge.echo", document: other }, "navigationChanged"],
    [{ kind: "cancel", name: "bridge.echo", generation: 0 }, "invalidMessage"],
    [{ kind: "retire", generation: 2, reason: "invalidated", id: 3 }, "navigationChanged"],
    [{ kind: "event", generation: 0, document: other }, "navigationChanged"],
    [{ kind: "event", generation: 0, name: "bad" }, "invalidMessage"],
    [{ kind: "event", name: "bad", payload: undefined }, "invalidMessage"],
    [{ kind: "call", name: "bad", payload: undefined }, "invalidMessage"],
    [{ payload: undefined }, "invalidMessage"], [{ kind: "invoke" }, "invalidMessage"],
    [{ name: "bridge.echo" }, "invalidName"], [{ kind: "retire", generation: 1, reason: "" }, "invalidMessage"],
    [{ kind: "retire", generation: 1, reason: "错".repeat(33) }, "invalidMessage"]
  ]) {
    const reply = JSON.parse(await env.bridge._receive(JSON.stringify({ ...packet, ...change })))
    assert.ok(validateEnvelope(reply))
    assert.equal(reply.error.code, code)
  }
  for (const raw of ['"\ud83d\\ude00"', '"\\ud83d\ude00"']) {
    assert.equal((await env.receive(raw)).error.code, "invalidMessage")
  }
  assert.equal(calls, 0)
  assert.equal((await env.receive("null")).value, null)
  assert.equal(calls, 1)
})

test("非法终态标志不退役，普通错误、信封内 null 和迟到的有效终态分别处理", async () => {
  let response
  const env = host(packet => packet.kind === "ready" ? ok({ capabilities: [] }) : response)
  await env.activate()
  const call = () => env.bridge.call("native.echo", null)
  const terminal = { v: 1, ok: false, retired: true, error: { code: "navigationChanged", message: "" } }
  for (const reply of [
    { ...terminal, value: null }, { ...terminal, retired: false }, { ...terminal, error: {} },
    { v: 1, ok: true, value: null, retired: true }, { v: 1, ok: true }
  ]) {
    assert.equal(validateEnvelope(reply), false)
    response = JSON.stringify(reply)
    await assert.rejects(call(), { code: "invalidMessage" })
    assert.equal(env.bridge._sessionID, session)
  }
  response = JSON.stringify({ ...terminal, retired: undefined })
  await assert.rejects(call(), { code: "navigationChanged" })
  response = ok(null)
  assert.equal(await call(), null)
  let release
  response = new Promise(resolve => { release = resolve })
  const wait = call()
  env.advance(10000)
  await assert.rejects(wait, { code: "timedOut" })
  assert.equal(env.bridge._sessionID, session)
  release(JSON.stringify(terminal))
  await tick()
  assert.equal(env.bridge._sessionID, null)
  await assert.rejects(call(), { code: "navigationChanged" })
})

test("能力协商忽略未知项，未协商的取消仅停止本端等待", async () => {
  const env = host(packet => packet.kind === "ready" ? ok({ capabilities: ["events", "future", "events"] }) :
    packet.kind === "confirm" ? ok(null) : new Promise(() => {}))
  const ready = env.bridge.ready()
  await env.activate()
  const result = await ready
  assert.deepEqual([...result.capabilities], ["events"])
  assert.ok(Object.isFrozen(result) && Object.isFrozen(result.capabilities))
  const controller = new AbortController()
  const wait = env.bridge.call("native.echo", null, { signal: controller.signal })
  controller.abort()
  await assert.rejects(wait, { code: "cancelled" })
  assert.equal((await env.receive("null", "cancel")).error.code, "unsupportedFeature")
  const cancel = { v: 1, kind: "cancel", session, document: env.bridge._documentID, id: other, generation: 2 }
  assert.equal(JSON.parse(await env.bridge._receive(JSON.stringify(cancel))).error.code, "unsupportedFeature")
  assert.deepEqual(env.sent.map(item => item.kind), ["ready", "call"])
})

test("缺失通道和同步或异步断联收敛双向等待，迟到拒绝不伤新驻留", async () => {
  for (const failure of ["missing", "throw", "reject"]) {
    const env = host()
    await env.activate()
    let aborted = false
    env.bridge.register("web.echo", (_, { signal }) => new Promise(resolve => {
      signal.onabort = () => { aborted = true; resolve(null) }
    }))
    const pending = env.receive("null")
    if (failure === "missing") env.run("delete webkit.messageHandlers.jbk_test")
    if (failure === "throw") env.channel.postMessage = () => { throw new Error() }
    if (failure === "reject") env.channel.postMessage = () => Promise.reject(null)
    await assert.rejects(env.bridge.ready(), { code: "transportError" })
    assert.equal((await pending).error.code, "transportError")
    assert.ok(aborted)
    assert.equal(env.bridge._sessionID, null)
    assert.equal(env.timers.size, 0)
  }
  let disconnect
  const env = host(packet => packet.kind === "ready" ? ok({ capabilities: [] }) :
    new Promise((_, reject) => { disconnect = reject }))
  await env.activate()
  const wait = env.bridge.call("native.echo", null)
  env.hide()
  await assert.rejects(wait, { code: "navigationChanged" })
  await env.activate(2, other)
  disconnect()
  await tick()
  assert.equal(env.bridge._sessionID, other)
})
