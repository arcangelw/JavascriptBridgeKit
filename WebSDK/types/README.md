# javascriptbridgekit-types

这个包只提供 [TypeScript 声明](index.d.ts)。App 在 `WKWebView` 主文档起始注入 `bridge.js`。网页从包根用 `import type` 引入类型，从 `window.JavascriptBridge` 取得运行时。普通浏览器、子页面或安装冲突时可能拿不到 SDK。

## 离线交付

维护者在 JavascriptBridgeKit 仓库根执行 `npm pack ./WebSDK/types --pack-destination /tmp`，将生成的 `javascriptbridgekit-types-0.1.0.tgz` 交给前端。前端把文件放到项目的 `vendor/`，在项目根执行以下命令。

```sh
npm install --save-dev ./vendor/javascriptbridgekit-types-0.1.0.tgz
```

保留 tarball、`package.json` 和 `package-lock.json` 供干净环境执行 `npm ci`。包只导出根声明，编译后不应再有对 `javascriptbridgekit-types` 的导入。

声明使用内置 `NoInfer`，防止从赋值目标反推调用结果。仓库以 TypeScript 5.9.3 验证，开启 `strict` 和 `verbatimModuleSyntax`，包含 `ES2022` 与 `DOM` 类型库。已覆盖以下 ESM 配置。

| `module` | `moduleResolution` | 项目设置 |
| --- | --- | --- |
| `ESNext` | `bundler` | 由打包器处理 ESM |
| `NodeNext` | `NodeNext` | `package.json` 设置 `"type": "module"` |

## 库存消费示例

**宿主约定**　App 在加载前注册 `inventory.read`，接受 `{"sku":"A1"}`，返回 `{"quantity":7}`。有 `events` 能力时，库存变化由 Swift 发送 `inventory.changed`，载荷与读取结果同形。页面还注册 `web.echo` 供宿主回显。

**网页入口**　把示例保存为 `inventory.ts` 并编译为 ESM。将以下元素和编译后的 `inventory.js` 放到宿主允许的 HTTPS 页面，按实际输出路径调整 `src`。

```html
<output id="quantity">待确认</output>
<output id="status">等待握手</output>
<button id="reload" type="button" disabled>重读库存</button>
<script type="module" src="./inventory.js"></script>
```

先订阅再读取，避免错过首次查询期间的变化。`call<T>` 的泛型由调用方指定，无法验证实际响应。这里先将结果视为 `unknown`，让读取和事件共用一份校验。

```ts
import type { JavascriptBridge, Unsubscribe } from "javascriptbridgekit-types"

export function inventoryRequest(sku: unknown): { sku: "A1" } {
  if (sku !== "A1") throw new Error("sku 必须为 A1")
  return { sku }
}

export function inventorySnapshot(raw: unknown): { quantity: number } {
  const quantity: unknown = raw !== null && typeof raw === "object" && !Array.isArray(raw)
    ? Object.getOwnPropertyDescriptor(raw, "quantity")?.value
    : undefined
  if (typeof quantity !== "number" || !Number.isSafeInteger(quantity) || quantity < 0) {
    throw new Error("quantity 必须是非负安全整数")
  }
  return { quantity }
}

function describe(error: unknown): string {
  if (error instanceof Error && "code" in error) return `桥接失败（${String(error.code)}）`
  return error instanceof Error ? error.message : "库存操作失败"
}

export function mountInventory(quantity: HTMLElement, status: HTMLElement, reload: HTMLButtonElement) {
  const sdk: JavascriptBridge | undefined = window.JavascriptBridge
  reload.disabled = true
  if (!sdk) {
    status.textContent = "此页面需要 App"
    return
  }

  const life = new AbortController()
  const { signal } = life
  const active = () => !signal.aborted && window.JavascriptBridge === sdk
  let revision = 0
  let off: Unsubscribe | undefined

  const apply = (raw: unknown) => {
    if (!active()) return
    const snapshot = inventorySnapshot(raw)
    revision++
    quantity.textContent = String(snapshot.quantity)
    status.textContent = "已更新"
  }

  const read = async () => {
    const ticket = ++revision
    const current = () => active() && ticket === revision
    try {
      const ready = await sdk.ready()
      if (!current()) return
      const raw: unknown = await sdk.call("inventory.read", inventoryRequest("A1"), { signal })
      if (!current()) return
      apply(raw)
      if (!ready.capabilities.includes("events")) status.textContent = "请手动重读库存"
    } catch (error) {
      if (current()) status.textContent = describe(error)
    }
  }

  const dispose = () => {
    if (signal.aborted) return
    revision++
    off?.()
    reload.disabled = true
    reload.removeEventListener("click", read)
    window.removeEventListener("pagehide", dispose)
    life.abort()
  }

  try {
    off = sdk.on("inventory.changed", raw => {
      try {
        apply(raw)
      } catch (error) {
        if (active()) status.textContent = describe(error)
      }
    })
  } catch (error) {
    dispose()
    status.textContent = describe(error)
    return
  }
  window.addEventListener("pagehide", dispose, { once: true })
  reload.addEventListener("click", read)
  reload.disabled = false
  void read()
  return dispose
}

if (typeof window !== "undefined") {
  try {
    window.JavascriptBridge?.register("web.echo", (value, context) => context.signal.aborted ? null : value)
  } catch (error) {
    console.error("注册 web.echo 失败", describe(error))
  }

  const mount = () => mountInventory(
    document.querySelector<HTMLElement>("#quantity")!,
    document.querySelector<HTMLElement>("#status")!,
    document.querySelector<HTMLButtonElement>("#reload")!
  )
  mount()
  window.addEventListener("pageshow", event => {
    if (event.persisted) mount()
  })
}
```

## 验证与排查

| 操作 | 页面预期和处理 |
| --- | --- |
| 在普通浏览器打开 | SDK 缺失时显示「此页面需要 App」，重读按钮禁用。安装声明包不会注入脚本。 |
| 在 App 中打开 | 首次读取显示 `7`。宿主发送 `{"quantity":8}` 后显示 `8`，迟到的旧读取不能覆盖它。未协商 `events` 时可手动重读。 |
| 收到 `{"quantity":"7"}` | 状态栏提示数量无效，保留上次有效值。事件回执只确认同步分发，零监听也会成功。 |
| 宿主卸载库存模块后重读 | 显示 `methodNotFound`。重新安装模块后点「重读库存」。若原生写入已经生效，只需重新读取。 |
| 调用被中止或超时 | `cancelled` 或 `timedOut` 表示本次等待结束。对端可能仍在执行，业务处理器需主动响应中止。 |

`register` 和 `on` 可能同步抛错。`ready` 和 `call` 的失败通过 Promise 拒绝报告。首次 `ready()` 等待激活，就绪后再次调用会确认会话，并发确认共用一次请求。握手或确认超时后，本次页面驻留保留失败原因。

## 组件清理与恢复

每次挂载独立持有订阅、信号与操作序号。新读取、有效事件和清理会使旧读取失效。示例在 `pagehide` 清理，在往返缓存恢复时重新挂载。接入组件框架时，由组件保存并调用 `mountInventory` 返回的清理函数，避免与示例底部的自动挂载重复。

`web.echo` 由文档入口注册一次，缓存恢复时仍有效。`unregister("web.echo")` 会按名称删除当前处理器。交接时由当前所有者先注销，再由新所有者注册。旧组件只清理自己的订阅、监听和请求，以免误删接手者的方法。
