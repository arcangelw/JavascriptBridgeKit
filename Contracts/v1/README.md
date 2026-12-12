# 通信协议 v1

本文供维护运行时和核对跨端报文使用。接入业务时，Swift 使用 `WebBridge`，网页使用 `window.JavascriptBridge`。[双向回显](../../docs/agent-integration.md)和[类型包示例](../../WebSDK/types/README.md)演示了两端的公开接口。

[信封 Schema](envelope.schema.json) · [回显数据](echo.json) · [共享原始报文](../../Tests/JavascriptBridgeKitTests/Fixtures/v1.json) · [混合信封反例](../../Tests/JavascriptBridgeKitTests/Fixtures/ambiguous-envelopes.json)

## 请求与回复

每条请求和回复各传输一段 JSON 文本。以下是网页调用 `native.echo` 的完整请求。示例中的 UUID 仅用于展示格式，实际值来自握手和当前调用。

```json
{
  "v": 1,
  "kind": "call",
  "session": "535e4c2c-7d90-4da5-a592-2f1485919693",
  "document": "28233b4e-cb33-4757-b490-c902d220cc88",
  "id": "97b43b0d-0184-44ba-9008-6e4e1c7f66e2",
  "name": "native.echo",
  "payload": { "text": "你好" }
}
```

回复由本次 WebKit 调用关联，无需再传请求 ID。`native.echo` 成功时返回以下内容。

```json
{"v":1,"ok":true,"value":{"text":"你好"}}
```

接收端尚未注册该方法时返回失败信封。

```json
{"v":1,"ok":false,"error":{"code":"methodNotFound","message":"methodNotFound"}}
```

每个请求都包含 `v`、`kind`、`session` 和 `document`。表中只列出额外的必填字段。

| `kind` | 发起端 | 额外必填字段 | 成功回复 |
| --- | --- | --- | --- |
| `ready` | Web | 正安全整数 `generation`、字符串数组 `capabilities` | `value` 含协商的 `capabilities` |
| `confirm` | Web | 当前驻留的 `generation` | `value:null` |
| `retire` | Swift | 当前驻留的 `generation`、1 至 96 个 UTF-8 字节的原因码 `reason` | `value:null` |
| `call` | 双向 | `id, name, payload` | `value` 为业务返回值 |
| `event` | Swift | `id, name, payload` | `value:null`，零订阅也成功 |
| `cancel` | 双向 | 目标请求的 `id` | `value:null` |

`id`、`session`、`document` 使用小写 UUID v4。活跃请求的 ID 在同方向同会话内唯一，处理器实际退出后才可重用。接收端通过身份和信封检查后，对 `call` 依次检查名称、重复 ID、执行容量和方法是否存在。

`ready`、`confirm`、`retire` 可附带 `id` 和 `name`，`cancel` 必须带 `id`，可附带 `name`。接收端核实身份后，在绑定文档、确认握手、中止执行或结束驻留之前校验这些字段。`id` 格式错误或 `name` 不是字符串时返回 `invalidMessage`，字符串名称不合规时返回 `invalidName`。显式 `null` 也要校验。合法的附加字段不改变控制操作的目标或协商结果。见[控制报文共享样本](../../Tests/JavascriptBridgeKitTests/Fixtures/control-fields.json)。

SDK 发送 `call`、`event` 和 `cancel` 时省略 `generation`。这三类请求按 `session` 和 `document` 识别目标。若附带 `generation`，接收端只检查它是否为 1 至 `9007199254740991` 的整数，允许与当前代际不同。事件和取消仍需协商对应能力。`ready`、`confirm` 和 `retire` 必须携带 `generation` 并匹配当前代际。

原始报文中的越界数值在解析时即返回 `invalidPayload`。通过解析和会话检查后，`generation` 为零、负数、小数或非数值时返回 `invalidMessage`，不调用处理器、不分发事件，也不取消正在执行的请求。见 [Schema 与两端共用的代际样本](../../Tests/JavascriptBridgeKitTests/Fixtures/call-generation.json)。

调用名和事件名使用 ASCII 点分段，如 `native.echo`、`app.notice`。每段须以小写英文字母开头，后续允许大小写字母和数字。至少两段，总长不超过 96 字节，`bridge.` 为保留前缀。

顶层 `kind` 与 `ok` 互斥。请求禁止 `ok`，回复禁止 `kind`，即使多出的字段是 `null` 也应返回 `invalidMessage`。拒绝时不执行业务、不采纳终态标记。载荷内同名业务字段不受影响。

## 通道与握手

- **网页 → Swift** 在 `.page` 的安装通道上调用 `postMessage(wire)`。便捷入口使用 `javascriptBridgeKit`。自建视图使用 `jbk_` 加随机 32 位十六进制后缀。每条消息都要核对视图、控制器、通道、内容世界、frame、来源和会话。
- **Swift → 网页** 使用固定 `callAsyncJavaScript` 函数体和独立参数。每份安装通过专属属性定位 SDK，读取自有数据属性并检查安装标记。公开名或专属属性冲突时保留原描述符，跳过安装。宿主脚本、代理与通道的清理规则见[接入自有 WKWebView](../../docs/design/host-integration-design.md)。

每个实例用 `generation`、`session`、`document` 绑定当前文档。原生在新导航开始时推进代际，在通过授权的提交上创建 `session`。网页生成 `document`。同一文档从往返缓存恢复时可以保留 `document`。

1. 网页首次 `ready()` 等待 SDK 应用握手回复，相同三元组复用首次协商结果。协议默认支持双向 `call`。`events` 和 `cancel` 取双方能力交集，未知能力忽略。
2. 就绪后再次调用 `ready()` 会通过 `confirm` 核对当前三元组。并发确认共用一次请求。首次握手或确认超时后，本次页面驻留保留 `timedOut`。
3. `pagehide` 结束当前驻留和旧等待。往返缓存恢复时，宿主和网页在 `pageshow` 的 `event.persisted` 分支调用 `ready()`，包括先于 SDK 登记的捕获监听器，都等待新驻留。宿主或网页脚本定义全局变量 `event` 不影响恢复。如果新代激活先到，后续 `pageshow` 沿用该驻留。隐藏期间单独调用 `ready()` 只会得到原终止原因。

## 会话结束与请求取消

宿主关闭会话时立即结束本地等待，并尽力发送 `retire`。网页核对三元组后结束两向等待、请求中止执行并保留终止原因。Swift 给网页的失败回复可以携带顶层 `retired: true`，表示原请求所属会话已经结束。网页给 Swift 的回复不发送此标记。若通知丢失，后续终态回复、通道拒绝或确认到期也会关闭会话。冻结的页面要等恢复调度。

网页在向原生投递模板提供会话标识以及兑现业务回复前复核确认的绝对期限。即使定时器尚未获调度，确认过期也会关闭原驻留。下一次原生业务投递的固定模板返回裸 `null`。该投递仍属于当前会话时，Swift 结束其余等待并发布 `.failed(.navigationChanged)`，后续调用在本地返回 `notReady`。正常回复信封内的 `navigationChanged` 只结束对应请求。

Swift 调用方取消任务时，取消和回调在 `MainActor` 上竞争同一等待记录。先取走该记录的一方决定结果。若成功回复先于取消任务获调度，调用仍可能成功。已完成的调用不重复结算，也不补发取消通知。

网页的 `call` 以 `signal.aborted` 为准。单独派发 `abort` 事件不取消调用，也不影响后续真实中止。支持 `AbortSignal.any` 时，SDK 可通过独立信号跟随中止。直接监听共享信号时，如果其他监听器阻止事件传播，中止可能要等到回复、传输失败或到期时才被发现。断联时逐笔检查仍在等待的请求，已中止的返回 `cancelled`，其余返回 `transportError`，与传输失败的先后顺序无关。每个已发送的请求至多尝试一次取消通知。已确定的结果和终止原因不会被后续事件改写。

两端按各自单调时钟计算十秒期限，在定时任务获调度及业务开始前复核。每个发送端有 32 个业务传输槽、1 个握手槽（激活、`ready` 或 `confirm`）和 1 个控制槽（`cancel` 或 `retire`）。控制槽已满时放弃通知。收到取消确认时，处理器仍可能在执行。详见[等待、执行与传输的释放条件](../../docs/design/architecture.md#取消换页与资源释放)。

网页在分发开始时固定监听器集合，按订阅顺序同步调用。增删订阅只影响后续事件。若当前执行被取消、到期或页面驻留结束，SDK 停止调用剩余监听器。单个监听器的异常或异步拒绝由 SDK 独立处理。事件成功回执不等待异步工作完成，也不保证页面更新。

## 数据与预算

| 项目 | 规则 |
| --- | --- |
| 整条报文 | 按实际传输文本计算，最多 65,536 个 UTF-8 字节、32 层容器，包含外层信封。 |
| 编码与键名 | 检查原始 JSON 语法和 UTF-16 配对。解转义后相同或 NFC 等价的对象键视为重复。 |
| 数值 | 按 binary64 舍入，负零归零。拒绝非有限数、非零值下溢为零、舍入后绝对值超过 `9007199254740991` 的数。精确金额和长整数用字符串。 |
| 空值 | `call` 和 `event` 必须带 `payload`，成功回复必须带 `value`。空结果使用 `{"v":1,"ok":true,"value":null}`，Swift 对应 `BridgeNull`。 |
| Swift | `Date` 使用秒精度 ISO 8601，`Data` 使用 Base64。已验证的值在 DTO 解码时生成的内部 `Data` 可比传输文本更长。 |
| 网页 | 只接受纯 JSON 数据。拒绝 `undefined`、数组空槽、访问器、Symbol、BigInt、循环和自定义类实例。 |
| 错误字段 | `error.code` 和 `retire.reason` 为 1 至 96 个 UTF-8 字节，`error.message` 为 0 至 256 个 UTF-8 字节。 |

JSON Schema 的 `maxLength` 按字符计数。[Ajv 验证入口](../../WebSDK/contract-validator.mjs) 额外执行 `maxUtf8Bytes`。已解析的对象无法还原重复键或数值原文，原始报文仍需通过 [Swift 解析器](../../Sources/JavascriptBridgeKit/Wire/JSONParser.swift) 和[网页校验器](../../WebSDK/src/json.js)。

## 错误码

错误码反映本端观察到的结果。例如收到退役通知时可得到 `invalidated`，通知丢失且通道已移除时可得到 `transportError`。Swift 将未识别的对端错误归入 `.unknown`，通过 `BridgeError.rawCode` 保留原值。

| 错误码 | 含义 |
| --- | --- |
| `invalidConfiguration`, `invalidName`, `duplicateMethod` | 来源或资源配置不合法，名称不合法，重复注册 |
| `forbiddenOrigin`, `forbiddenFrame` | 来源或 frame / 通道身份不符 |
| `invalidMessage`, `unsupportedVersion`, `unsupportedFeature` | 信封、JSON 语法或重复键错误，协议版本或可选能力不支持 |
| `duplicateRequest`, `methodNotFound` | ID 仍有执行记录，或未注册对应名称 |
| `invalidPayload`, `encodingFailed`, `payloadTooLarge` | 类型或数值不在范围，编码失败，整报文超过字节或深度限制 |
| `notReady`, `navigationChanged`, `processTerminated`, `invalidated` | 握手尚未完成，导航切换，进程终止，实例已关闭 |
| `busy`, `timedOut`, `cancelled` | 分类容量已满，到期，主动取消 |
| `handlerFailed`, `transportError` | 业务抛错，WebKit 调用失败 |

## 离线库存示例

`inventory.read` 接受 `{"sku":"A1"}`，成功返回 `{"quantity":7}`。网页先订阅 `inventory.changed`，再读取库存。读取和事件共用非负安全整数校验。宿主入库后发送快照 `{"quantity":8}`。迟到的读取、非法事件和演示用的字符串数量均不能覆盖 8。事件回执仅确认同步分发。写入完成但网页尚未同步时，重新读取库存。

Demo 用布尔事件 `inventory.availability` 通知模块装卸并作废正在等待的读取。卸载后再次调用 `inventory.read` 得到 `methodNotFound`，重装后读到同一份业务库存。模块按本次注册身份卸载，不影响其他所有者复用的同名方法。上述方法及事件均属于业务示例。
