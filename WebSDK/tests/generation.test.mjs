import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { appendFileSync, cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import path from "node:path"
import test from "node:test"

function candidate(context) {
  const copy = mkdtempSync(path.join(tmpdir(), "jbk-stale-"))
  context.after(() => rmSync(copy, { recursive: true, force: true }))
  const sdk = path.join(copy, "WebSDK")
  mkdirSync(sdk)
  for (const file of ["generate.mjs", "verify-template.mjs", "src"]) {
    cpSync(new URL(`../${file}`, import.meta.url), path.join(sdk, file), { recursive: true })
  }
  const resource = "Sources/JavascriptBridgeKit/Resources/bridge.js"
  const template = path.join(copy, resource)
  cpSync(new URL(`../../${resource}`, import.meta.url), template)
  const shipped = readFileSync(template)
  const verify = () => spawnSync(process.execPath, ["verify-template.mjs"], { cwd: sdk, encoding: "utf8" })
  const valid = verify()
  assert.equal(valid.status, 0, valid.stderr)
  return { sdk, template, shipped, verify }
}

test("真实生成门禁拒绝仅改维护源的候选，不能顺手修复交付物", context => {
  const { sdk, template, shipped, verify } = candidate(context)
  appendFileSync(path.join(sdk, "src/api.js"), "\nvoid 0\n")
  const stale = verify()
  assert.equal(stale.status, 1)
  assert.match(stale.stderr, /维护源与交付模板不同/)
  assert.ok(shipped.equals(readFileSync(template)))
})

test("第二次生成的字节变化单独触发非确定性错误", context => {
  const { sdk, verify } = candidate(context)
  appendFileSync(path.join(sdk, "generate.mjs"), '\nwriteFileSync(output, script + process.pid)\n')
  const unstable = verify()
  assert.equal(unstable.status, 1)
  assert.match(unstable.stderr, /两次独立生成的模板字节不同/)
})

test("即使生成与交付同步也拒绝重复的替换点", context => {
  const { sdk, verify, template } = candidate(context)
  appendFileSync(path.join(sdk, "src/installation.js"), '\nvoid "__JBK_SLOT__"\n')
  const generated = spawnSync(process.execPath, ["generate.mjs", template], { cwd: sdk })
  assert.equal(generated.status, 0)
  const duplicate = verify()
  assert.equal(duplicate.status, 1)
  assert.match(duplicate.stderr, /__JBK_SLOT__/)
})
