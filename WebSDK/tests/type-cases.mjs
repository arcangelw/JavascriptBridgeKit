import assert from "node:assert/strict"
import { pathToFileURL } from "node:url"

const setup = [
  'import type { JavascriptBridge } from "javascriptbridgekit-types"',
  "declare const sdk: JavascriptBridge",
  "declare const raw: unknown"
]

const invalid = [
  [2322, "const unchecked: JavascriptBridge = window.JavascriptBridge"],
  [2540, "window.JavascriptBridge = sdk"],
  [2339, 'sdk.emit("app.notice", null)'],
  [2345, 'sdk.register("web.empty", () => {})'],
  [2345, 'sdk.call("native.echo", new Date())'],
  [2322, 'sdk.call("native.echo", null, { signal: true })'],
  [2339, 'sdk._activate(1, "")'],
  [2339, 'sdk._receive("{}")'],
  [2339, "sdk._sessionID"],
  [2339, "sdk._documentID"],
  [2339, "sdk.__jbkOwner"],
  [2307, 'import type { JsonValue } from "javascriptbridgekit-types/index"'],
  [2307, 'import type { CallOptions } from "javascriptbridgekit-types/index.d.ts"'],
  [1484, 'import { BridgeReady } from "javascriptbridgekit-types"'],
  [18046, "raw.quantity"],
  [2322, "const snapshot: { quantity: number } = raw"],
  [2322, 'const invalidQuantity: { quantity: number } = { quantity: "7" }'],
  [2322, 'const invalidSKU: { sku: "A1" } = { sku: "B2" }'],
  [2322, 'const unverified: { quantity: number } = await sdk.call("inventory.read", { sku: "A1" })']
]

export function checkInvalidTypes(compile) {
  const statements = [...setup, ...invalid.map(([, source]) => source)]
  const output = compile(statements.join("\n") + "\n")
  const diagnostics = [...output.matchAll(/^negative\.ts\((\d+),\d+\): error TS(\d+):/gm)]
  const observed = diagnostics.map(([, line, code]) => [Number(line), Number(code)])
  assert.deepEqual(observed, invalid.map(([code], index) => [index + setup.length + 1, code]), output)
  assert.equal(output.match(/error TS\d+:/g)?.length, invalid.length)
  return diagnostics.map(([, line, code]) => ({ source: statements[Number(line) - 1], diagnostic: `TS${code}` }))
}

export async function checkInventory(output) {
  const { inventoryRequest, inventorySnapshot } = await import(pathToFileURL(output))
  const invalidSKUs = [undefined, null, "", " A1", "A1 ", "B2", 1, ["A1"]]
  const validQuantities = [0, 7, 8, Number.MAX_SAFE_INTEGER]
  const invalidSnapshots = [
    undefined, null, true, 7, ["7"], {}, Object.create({ quantity: 7 }),
    { get quantity() { throw new Error("不应求值") } },
    ...["7", -1, 0.5, NaN, Infinity, true, null, Number.MAX_SAFE_INTEGER + 1].map(quantity => ({ quantity }))
  ]
  assert.deepEqual(inventoryRequest("A1"), { sku: "A1" })
  for (const sku of invalidSKUs) assert.throws(() => inventoryRequest(sku), /sku/)
  for (const quantity of validQuantities) assert.deepEqual(inventorySnapshot({ quantity }), { quantity })
  for (const value of invalidSnapshots) assert.throws(() => inventorySnapshot(value), /quantity/)
  return { validSKUs: 1, invalidSKUs: invalidSKUs.length, validQuantities, invalidSnapshots: invalidSnapshots.length }
}
