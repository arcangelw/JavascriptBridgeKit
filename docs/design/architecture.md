# JavascriptBridgeKit 架构

一个 `WebBridge` 关联一个 `WKWebView`。**原生方法随实例存在，通信会话随主文档切换。** 同一视图重载后，原生方法仍在，网页需要重新握手。替换整个实例时，业务方需要重新安装原生方法。

接入 App 先看[双向回显](../agent-integration.md)或[宿主视图与代理](host-integration-design.md)。排查一次调用时，先确认它属于哪份文档，再查看哪一端仍在等待。

## 从哪里读源码

SwiftPM 对外提供一个运行时模块。两个公开入口都经由 [WebBridge](../../Sources/JavascriptBridgeKit/Public/WebBridge.swift) 组装同一套对象。`WebKit` 层采集真实视图和导航信息，`Engine` 依据值和单调时间作决定，`Runtime` 在 `MainActor` 上执行这些决定。

| 想查的问题 | 负责的实现 |
| --- | --- |
| 谁安装和卸载脚本，谁保留代理 | [ContentInstallation](../../Sources/JavascriptBridgeKit/WebKit/ContentInstallation.swift) 管理控制器、安装标记和通道。[PageTransport](../../Sources/JavascriptBridgeKit/WebKit/PageTransport.swift) 保留便捷入口的默认代理。 |
| 两次相同 URL 的加载如何区分 | [NavigationAdapter](../../Sources/JavascriptBridgeKit/WebKit/NavigationAdapter.swift) 为导航对象分配序号。[SessionMachine](../../Sources/JavascriptBridgeKit/Engine/SessionMachine.swift) 决定代际、阶段和后续命令。 |
| 哪份文档可以调用原生方法 | [MessageEndpoint](../../Sources/JavascriptBridgeKit/WebKit/MessageEndpoint.swift) 核实消息身份。[OriginPolicy](../../Sources/JavascriptBridgeKit/Engine/OriginPolicy.swift) 比较来源。[DocumentSession](../../Sources/JavascriptBridgeKit/Engine/DocumentSession.swift) 保存当前绑定。 |
| 何时通知观察者或结束会话 | [BridgeRuntime](../../Sources/JavascriptBridgeKit/Runtime/BridgeRuntime.swift) 管理计时、激活、通知和清理。[RuntimeClock](../../Sources/JavascriptBridgeKit/Runtime/RuntimeClock.swift) 提供时间和定时任务。 |
| 谁处理方法名、载荷和错误 | [MethodRegistry](../../Sources/JavascriptBridgeKit/Calls/MethodRegistry.swift) 保存处理器。[Wire](../../Sources/JavascriptBridgeKit/Wire/) 校验原文、组装信封并编解码业务类型。 |
| 网页入口和类型在哪里 | [WebSDK 源码](../../WebSDK/src/) 生成唯一的 [bridge.js](../../Sources/JavascriptBridgeKit/Resources/bridge.js)。[类型包](../../WebSDK/types/README.md) 只提供声明。 |

## 从加载到就绪

1. **开始导航。** 宿主或默认代理同步转发 `.started(navigation)`。适配器以对象身份分配序号，用弱键保留映射。首次收到一个新导航时，状态机递增 `generation`，结束旧会话并进入 `.navigation`。重复开始和旧导航的迟到开始都沿用原序号。
2. **提交主文档。** `.committed(navigation)` 必须对应当前已开始的导航。状态机核对最终 HTTPS 来源，创建随机 `session` 和十秒激活期限，进入 `.activating`。没有转发 `didCommit` 时，这个期限尚未开始。
3. **激活网页。** 原生向主 frame 发送固定函数体，核对协议、规范化来源及本次安装标记。找不到 SDK 时，首次返回 `missing` 和 `didFinish` 两个条件都满足后可补试一次。两次尝试共用原期限。
4. **绑定文档。** [网页握手](../../WebSDK/src/residence.js) 携带 `generation`、`session`、`document` 及能力列表。原生核验三项身份，首次绑定时记住 frame，回复能力交集。相同握手复用结果。网页应用回复后即可发起调用，即使原生的激活回调还在途中。
5. **通知宿主。** 原生收到激活完成回调后，复核会话、激活尝试、来源、期限和返回的文档 ID，才发布 `.ready`。网页业务方法的注册时机由网页决定。`didFinish`、桥接就绪和业务数据已显示分别检查。

`generation` 在实例内递增，内容进程终止也会推进它。`session` 对应一次成功通过来源检查的提交。`document` 由网页为当前 Document 生成。从往返缓存（BFCache）恢复时，`document` 可以相同，新会话仍须重新握手。`pageshow(persisted)` 和新代激活无论谁先到，都只开启一次新的页面驻留。同一文档内未触发新导航的历史变化保留原会话。

## 跟踪一次业务请求

### 网页调用 Swift

网页通过 `.page` 的带回复通道投递 JSON 文本。端点核对控制器、视图、通道、内容世界和主 frame，再比较 `securityOrigin`、frame 请求 URL、当前视图 URL 与允许列表。HTTPS 主机按 ASCII DNS 标签比较，包含 `xn--` 标签。主机转为小写，默认端口 443 省略。

[入站处理](../../Sources/JavascriptBridgeKit/Runtime/BridgeRuntime+Incoming.swift) 检查信封和会话。[Executions](../../Sources/JavascriptBridgeKit/Calls/Executions.swift) 依次校验名称、重复 ID、容量和方法是否存在，随后为请求占位。自定义 `init(from:)` 可能在解码期间触发导航或关闭实例。解码后、调用业务前，处理器再次检查执行记录、取消、期限与授权。

允许列表中的页面及同页脚本能使用相同的原生方法。不同权限的站点应使用独立实例。用户身份、商品访问权等由业务处理器另行验证。

### Swift 调用网页

[出站处理](../../Sources/JavascriptBridgeKit/Runtime/BridgeRuntime+Outgoing.swift) 在编码前固定会话并计算期限，编码后再次验证原目标。`PageTransport` 把报文作为 `callAsyncJavaScript` 的命名参数传入握手时绑定的 frame。投递模板复核 HTTPS、来源、安装标记、`session` 和 `document`。目标失效时不得改投当前主文档。

| 返回内容 | 当前请求和会话如何处理 |
| --- | --- |
| 成功信封中的 `value: null` | 合法空结果，调用方可用 `BridgeNull` 解码。事件用它确认同步分发。 |
| 失败信封中的 `navigationChanged` | 只结束对应请求。单次 WebKit 投递错误也只影响该请求。 |
| 当前业务投递模板返回裸 `null` | 目标失配，结束当前会话，发布 `.failed(.navigationChanged)`。下次正常调用得到 `notReady`。 |
| 旧会话的迟到回调 | 仅归还原传输令牌，不能完成新请求或改变新会话。 |

收发时若发现当前视图偏离握手来源，原会话立即结束。即使两个来源都在允许列表内，也不能跨站沿用同一次握手。

## 取消、换页与资源释放

一次 `timedOut` 只能说明本端的等待已经到期。远端写入可能已经发生。排查 `busy` 时应分别检查以下记录。

| 记录 | 释放条件 | 仍可能存在的工作 |
| --- | --- | --- |
| [出站等待](../../Sources/JavascriptBridgeKit/Calls/PendingCalls.swift) | 完成、取消、到期或会话结束时，首个取得等待记录的一方结算一次 | 传输或对端处理器可能仍在运行 |
| 入站执行 | 原处理器真正退出才释放请求 ID 和执行名额 | 协作式取消需要处理器响应，未退出的执行会占用后续请求的容量 |
| [传输槽](../../Sources/JavascriptBridgeKit/WebKit/TransportSlots.swift) | WebKit 回调、网页 `postMessage` Promise 结算，或原生整条通道退役 | 普通换页不会提前归还原生传输槽 |

每端最多同时等待 32 个业务请求、执行 32 项业务。每个发送端另有 32 个业务传输槽、1 个握手槽和 1 个控制槽。取消或退役通知共用控制槽，满时放弃本次通知。持续占满时，宿主可以让原实例失效并替换整个视图与 bridge。

**重入时如何保护新会话？** 状态机先提交状态并返回有序命令。运行时先取走旧计时器、等待记录和投递目标，再执行清理。`Task.cancel()`、状态观察者及其捕获对象的析构都可能同步触发 `invalidate()`。Runtime 先交换观察者存储，再释放旧闭包。发布终态时先取走当前观察者，再通知一次。外层清理必须完成，但转换序号一旦改变，外层剩余的通知和激活命令都失去效力。[重入测试](../../Tests/JavascriptBridgeKitTests/SessionTests.swift) 可复现这类时序。

**网页怎样发现原生已经关闭？** 原生尽力向旧 frame 发送 `retire`。网页还可从带 `retired: true` 的回复、通道断联或再次调用 `ready()` 发出的 `confirm` 发现会话已结束。冻结的文档要等恢复调度。详细时序见[通信协议](../../Contracts/v1/README.md)。

## 业务模块和数据

`WebBridge.install` 先在 `BridgeMethodBatch` 中暂存方法。构造闭包返回后，运行时重新检查实例与活动表，整批以同一身份提交。`WebBridge.unregister(_:)` 按名称移除当前方法。`BridgeRegistration.uninstall()` 只撤销仍属于本批的方法，其他模块重用同名后也能安全卸载原批次。已开始的调用继续使用原闭包。普通换页保留注册，实例关闭清空方法表。

两端先检查原始 JSON，再交给业务类型。Swift 在 `NSString` 转为 `String` 前检查 UTF-16 配对。网页和 Swift 都按实际传输的报文计算字节预算。内部为 DTO 解码生成的 `Data` 可以更大。数值精度、重复键和错误分类见[报文限制](../../Contracts/v1/README.md#数据与预算)。

继续阅读 [宿主接入](host-integration-design.md) · [设计与验收矩阵](rebuild-plan.md) · [Apple 平台依据](apple-platform-basis.md) · [按改动选择检查](implementation-plan.md)
