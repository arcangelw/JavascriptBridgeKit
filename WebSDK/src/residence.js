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
