# 设计与验收矩阵

开发者可以在自己的 `WKWebView` 中增加业务方法，再撤掉桥接并继续使用原页面。验收时先走一次「自建视图与代理」，再按改动范围挑选下面的边界场景。这里列出**预期行为**，已验证的设备、结果与缺口见[验证指南](../verification.md)。

## 六个离线场景

打开 [BridgeDemo.xcodeproj](../../Examples/BridgeDemo/BridgeDemo.xcodeproj)，在[场景目录](../../Examples/BridgeDemo/App/DemoCatalog.swift)分别选择 UIKit 和 SwiftUI。两套界面共用业务状态。每次观察实际网页、原生操作结果和时间线，核对方向、实例和代际。

| 场景与源码 | 操作 | 应观察到的结果 |
| --- | --- | --- |
| [第一次调用](../../Examples/BridgeDemo/App/Echo.swift) | 在网页和原生分别输入不同文本，双向回显 | 两次回复分别匹配各自的输入。错误后仍可再次调用。 |
| [订阅、取消与超时](../../Examples/BridgeDemo/App/Web/index.html) | 先订阅、发事件，再解除订阅、重复发送。分别取消长调用和等待到期 | 解除后计数不变。取消和超时有独立结果，之后仍可回显。 |
| [自建视图与代理](../../Examples/BridgeDemo/App/ShopPage.swift) | 读取库存、入库、解绑，再触发业务链接、弹窗、宿主通道并打开新文档 | 库存从 7 变为 8。解绑后原视图继续工作，链接和弹窗每次只处理一次。新文档没有 SDK，业务脚本顺序不变。 |
| [库存模块](../../Examples/BridgeDemo/App/InventoryModule.swift) | 入库后读取异常样本，卸载再读，重装再读 | 错误的数量类型不能覆盖有效值。卸载后返回 `methodNotFound`，重装后读到 8。 |
| [导航与恢复](../../Examples/BridgeDemo/App/DemoRecovery.swift) | 连续挂起旧调用，进入拒绝页，重载后释放旧结果。另试挂起后立即关闭 | 主文档来源被拒（`forbiddenOrigin`），原生业务进入数为零。网页未握手，`native.denied` 在本地返回 `notReady`，未向原生发送。重载后可调用，迟到结果不改新页。关闭后页面可释放。 |
| [两个业务视图](../../Examples/BridgeDemo/App/DemoSession.swift) | A 接收事件，重建 B，再用 A 回显。窄屏来回切换 | A 的计数和可用性不变。切换当前显示的视图不会销毁另一个实例。 |

## 导航和会话

用[状态机测试](../../Tests/JavascriptBridgeKitTests/EngineTests.swift)控制时间和事件次序，再用[宿主测试](../../Examples/BridgeDemo/Tests/BrowserTests+Session.swift)核对实际 WebKit 行为。本文的 A、B 表示不同的 `WKNavigation` 对象。完整时序见[运行架构](architecture.md)。

| 输入或时序 | 预期结果 |
| --- | --- |
| `start(A) → start(B) → commit(B) → start(A)` | 保持 B。相同 URL 的新对象另计代际。已经退役的导航迟到提交、完成或失败都不覆盖当前状态和失败原因。 |
| 空导航或缺少开始回调 | 空开始、空提交和从未开始的提交使未关闭实例以 `navigationChanged` 失败。空完成忽略，空失败按当前导航失败处理。 |
| 当前已开始的导航提交 | 最终来源通过授权后创建会话、设置期限并进入 `.activating`。重复提交无效。没有提交时不启动激活计时。 |
| 页面偏离已绑定来源 | 即便新来源也在允许列表，原会话仍须结束。其他视图或子 frame 的消息单独拒绝。 |
| A 的激活仍占用传输槽，B 也尝试激活 | B 收到 `.failed(.busy)`。A 的迟到完成仅释放自己的令牌。 |
| 首次激活找不到入口，`didFinish` 早到或迟到 | 两个条件满足后只补试一次，期限不变。导航完成不直接发布 `.ready`。 |
| 网页发送 `ready`，原生激活回调尚未到达 | 同一三元组复用协商结果，不同文档不得重绑。网页应用回复后可以调用原生。原生须等激活回调复核通过才发布 `.ready`。 |
| 确认超时后原生首次投递 | 当前模板返回裸 `null` 时结束会话，后续正常调用得到 `notReady`。成功信封内的 `value: null` 仍有效。 |
| `pagehide` 后恢复 | 新代激活和 `pageshow(persisted)` 两种到达顺序都只开启一次握手。过期的首次等待不能被迟到激活复活。 |
| 内容进程终止或显式关闭 | 进程终止后可通过新导航恢复。`invalidate()` 进入终态，重复调用不重复通知。 |

## 容易漏掉的业务边界

| 风险 | 如何复验 |
| --- | --- |
| 宿主丢失策略或脚本 | 按[宿主接入](host-integration-design.md)分别检查错配、取消、绑定、解绑和同名全局冲突。用[真实回环 HTTPS](../../Examples/BridgeDemo/Tests/BrowserTests+Contract.swift)验证解绑前后的认证挑战。按实际挑战次数核对完成次数。 |
| 清理中触发新操作 | 在取消处理器中同步关闭实例。最终状态和最后通知都应为 `.invalidated`。解码期间关闭时，业务进入次数应为零。编码期间换页时，请求不得发往新文档。见[运行时测试](../../Tests/JavascriptBridgeKitTests/SessionTests.swift)。 |
| 旧模块误删新方法 | 同一批第二项冲突时，第一项也不能生效。A 注册、手动注销、B 复用名称后，再卸载 A，B 仍可调用。已开始的 A 处理器可独立退出。见[批量注册测试](../../Tests/JavascriptBridgeKitTests/BridgeRegistrationTests.swift)。 |
| 先结束等待，后收到回调 | 分别检查[等待与执行](../../Tests/JavascriptBridgeKitTests/CallsTests.swift)和[传输令牌](../../Tests/JavascriptBridgeKitTests/PageTransportTests.swift)。超时不能提前释放仍在执行的 ID，普通重载不能回收未完成的传输。控制槽满时另验主动确认。 |
| 迟到读取覆盖新库存 | 在[库存测试](../../Examples/BridgeDemo/Tests/BrowserTests+Inventory.swift)中延迟返回 7，先发事件 8，再释放 7。网页仍应显示 8。写入已生效但显示未同步时，只重新读取，避免重复入库。 |
| 类型或交付物偏离实际行为 | 按[协议](../../Contracts/v1/README.md)在两端运行共享向量。在仓库外安装[声明包](../../WebSDK/types/README.md)，分别以 `bundler` 和 `NodeNext` 编译正反例。两次生成的 SDK、随包模板和 App 内唯一脚本应逐字节一致。 |

## 页面显示和无障碍

**页面可见、桥接就绪和业务成功分别验收。** [DemoPageLoading](../../Examples/BridgeDemo/App/DemoPageLoading.swift) 在受控页面完成导航后检查正文布局，再请求一个点的快照以等待屏幕更新。只有当前导航能通过该回调撤下占位。失败、隐藏和独立显示期限另行处理。来源拒绝页也要正常显示。

| 检查范围 | 验收方法 |
| --- | --- |
| 冷启动与首帧 | 分别录制深色、浅色下的启动屏、单窗口建窗、目录、允许页、商店、拒绝页、重载、往返缓存恢复及进程终止后重载。出现闪白时逐帧定位启动背景、原生占位或网页底色。 |
| 原生与网页配色 | 对照 [DemoStyle](../../Examples/BridgeDemo/App/DemoStyle.swift) 和[共享样式](../../Examples/BridgeDemo/WebAssets/theme.css)，分别开关增强对比度。正文和操作文字目标至少 4.5∶1。系统浅色背景可以呈现白色，SDK 不给宿主强制指定主题。 |
| 滚动与外观切换 | 单独检查滚动越界、输入过程中切换外观和前后台切换。输入、有效数据及代际应保留。对照 [Apple 平台依据](apple-platform-basis.md) 区分滚动底色和首帧呈现。 |
| 字号与交互 | 小屏、横屏和 iPad 窄窗口分别使用最大辅助字号。主要原生触控区目标至少 44 × 44 pt。验证 VoiceOver 焦点与朗读顺序、降低透明度及禁用原因。 |

[库存交互稿](appearance-preview.html) 可以离线检查不同宽度、对比度和异常状态。真实首帧、系统设置和触控体验以目标环境实测为准。

维护者可按[改动范围](implementation-plan.md)选择自动检查，并在[验证指南](../verification.md#发布前验证)中核对最低工具链、系统与真机证据。
