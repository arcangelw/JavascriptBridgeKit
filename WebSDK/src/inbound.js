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
