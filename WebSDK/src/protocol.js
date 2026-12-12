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
