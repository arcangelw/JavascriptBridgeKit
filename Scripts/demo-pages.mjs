import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import { readFileSync, writeFileSync } from "node:fs"

const root = new URL("../Examples/BridgeDemo/", import.meta.url)
const source = name => readFileSync(new URL(`WebAssets/${name}`, root), "utf8").trimEnd()
const css = `\n${source("theme.css")}\n`
const hash = createHash("sha256").update(css).digest("base64")
const writing = process.argv[2] === "--write"
assert.ok(writing || process.argv[2] === "--check", "用法为 node Scripts/demo-pages.mjs --check 或 --write")

function replaceOnce(text, pattern, content) {
  assert.equal(text.match(pattern)?.length, 1, `模板应包含唯一的 ${pattern}`)
  return text.replace(pattern, () => content)
}

for (const name of ["index", "shop", "denied"]) {
  const file = new URL(`App/Web/${name}.html`, root)
  const input = readFileSync(file, "utf8")
  let output = replaceOnce(input, /<style>[\s\S]*?<\/style>/g, `<style>${css}</style>`)
  output = replaceOnce(output, /style-src 'sha256-[^']*'/g, `style-src 'sha256-${hash}'`)
  if (name !== "denied") {
    output = replaceOnce(output, /<section id="inventory"[\s\S]*?<\/section>/g, source("inventory.html"))
    output = replaceOnce(output, /<script id="inventory-logic">[\s\S]*?<\/script>/g,
      `<script id="inventory-logic">\n${source("inventory.js")}\n</script>`)
  }
  if (writing) writeFileSync(file, output)
  else assert.ok(input === output, `${file.pathname} 与共享资源不一致，请运行 node Scripts/demo-pages.mjs --write`)
}
console.log("三页内联样式和 CSP style-src 摘要、index 和 shop 两页的库存 HTML 与脚本片段均与共享资源一致")
