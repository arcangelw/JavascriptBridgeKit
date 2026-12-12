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
