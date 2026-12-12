# Web SDK

App 通过 SwiftPM 携带 [bridge.js](../Sources/JavascriptBridgeKit/Resources/bridge.js)，在 `WKWebView` 主文档开始时注入 `window.JavascriptBridge`。网页直接使用这个对象。普通 App 和离线 Demo 构建无需 Node 或生成步骤。

## 网页接入

第一次接入可用[双向回显](../docs/agent-integration.md#双向回显)核对两个方向。TypeScript 项目从[声明包](types/README.md)根入口执行 `import type`，运行时由 App 提供。方法名、数据限制和错误码见 [v1 通信契约](../Contracts/v1/README.md)。

| 时机 | 网页需要做什么 |
| --- | --- |
| 主文档启动 | 用自有属性描述符检查 `window.JavascriptBridge` 和所需方法，避免触发同名 getter。缺失时提示用户在 App 打开，占名冲突时停用交互。尽早 `register` 网页方法、用 `on` 订阅事件，捕获同步异常。 |
| 发起调用 | 等待 `ready()`，再 `call` 并检查返回字段。两者都可能拒绝。就绪后再次 `ready()` 会发起会话确认，适合在恢复交互时使用。 |
| 取消工作 | 发起方创建 `AbortController`，给 `call` 的第三个参数传 `{ signal: controller.signal }`，需要取消时调用 `controller.abort()`。网页处理原生请求时，把处理器第二个参数中的 `signal` 传给耗时操作。 |
| 离开或恢复 | `pagehide` 时清理页面任务。从往返缓存恢复时在 `pageshow` 的 `event.persisted` 分支重新等待就绪。同一文档的注册和未撤销订阅仍在，避免重复安装。 |

如果调用失败，先区分 SDK 缺失、握手失败与单次业务错误。`window.JavascriptBridge` 仍存在时，宿主也可能已经解绑。参见[故障定位](../docs/agent-integration.md#故障定位)。

## 修改与验证

维护者在仓库根使用 Node 22 和 npm。完整环境与产物路径见[验证指南](../docs/verification.md)。

1. 在 [src/](src/) 修改运行时。新增模块时同步更新 [generate.mjs](generate.mjs) 的有序清单。执行 `npm --prefix WebSDK run generate`，由生成器将源码合并到同一严格模式闭包。
2. 执行 `Scripts/verify.sh web`。[模板检查](verify-template.mjs)在两个独立进程中生成临时文件，逐字节比对两份输出及交付模板，核对三个替换点。负例覆盖漏生成、非确定性输出与重复占位符。Node 行为测试直接加载交付模板。
3. 同一阶段会从 `.tgz` 安装类型包，在仓库外的干净目录执行 `npm ci --offline`。[消费测试](tests/package-consumer.mjs)会拼接类型包 README 的全部 `ts` 代码块与 `consumer.ts`，用两种 ESM 配置核对编译、反例诊断、类型导入擦除和库存校验。[重入测试](tests/reentry.test.mjs)还会单独运行首个 `ts` 代码块，核对 `web.echo` 输入输出、占名冲突、接口失效、页面恢复和处理器交接。修改示例时保留首块独立运行能力。
4. 改动交付模板后，在有 Xcode 的环境运行 `Scripts/verify.sh consumer`，核对 App 内只有一份脚本且与模板字节相同。

## 运行时边界

| 维护源 | 责任 |
| --- | --- |
| `installation.js`、`api.js` | 仅在主文档安装，保留已有描述符。`__JBK_CHANNEL__` 对应通道，`__JBK_SLOT__` 对应原生查找槽，`__JBK_STAMP__` 对应所有者。注册表随文档保存。 |
| `json.js`、`protocol.js` | 在构造对象时按解转义后的键检查 NFC 重复，检查原始码元与解码后的字符串。发送时只读数据属性，按实际信封计算预算。 |
| `residence.js` | 管理激活、首次等待、共享确认与退役。SDK 在捕获阶段处理恢复。更早的宿主监听器调用 `ready()` 时，用文档开始时保存的 `window.event` 访问器核对当前窗口正在派发的 `pageshow(persisted)`。若宿主预先遮蔽了访问器，则按下述派发顺序判断。SDK 保留宿主和网页的同名变量。 |
| `deadline.js`、`transport.js` | 单调时钟决定逻辑期限。业务、握手和控制通道分别限额，物理发送完成才归还名额。 |
| `outbound.js` | 读取业务选项前固定驻留，投递、中止事件、回复和到期时复核 `signal.aborted` 及等待身份。支持时用 `AbortSignal.any` 独立跟随。直接监听时若传播受阻，可能等到回复、传输失败或到期才发现中止。断联时先取走旧驻留的等待，再逐笔检查未结算请求的中止状态。迟到的终态回复只影响发出请求的驻留。 |
| `inbound.js` | 调用处理器及每个监听器前复核执行身份与期限。控制器中止只结算等待，异步处理器真实退出后才释放 ID 和执行名额。 |

没有窗口事件访问器时，`pagehide` 派发中的调用直接收到原终止原因。其余处于隐藏期的调用各自临时登记 `pageshow` 捕获和普通监听器。若捕获监听器被调用，说明等待早于该次派发，仍按原原因结束。只有在捕获阶段已经开始后登记的监听器，才会跳过捕获、赶上同一次派发的普通阶段，此时可跟随恢复握手。两阶段间的微任务不会提前结束等待。派发结束或定时器先运行时清理临时监听器。
