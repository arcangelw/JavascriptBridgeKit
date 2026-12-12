import { readFileSync } from "node:fs"
import { webcrypto } from "node:crypto"
import vm from "node:vm"

export const read = path => readFileSync(new URL(path, import.meta.url), "utf8")
const sdk = read("../../Sources/JavascriptBridgeKit/Resources/bridge.js")
  .replaceAll("__JBK_CHANNEL__", "jbk_test")
  .replaceAll("__JBK_SLOT__", "__jbk_test")
  .replaceAll("__JBK_STAMP__", "test-owner")
export const session = "64008d77-b362-4eaa-aee8-a99a22a758e1"
export const other = "64008d77-b362-4eaa-aee8-a99a22a758e2"
export const ok = value => JSON.stringify({ v: 1, ok: true, value })
export const tick = () => new Promise(resolve => setImmediate(resolve))

function echo(request) {
  if (request.kind === "ready") return ok({ capabilities: ["cancel", "events"] })
  return ok(request.kind === "call" ? request.payload : null)
}

export function host(transport = echo, beforeInstall = "") {
  const timers = new Map()
  const events = new Map()
  const sent = []
  let index = 0, now = 0, currentEvent
  const channel = {
    postMessage(raw) {
      const request = JSON.parse(raw)
      sent.push(request)
      return transport(request)
    }
  }
  const context = vm.createContext({
    TextEncoder, crypto: webcrypto, AbortController, performance: { now: () => now },
    setTimeout(fn, delay) { timers.set(++index, { fn, at: now + delay }); return index },
    clearTimeout(id) { timers.delete(id) },
    get event() { return currentEvent },
    addEventListener(name, fn, options) {
      const handlers = events.get(name) ?? []
      handlers.push({ fn, capture: options === true || !!options?.capture })
      events.set(name, handlers)
    },
    removeEventListener(name, fn, capture = false) {
      const handlers = events.get(name)
      const index = handlers.findIndex(handler => handler.fn === fn && handler.capture === capture)
      if (index !== -1) handlers.splice(index, 1)
    },
    webkit: { messageHandlers: { jbk_test: channel } }
  })
  const run = code => vm.runInContext(code, context)
  run("globalThis.window = globalThis.top = globalThis")
  run(beforeInstall)
  run(sdk)
  const bridge = run("Object.getOwnPropertyDescriptor(window, 'JavascriptBridge')?.value")
  function dispatch(type, persisted) {
    const previous = currentEvent
    currentEvent = { type, persisted, currentTarget: run("window") }
    try {
      const handlers = events.get(type)
      for (const capture of [true, false]) {
        for (const handler of [...handlers]) {
          if (handler.capture === capture && handlers.includes(handler)) handler.fn(currentEvent)
        }
      }
    } finally {
      currentEvent.currentTarget = null
      currentEvent = previous
    }
  }
  const activate = (generation = 1, id = session) => bridge._activate(generation, id)
  const receive = async (raw, kind = "call", name = "web.echo", id = other) => {
    const header = JSON.stringify({ v: 1, kind, name, id, session: bridge._sessionID, document: bridge._documentID })
    return JSON.parse(await bridge._receive(header.slice(0, -1) + ',"payload":' + raw + "}"))
  }
  const retire = async (reason = "invalidated", generation = 1) => JSON.parse(await bridge._receive(JSON.stringify({
    v: 1, kind: "retire", session: bridge._sessionID, document: bridge._documentID, reason, generation
  })))
  function advance(delta, fire = true) {
    now += delta
    if (fire) for (const [id, timer] of [...timers]) {
      if (timer.at <= now && timers.delete(id)) timer.fn()
    }
  }
  return {
    bridge, activate, receive, retire, run, sent, channel, timers, advance,
    listenerCount: name => events.get(name)?.length ?? 0,
    hide: () => dispatch("pagehide", true),
    show: (persisted = true) => dispatch("pageshow", persisted)
  }
}
