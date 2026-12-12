import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { cpSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import path from "node:path"
import { fileURLToPath } from "node:url"
import { checkInvalidTypes, checkInventory } from "./type-cases.mjs"

const sdk = fileURLToPath(new URL("../", import.meta.url))
const repository = realpathSync(path.dirname(sdk))
const read = file => readFileSync(file, "utf8")
const writeJSON = (file, value) => writeFileSync(file, JSON.stringify(value, null, 2) + "\n")
const flags = ["--ignore-scripts", "--no-audit", "--no-fund", "--include=dev"]
const env = { ...process.env, NODE_PATH: "" }
const npm = (args, cwd) => execFileSync("npm", args, { cwd, env, encoding: "utf8" })
const modes = [
  { name: "bundler", module: "ESNext", moduleResolution: "bundler" },
  { name: "node", module: "NodeNext", moduleResolution: "NodeNext" }
]

function outsideRepository(directory) {
  const relative = path.relative(repository, realpathSync(directory))
  return relative === ".." || relative.startsWith(`..${path.sep}`) || path.isAbsolute(relative)
}

function install(work) {
  const producer = path.join(work, "producer")
  const vendor = path.join(producer, "vendor")
  mkdirSync(vendor, { recursive: true })
  const [packed] = JSON.parse(npm(["pack", "./types", "--ignore-scripts", "--json", "--pack-destination", vendor], sdk))
  assert.equal(packed.name, "javascriptbridgekit-types")
  assert.deepEqual(packed.files.map(file => file.path).sort(), ["README.md", "index.d.ts", "package.json"])
  const tarball = `vendor/${packed.filename}`
  const version = JSON.parse(read(path.join(sdk, "package.json"))).devDependencies.typescript
  writeJSON(path.join(producer, "package.json"), { name: "offline-consumer", private: true, type: "module" })
  npm(["install", "-D", `./${tarball}`, `typescript@${version}`, "--save-exact", "--prefer-offline", ...flags], producer)

  const clean = path.join(work, "clean")
  const inputs = ["package.json", "package-lock.json", tarball]
  for (const file of inputs) cpSync(path.join(producer, file), path.join(clean, file))
  assert.ok(outsideRepository(clean))
  npm(["ci", "--offline", ...flags], clean)
  const installed = path.join(clean, "node_modules", packed.name)
  assert.equal(realpathSync(installed), installed)
  const manifest = JSON.parse(read(path.join(installed, "package.json")))
  assert.deepEqual(manifest.exports, { ".": { types: "./index.d.ts" } })
  assert.equal(manifest.types, "./index.d.ts")
  assert.equal(manifest.dependencies, undefined)
  const lock = JSON.parse(read(path.join(clean, "package-lock.json")))
  assert.deepEqual(Object.keys(lock.packages).sort(), ["", `node_modules/${packed.name}`, "node_modules/typescript"])
  assert.equal(lock.packages[`node_modules/${packed.name}`].integrity, packed.integrity)
  assert.equal(lock.packages["node_modules/typescript"].version, version)
  const examples = [...read(path.join(installed, "README.md")).matchAll(/```ts\n([\s\S]*?)```/g)]
  assert.ok(examples.length > 0, "类型包应包含可编译的消费示例")
  const source = [...examples.map(match => match[1]), read(new URL("consumer.ts", import.meta.url))].join("\n")
  writeFileSync(path.join(clean, "consumer.ts"), source)
  console.log(`仓库外安装 ${clean}，npm ci --offline，${packed.filename} ${packed.integrity}`)
  return { clean, inputs, version, integrity: packed.integrity }
}

function compile(clean, config, negative) {
  const compiler = path.join(clean, "node_modules/typescript/bin/tsc")
  const result = spawnSync(process.execPath, [compiler, "-p", config, "--pretty", "false", "--listFiles"], {
    cwd: clean, env, encoding: "utf8"
  })
  const lines = result.stdout.split(/\r?\n/)
  const diagnostics = lines.filter(line => !path.isAbsolute(line)).join("\n")
  assert.equal(result.status, negative ? 2 : 0, result.stderr + diagnostics)
  const files = lines.filter(file => path.isAbsolute(file))
  assert.ok(files.every(file => realpathSync(file).startsWith(clean + path.sep)), "发现消费者目录外的声明")
  assert.ok(files.includes(path.join(clean, "node_modules/javascriptbridgekit-types/index.d.ts")))
  return diagnostics
}

async function verifyMode(clean, { name, module, moduleResolution }) {
  const config = `tsconfig.${name}.json`
  const outDir = `out-${name}`
  const compilerOptions = {
    target: "ES2022", lib: ["ES2022", "DOM"], types: [], strict: true, skipLibCheck: false,
    verbatimModuleSyntax: true, noEmitOnError: true, module, moduleResolution, outDir
  }
  writeJSON(path.join(clean, config), { compilerOptions, files: ["consumer.ts"] })
  compile(clean, config, false)
  const output = `${outDir}/consumer.js`
  const emitted = read(path.join(clean, output))
  assert.match(emitted, /window\.JavascriptBridge/)
  assert.doesNotMatch(emitted, /javascriptbridgekit-types|\b(?:import|require)\b/)
  const inventory = await checkInventory(path.join(clean, output))
  const negative = checkInvalidTypes(source => {
    writeFileSync(path.join(clean, "negative.ts"), source)
    writeJSON(path.join(clean, "negative.json"), {
      extends: `./${config}`, compilerOptions: { noEmit: true }, files: ["negative.ts"]
    })
    return compile(clean, "negative.json", true)
  })
  console.log(`${moduleResolution} 正例、${negative.length} 项编译反例、类型擦除及库存校验通过`)
  return { moduleResolution, config, output, inventory, negative }
}

async function verify(work, base) {
  const { clean, inputs, version, integrity } = install(work)
  const results = []
  for (const mode of modes) results.push(await verifyMode(clean, mode))
  writeJSON(path.join(clean, "verification.json"), {
    consumer: clean, offlineInstall: true, typescript: version, integrity, results
  })
  const evidence = path.join(mkdtempSync(path.join(base, "types-")), "clean")
  const files = [...inputs, "consumer.ts", "verification.json", ...results.flatMap(result => [result.config, result.output])]
  for (const file of files) cpSync(path.join(clean, file), path.join(evidence, file))
  console.log(`已筛选 ${files.length} 个证据文件，${evidence}`)
}

const temporary = outsideRepository(tmpdir()) ? tmpdir() : "/tmp"
assert.ok(outsideRepository(temporary), "找不到仓库外临时目录")
const work = realpathSync(mkdtempSync(path.join(temporary, "jbk-types-")))
try {
  await verify(work, process.env.BRIDGE_WEB_ARTIFACTS ?? temporary)
} finally {
  rmSync(work, { recursive: true, force: true })
}
