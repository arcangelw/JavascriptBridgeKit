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
