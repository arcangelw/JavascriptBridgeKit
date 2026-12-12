import assert from "node:assert/strict"
import { readdirSync, readFileSync, writeFileSync } from "node:fs"
import { Script } from "node:vm"

const modules = [
  "protocol.js",
  "json.js",
  "deadline.js",
  "transport.js",
  "residence.js",
  "outbound.js",
  "inbound.js",
  "api.js",
  "installation.js"
]
const source = new URL("./src/", import.meta.url)
const output = process.argv[2] ?? new URL("../Sources/JavascriptBridgeKit/Resources/bridge.js", import.meta.url)
assert.deepEqual(readdirSync(source).filter(name => name.endsWith(".js")).sort(), [...modules].sort(),
  "请核对维护源清单和生成顺序")

const body = modules.map(name => {
  const text = readFileSync(new URL(name, source), "utf8")
  assert.ok(text.endsWith("\n") && !text.includes("\r"), `${name} 必须使用 LF 并保留末尾换行`)
  return text.replace(/^(?=.)/gm, "  ")
}).join("\n")
const script = `(() => {\n  "use strict"\n\n${body}\n  install()\n})()\n`
new Script(script, { filename: "bridge.js" })
writeFileSync(output, script)
