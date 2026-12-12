import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { createHash } from "node:crypto"
import { mkdtempSync, readFileSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import path from "node:path"

const resource = new URL("../Sources/JavascriptBridgeKit/Resources/bridge.js", import.meta.url)
const work = mkdtempSync(path.join(tmpdir(), "jbk-template-"))

function generate(filename) {
  const output = path.join(work, filename)
  execFileSync(process.execPath, ["generate.mjs", output], { cwd: new URL(".", import.meta.url), stdio: "inherit" })
  return readFileSync(output)
}

try {
  const first = generate("first.js")
  const second = generate("second.js")
  const shipped = readFileSync(resource)
  assert.ok(first.equals(second), "两次独立生成的模板字节不同")
  assert.ok(first.equals(shipped), "维护源与交付模板不同，请在 WebSDK 执行 npm run generate")
  const placeholders = shipped.toString("utf8").match(/__JBK_[A-Z]+__/g) ?? []
  assert.deepEqual(placeholders.sort(), ["__JBK_CHANNEL__", "__JBK_SLOT__", "__JBK_STAMP__"])
  console.log(`两次独立生成与静态模板逐字节相同，${shipped.length} 字节，SHA-256 ${createHash("sha256").update(shipped).digest("hex")}`)
} finally {
  rmSync(work, { recursive: true, force: true })
}
