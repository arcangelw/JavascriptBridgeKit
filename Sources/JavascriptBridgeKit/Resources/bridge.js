(() => {
  "use strict"

  const bridgeErrors = new WeakMap()
  const capabilities = ["cancel", "events"]
  const capacity = 32

  function failure(code) {
    const error = Object.assign(new Error(code), { name: "BridgeError", code })
    bridgeErrors.set(error, code)
    return error
  }

  function fail(code) {
    throw failure(code)
  }

  function errorCode(error, fallback) {
    return bridgeErrors.get(error) ?? fallback
  }

  function newID() {
    const bytes = crypto.getRandomValues(new Uint8Array(16))
    bytes[6] = (bytes[6] & 15) | 64
    bytes[8] = (bytes[8] & 63) | 128
    const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("")
    return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join("-")
  }

  function validID(value) {
    return typeof value === "string" && value.length === 36 &&
      /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(value)
  }

  function validGeneration(value) {
    return Number.isSafeInteger(value) && value > 0
  }

  function validCode(value) {
    return typeof value === "string" && value.length > 0 && byteCount(value) <= 96
  }

  function checkName(name) {
    if (typeof name !== "string" || name.length > 96 || name.startsWith("bridge.") ||
        !/^[a-z][A-Za-z0-9]*(?:\.[a-z][A-Za-z0-9]*)+$/.test(name)) fail("invalidName")
  }

  function request(context, kind, fields) {
    return { v: 1, kind, session: context.session, document: documentID, ...fields }
  }

  function success(value) {
    return encodeJSON({ v: 1, ok: true, value })
  }

  function rejection(code) {
    return encodeJSON({ v: 1, ok: false, error: { code, message: code } })
  }

  function envelope(text) {
    const value = decodeJSON(text)
    if (!isRecord(value) || typeof value.v !== "number") fail("invalidMessage")
    if (value.v !== 1) fail("unsupportedVersion")
    return value
  }

  function unpack(text, context) {
    const reply = envelope(text)
    if ("kind" in reply) fail("invalidMessage")
    if (reply.ok === true && "value" in reply && !("error" in reply) && !("retired" in reply)) {
      return reply.value
    }
    const error = reply.error
    if (reply.ok !== false || "value" in reply || ("retired" in reply && reply.retired !== true) ||
        !isRecord(error) || !validCode(error.code) ||
        typeof error.message !== "string" || byteCount(error.message) > 256) fail("invalidMessage")
    if (reply.retired) retire(context, error.code)
    fail(error.code)
  }

  const byteLimit = 65536
  const depthLimit = 32

  function byteCount(text) {
    return new TextEncoder().encode(text).length
  }

  function checkSize(text) {
    if (typeof text !== "string") fail("invalidMessage")
    if (text.length > byteLimit || byteCount(text) > byteLimit) fail("payloadTooLarge")
    return text
  }

  function isRecord(value) {
    if (value === null || typeof value !== "object") return false
    const prototype = Object.getPrototypeOf(value)
    return prototype === null || prototype === Object.prototype
  }

  function checkString(value, code) {
    for (const character of value) {
      const scalar = character.codePointAt(0)
      if (scalar >= 0xd800 && scalar <= 0xdfff) fail(code)
    }
  }

  function uniqueKey(keys, key) {
    const normalized = key.normalize("NFC")
    if (keys.has(normalized)) fail("invalidMessage")
    keys.add(normalized)
  }

  function checkNumber(value) {
    if (!Number.isFinite(value) || Math.abs(value) > Number.MAX_SAFE_INTEGER) fail("invalidPayload")
  }

  function decodeJSON(text) {
    checkSize(text)
    checkString(text, "invalidMessage")
    let cursor = 0
    const number = /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/y

    function skipSpace() {
      while (cursor < text.length && " \r\n\t".includes(text[cursor])) cursor++
    }

    function consume(token) {
      if (!text.startsWith(token, cursor)) return false
      cursor += token.length
      return true
    }

    function readString() {
      const start = cursor
      if (!consume('"')) fail("invalidMessage")
      while (cursor < text.length) {
        if (consume('"')) {
          let value
          try {
            value = JSON.parse(text.slice(start, cursor))
          } catch {
            fail("invalidMessage")
          }
          checkString(value, "invalidMessage")
          return value
        }
        cursor += text[cursor] === "\\" ? 2 : 1
      }
      fail("invalidMessage")
    }

    function readNumber() {
      number.lastIndex = cursor
      const match = number.exec(text)
      if (!match) fail("invalidMessage")
      cursor = number.lastIndex
      const value = Number(match[0])
      checkNumber(value)
      if (value !== 0) return value
      if (/[1-9]/.test(match[0].split(/[eE]/)[0])) fail("invalidPayload")
      return 0
    }

    function readValue(depth) {
      skipSpace()
      if (consume("null")) return null
      if (consume("true")) return true
      if (consume("false")) return false
      if (text[cursor] === '"') return readString()
      const object = consume("{")
      if (!object && !consume("[")) return readNumber()
      if (depth >= depthLimit) fail("payloadTooLarge")
      const result = object ? Object.create(null) : []
      const keys = new Set()
      const end = object ? "}" : "]"
      skipSpace()
      if (consume(end)) return result
      do {
        if (object) {
          skipSpace()
          const key = readString()
          uniqueKey(keys, key)
          skipSpace()
          if (!consume(":")) fail("invalidMessage")
          result[key] = readValue(depth + 1)
        } else {
          result.push(readValue(depth + 1))
        }
        skipSpace()
        if (consume(end)) return result
      } while (consume(","))
      fail("invalidMessage")
    }

    const result = readValue(0)
    skipSpace()
    if (cursor !== text.length) fail("invalidMessage")
    return result
  }

  function encodeJSON(input) {
    const ancestors = new Set()
    const tokens = []
    let units = 0

    function append(token) {
      units += token.length
      if (units > byteLimit) fail("payloadTooLarge")
      tokens.push(token)
    }

    function quote(text) {
      if (text.length > byteLimit) fail("payloadTooLarge")
      checkString(text, "invalidPayload")
      return JSON.stringify(text)
    }

    function property(object, key) {
      const descriptor = Object.getOwnPropertyDescriptor(object, key)
      if (!descriptor?.enumerable || !Object.prototype.hasOwnProperty.call(descriptor, "value")) fail("invalidPayload")
      return descriptor.value
    }

    function writeArray(array, depth) {
      const prototype = Object.getPrototypeOf(array)
      if (prototype !== null && prototype !== Array.prototype) fail("invalidPayload")
      const length = Object.getOwnPropertyDescriptor(array, "length").value
      if (Reflect.ownKeys(array).length !== length + 1) fail("invalidPayload")
      append("[")
      for (let index = 0; index < length; index++) {
        if (index) append(",")
        write(property(array, index), depth)
      }
      append("]")
    }

    function writeObject(object, depth) {
      if (!isRecord(object)) fail("invalidPayload")
      const keys = new Set()
      append("{")
      for (const key of Reflect.ownKeys(object)) {
        if (typeof key !== "string") fail("invalidPayload")
        if (keys.size) append(",")
        uniqueKey(keys, key)
        append(quote(key))
        append(":")
        write(property(object, key), depth)
      }
      append("}")
    }

    function write(value, depth) {
      if (value === null || typeof value === "boolean") return append(String(value))
      if (typeof value === "string") return append(quote(value))
      if (typeof value === "number") {
        checkNumber(value)
        const decimal = String(value)
        const scientific = value.toExponential().replace("e+", "e")
        return append(scientific.length < decimal.length ? scientific : decimal)
      }
      if (typeof value !== "object" || ancestors.has(value)) fail("invalidPayload")
      if (depth >= depthLimit) fail("payloadTooLarge")
      ancestors.add(value)
      if (Array.isArray(value)) writeArray(value, depth + 1)
      else writeObject(value, depth + 1)
      ancestors.delete(value)
    }

    try {
      write(input, 0)
      return checkSize(tokens.join(""))
    } catch (error) {
      fail(errorCode(error, "invalidPayload"))
    }
  }

  const duration = 10000
  const now = () => performance.now()

  function makeWait(deadline) {
    let resolve, reject, timer
    let pending = true
    const promise = new Promise((accept, refuse) => {
      resolve = accept
      reject = refuse
    })

    function start(expire) {
      if (!pending) return
      const remaining = deadline - now()
      if (remaining <= 0) expire()
      else timer = setTimeout(() => start(expire), Math.ceil(remaining))
    }

    function finish(settle, value) {
      if (!pending) return
      pending = false
      clearTimeout(timer)
      settle(value)
    }

    return {
      promise,
      start,
      get pending() { return pending },
      get expired() { return now() >= deadline },
      accept(value) { finish(resolve, value) },
      refuse(code) { finish(reject, failure(code)) }
    }
  }

  const slots = { business: 0, control: 0, handshake: 0 }

  function checkCapacity(lane) {
    if (slots[lane] >= (lane === "business" ? capacity : 1)) fail("busy")
  }

  function checkDelivery(context, wait) {
    requireCurrent(context)
    if (wait && !wait.pending) fail("cancelled")
    if (wait?.expired) fail("timedOut")
  }

  async function post(context, lane, packet, wait, { beforeSend, beforeDisconnect } = {}) {
    function disconnect() {
      beforeDisconnect?.()
      retire(context, "transportError")
      fail("transportError")
    }

    checkCapacity(lane)
    const wire = encodeJSON(packet)
    checkDelivery(context, wait)

    let send
    try {
      if (lookupChannel() && !context.reason) send = installedChannel.postMessage
    } catch {
      disconnect()
    }
    checkDelivery(context, wait)
    if (typeof send !== "function") disconnect()
    if (beforeSend) {
      beforeSend()
      checkDelivery(context, wait)
    }
    checkCapacity(lane)

    slots[lane]++
    if (wait) wait.sent = true
    try {
      return await Reflect.apply(send, installedChannel, [wire])
    } catch {
      disconnect()
    } finally {
      slots[lane]--
    }
  }

  function notifyCancel(context, id) {
    if (context.reason || !context.ready.capabilities.includes("cancel")) return
    post(context, "control", request(context, "cancel", { id }))
      .then(text => unpack(text, context))
      .catch(() => {})
  }

  let documentID
  let maximumGeneration = 0
  let residence = newResidence()
  // 经典脚本的 var event 可替换窗口属性。保留文档开始时的访问器，不读写后来的业务值。
  const currentEvent = Object.getOwnPropertyDescriptor(window, "event")?.get

  function newResidence() {
    return {
      pagehide: null,
      reason: null,
      session: null,
      generation: 0,
      initial: null,
      activation: null,
      confirmation: null,
      ready: null,
      calls: new Map(),
      executions: new Map()
    }
  }

  function retire(context, code) {
    if (context.reason) return
    context.reason = code
    const calls = Array.from(context.calls.values())
    const executions = Array.from(context.executions.values())
    context.calls.clear()
    context.initial?.refuse(code)
    context.confirmation?.refuse(code)
    for (const endCall of calls) endCall(code)
    for (const record of executions) record.stop(code)
  }

  function hide(event) {
    residence.pagehide = event
    retire(residence, "navigationChanged")
  }

  function resume() {
    if (residence.pagehide) residence = newResidence()
  }

  function expireHandshake(context) {
    const pending = context.confirmation ?? context.initial
    if (pending?.pending && pending.expired) retire(context, "timedOut")
  }

  function requireCurrent(context) {
    expireHandshake(context)
    if (context.reason) fail(context.reason)
    if (context !== residence) fail("navigationChanged")
  }

  function firstWait(context) {
    if (!context.initial) {
      context.initial = makeWait(now() + duration)
      context.initial.start(() => retire(context, "timedOut"))
    }
    return context.initial
  }

  function negotiate(value) {
    const offered = value?.capabilities
    if (!Array.isArray(offered) || !offered.every(entry => typeof entry === "string")) fail("invalidMessage")
    const agreed = Array.from(new Set(offered.filter(entry => capabilities.includes(entry))))
    return Object.freeze({ capabilities: Object.freeze(agreed) })
  }

  async function handshake(context, kind, wait) {
    try {
      const fields = { generation: context.generation }
      if (kind === "ready") fields.capabilities = capabilities
      const text = await post(context, "handshake", request(context, kind, fields), wait)
      if (!wait.pending) return
      if (wait.expired) fail("timedOut")
      const value = unpack(text, context)
      const result = kind === "ready" ? negotiate(value) : context.ready
      if (kind === "confirm" && value !== null) fail("invalidMessage")
      if (wait.expired) fail("timedOut")
      requireCurrent(context)
      context.ready = result
      context.confirmation = null
      wait.accept(result)
    } catch (error) {
      retire(context, errorCode(error, "transportError"))
    }
  }

  function activate(generation, session) {
    if (!validGeneration(generation) || !validID(session)) return "invalidMessage"
    if (!residence.reason && residence.generation === generation && residence.session === session) {
      return residence.activation
    }
    if (generation <= maximumGeneration) return "navigationChanged"
    resume()
    const context = residence
    if (context.reason || context.session) return context.reason ?? "navigationChanged"
    maximumGeneration = generation
    const wait = firstWait(context)
    context.generation = generation
    context.session = session
    context.activation = wait.promise.then(() => {
      if (wait.expired) retire(context, "timedOut")
      return context.reason ?? documentID
    }, error => errorCode(error, "transportError"))
    if (wait.expired) retire(context, "timedOut")
    else handshake(context, "ready", wait)
    return context.activation
  }

  function waitForPageShow(context) {
    // 宿主已遮蔽访问器时，用两阶段的监听快照判断调用是否发生在捕获中。
    // 只有本轮捕获开始后加入的监听会错过捕获、赶上普通阶段。两者之间可能执行微任务。
    return new Promise((resolve, reject) => {
      const missed = () => finish(false)
      const shown = event => finish(event.persisted && !residence.pagehide)
      const timer = setTimeout(missed, 0)
      function finish(restored) {
        clearTimeout(timer)
        window.removeEventListener("pageshow", missed, true)
        window.removeEventListener("pageshow", shown)
        if (restored) resolve(ready())
        else reject(failure(context.reason))
      }
      window.addEventListener("pageshow", missed, true)
      window.addEventListener("pageshow", shown)
    })
  }

  function hiddenReady(context) {
    if (!currentEvent && context.pagehide.currentTarget !== window) return waitForPageShow(context)
    try {
      const event = currentEvent?.call(window)
      if (event?.type === "pageshow" && event.currentTarget === window && event.persisted && context === residence) {
        resume()
        return firstWait(residence).promise
      }
    } catch {}
    return Promise.reject(failure(context.reason))
  }

  function ready() {
    const context = residence
    if (context.pagehide) return hiddenReady(context)
    expireHandshake(context)
    if (context.reason) return Promise.reject(failure(context.reason))
    if (!context.ready) return firstWait(context).promise
    if (context.confirmation) return context.confirmation.promise
    const wait = makeWait(now() + duration)
    context.confirmation = wait
    wait.start(() => retire(context, "timedOut"))
    handshake(context, "confirm", wait)
    return wait.promise
  }

  async function call(name, payload, options) {
    const context = residence
    const deadline = now() + duration
    checkName(name)
    requireCurrent(context)
    if (!context.ready) fail("notReady")
    if (context.calls.size >= capacity) fail("busy")
    const id = newID()
    requireCurrent(context)
    if (context.calls.has(id)) fail("duplicateRequest")
    const wait = makeWait(deadline)
    let signal, subscription, readingSignal = false

    function ownsWait() {
      return wait.pending && context.calls.get(id) === endCall
    }

    function stop(code) {
      if (!ownsWait()) return
      wait.refuse(code)
      if (wait.sent && code !== "invalidPayload") notifyCancel(context, id)
    }

    function abortReason() {
      if (readingSignal) return
      readingSignal = true
      try {
        if (signal?.aborted) return "cancelled"
      } catch {
        return "invalidPayload"
      } finally {
        readingSignal = false
      }
    }

    function checkAbort() {
      if (!ownsWait()) return
      const reason = abortReason()
      if (reason) stop(reason)
    }

    function endCall(code) {
      if (!wait.pending) return
      // 退役已取走整批等待。读取信号可能重入，只结算本笔，不再向通道发消息。
      wait.refuse(code === "transportError" ? abortReason() ?? code : code)
    }

    function checkSignal() {
      checkAbort()
      requireCurrent(context)
      if (!ownsWait()) fail("cancelled")
      if (wait.expired) fail("timedOut")
    }

    function checkCompletion() {
      checkAbort()
      requireCurrent(context)
      if (ownsWait() && wait.expired) stop("timedOut")
    }

    function complete(text) {
      checkCompletion()
      let value
      try {
        value = unpack(text, context)
      } finally {
        checkCompletion()
      }
      if (ownsWait()) wait.accept(value)
    }

    function reject(error) {
      checkAbort()
      if (ownsWait()) wait.refuse(errorCode(error, "invalidPayload"))
    }

    context.calls.set(id, endCall)
    wait.start(() => {
      checkAbort()
      stop("timedOut")
    })
    try {
      signal = options?.signal
      checkSignal()
      if (signal != null) {
        const observed = typeof window.AbortSignal?.any === "function" && signal instanceof window.AbortSignal
          ? window.AbortSignal.any([signal]) : signal
        const subscribe = observed.addEventListener
        checkSignal()
        subscription = observed
        Reflect.apply(subscribe, observed, ["abort", checkAbort])
        checkSignal()
      }
      const packet = request(context, "call", { id, name, payload })
      post(context, "business", packet, wait, { beforeSend: checkSignal, beforeDisconnect: checkAbort })
        .then(complete)
        .catch(reject)
    } catch (error) {
      reject(error)
    }

    try {
      return await wait.promise
    } finally {
      if (context.calls.get(id) === endCall) context.calls.delete(id)
      if (subscription) {
        try { subscription.removeEventListener("abort", checkAbort) } catch {}
      }
    }
  }

  let executing = 0

  function checkControlName(packet) {
    if (!("name" in packet)) return
    if (typeof packet.name !== "string") fail("invalidMessage")
    checkName(packet.name)
  }

  async function receive(wire) {
    const context = residence
    const deadline = now() + duration
    try {
      const packet = envelope(wire)
      if ("ok" in packet) fail("invalidMessage")
      const { kind, session, document, id, name } = packet
      if (!validID(session) || !validID(document)) fail("invalidMessage")
      if (context.reason || context !== residence || session !== context.session || document !== documentID) {
        fail("navigationChanged")
      }
      if (kind === "retire") {
        if (!validGeneration(packet.generation) || !validCode(packet.reason)) fail("invalidMessage")
        if (packet.generation !== context.generation) fail("navigationChanged")
        if ("id" in packet && !validID(id)) fail("invalidMessage")
        checkControlName(packet)
        retire(context, packet.reason)
        return success(null)
      }
      if (!validID(id)) fail("invalidMessage")
      if (!context.ready) fail("notReady")
      if ("generation" in packet && !validGeneration(packet.generation)) fail("invalidMessage")
      if (kind === "cancel") {
        checkControlName(packet)
        if (!context.ready.capabilities.includes("cancel")) fail("unsupportedFeature")
        context.executions.get(id)?.stop("cancelled")
        return success(null)
      }
      if ((kind !== "call" && kind !== "event") || !("payload" in packet) || typeof name !== "string") {
        fail("invalidMessage")
      }
      checkName(name)
      requireCurrent(context)
      if (context.executions.has(id)) fail("duplicateRequest")
      if (executing >= capacity) fail("busy")
      if (kind === "event" && !context.ready.capabilities.includes("events")) fail("unsupportedFeature")
      const method = methods.get(name)
      if (kind === "call" && !method) fail("methodNotFound")
      if (now() >= deadline) fail("timedOut")
      return execute(context, packet, method, deadline)
    } catch (error) {
      return rejection(errorCode(error, "invalidMessage"))
    }
  }

  function execute(context, packet, method, deadline) {
    const { kind, name, id, payload } = packet
    const response = makeWait(deadline)
    let controller

    function stop(code) {
      if (!response.pending) return
      response.accept(rejection(code))
      try { controller?.abort() } catch {}
    }

    function running() {
      if (!response.pending) return false
      if (response.expired) stop("timedOut")
      requireCurrent(context)
      return response.pending && context.executions.get(id) === record
    }

    function dispatch() {
      // 快照只固定成员。前一个监听器可能同步取消执行、结束驻留或耗尽期限。
      const snapshot = Array.from(listeners.get(name) ?? [])
      for (const listener of snapshot) {
        if (!running()) return
        try {
          const result = listener(payload)
          if (result !== null && typeof result === "object") {
            Promise.prototype.then.call(result, undefined, () => {})
          }
        } catch {}
      }
      if (running()) response.accept(success(null))
    }

    async function run() {
      try {
        if (!running()) return
        if (kind === "event") return dispatch()
        controller = new AbortController()
        if (!running()) return
        const signal = controller.signal
        if (!running()) return
        const aborted = signal.aborted
        if (!running()) return
        if (aborted) return stop("cancelled")
        let value = method(payload, { signal })
        if (value !== null && typeof value === "object" && !isRecord(value) && !Array.isArray(value)) {
          let completion
          try {
            completion = Promise.prototype.then.call(value)
          } catch {
            fail("invalidPayload")
          }
          value = await completion
        }
        if (!running()) return
        const wire = success(value)
        if (running()) response.accept(wire)
      } catch (error) {
        if (response.pending) response.accept(rejection(response.expired ? "timedOut" : errorCode(error, "handlerFailed")))
      } finally {
        if (context.executions.get(id) === record) {
          context.executions.delete(id)
          executing--
        }
      }
    }

    const record = { stop }
    context.executions.set(id, record)
    executing++
    response.start(() => stop("timedOut"))
    run()
    return response.promise
  }

  const methods = new Map()
  const listeners = new Map()

  function register(name, handler) {
    checkName(name)
    if (typeof handler !== "function") fail("invalidPayload")
    if (methods.has(name)) fail("duplicateMethod")
    methods.set(name, handler)
  }

  function unregister(name) {
    methods.delete(name)
  }

  function on(name, listener) {
    checkName(name)
    if (typeof listener !== "function") fail("invalidPayload")
    const entries = listeners.get(name) ?? new Set()
    const entry = value => listener(value)
    entries.add(entry)
    listeners.set(name, entries)
    return () => {
      entries.delete(entry)
      if (!entries.size && listeners.get(name) === entries) listeners.delete(name)
    }
  }

  function createAPI() {
    const sdk = {
      ready, call, register, unregister, on,
      get _documentID() { return documentID },
      get _sessionID() {
        const context = residence
        expireHandshake(context)
        return context === residence && !context.reason ? context.session : null
      },
      _activate: activate,
      _receive: receive
    }
    Object.defineProperty(sdk, "__jbkOwner", { value: "__JBK_STAMP__" })
    return Object.freeze(sdk)
  }

  let installedChannel

  function lookupChannel() {
    return window.webkit?.messageHandlers?.["__JBK_CHANNEL__"]
  }

  function install() {
    const slot = "__JBK_SLOT__"
    const occupied = () => "JavascriptBridge" in window || slot in window
    if (window !== window.top || occupied()) return
    try {
      installedChannel = lookupChannel()
      if (!installedChannel) return
    } catch {
      return
    }
    documentID = newID()
    const sdk = createAPI()
    if (occupied()) return
    Object.defineProperty(window, slot, { value: sdk })
    Object.defineProperty(window, "JavascriptBridge", { value: sdk })
    window.addEventListener("pagehide", hide)
    window.addEventListener("pageshow", event => {
      if (event.persisted) resume()
    }, true)
  }

  install()
})()
