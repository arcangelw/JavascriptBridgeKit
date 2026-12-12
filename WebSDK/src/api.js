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
