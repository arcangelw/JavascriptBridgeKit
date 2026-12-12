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
