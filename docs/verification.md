# 本地验证指南

App 接入和运行离线 Demo 只需要 Xcode。打开 [BridgeDemo.xcodeproj](../Examples/BridgeDemo/BridgeDemo.xcodeproj)，选择 `BridgeDemo` 和模拟器，点击 Run。

维护者在仓库根目录手动执行检查。完整验证需要 Xcode 26.6、可用的 iPhone 模拟器、XcodeGen 2.49.0、Python 3、OpenSSL、Node 22 和 npm。将 `DEVELOPER_DIR` 改为本机安装路径，确认 `xcodegen --version` 输出 `Version: 2.49.0`。

```sh
export DEVELOPER_DIR=/Applications/Xcode-26.6.0.app/Contents/Developer
Scripts/verify.sh
```

只改网页时可单独运行 `Scripts/verify.sh web`，需要 Python 3、Node 和 npm。只检查原生工程时可运行 `Scripts/verify.sh style consumer ios package docs`。不带参数的命令会执行这六个阶段。[最低环境检查](#发布前验证)需要另行执行。

## 本地验证记录

2026-12-12，使用 Xcode 26.6（17F113）、Swift 6.3.3 和 iPhone 16 模拟器的 iOS 26.5（23F77）完成常规验证。以下为该次运行的结果。核对其他工作树时，可按[改动范围](design/implementation-plan.md)选择要重跑的阶段。

| 验证内容 | 实际结果 |
| --- | --- |
| 共享工程 | 94/94 通过，包含 45 个浏览器测试、40 个包测试和 9 个 UI 测试。零失败、零跳过。 |
| 独立 SwiftPM | 在包 scheme 下重新执行同一组 40 个包测试，全部通过，零跳过。 |
| Web 与类型包 | Node 22.23.1 下 61/61 通过，零跳过。`bundler` 与 `NodeNext` 各通过正例、19 个编译反例、导入擦除和库存校验。 |
| 工程与文档 | 格式、工程复现、无 Node 消费构建、指南两种默认隔离编译、资源字节比对、iPad 方向清单、严格 DocC 和 81 个显式公开符号的文档检查通过。 |

另用只导入公开产品的 App 验证库存从 7 变为 8、卸载与重装、原页解绑和新文档无 SDK。宿主的两个代理、消息通道、脚本顺序、业务链接和弹窗均可继续使用。

以下为独立的专项检查，不计入共享工程总数。

- iPhone 17e 深色横屏录屏覆盖 UIKit 与 SwiftUI 的库存、商店解绑、新文档、来源拒绝、重载和前进后退。逐帧检查 2,216 帧，将画面缩至 130 × 282，在横向和纵向采样区内统计灰度大于 238 的像素，最高占比为 8.99%。本次没有超过 30% 的帧。该检查用于发现大块闪白，不能排除其他设备上的短暂色差。
- 正式 App 全新安装后分别以深、浅外观冷启动。构建产物声明单窗口场景，启动日志未见 `UIScene` 生命周期警告。在 iPad mini 全屏模拟器中，网页输入时切换系统外观，原生和网页输入、最近结果均保留，短暂进入后台后可再次回显。
- iPhone SE（第三代）模拟器的 iOS 18.5（22F77）通过 13 个宿主测试和 3 个 UI 测试。该镜像默认启动时找不到 `libswiftWebKit.dylib`。仅在专项测试副本中把镜像自带的库目录转发给测试进程和 App，正式工程没有此设置。
- 分阶段检查了四组外观与对比度、最大辅助字号，以及受控终止 WebContent 后的重载回显。系统主动回收、长时间冻结、VoiceOver、降低透明度、越界回弹和 iPad 分屏仍待实测。

精确 Xcode 16.0 / Swift 6.0 编译、iOS 15.0 运行和真机验收仍需按[发布前验证](#发布前验证)补齐。

## 按改动选择验证

| 阶段 | 依赖及通过条件 |
| --- | --- |
| `style` | 使用 Xcode 26.6（17F113）的 swift-format 6.3.0 和 XcodeGen 2.49.0。检查 SwiftPM 清单、格式、场景清单、工程和共享 scheme 能否重现。 |
| `web` | 使用 Node 22 和 npm。[离线页检查](../Scripts/demo-pages.mjs)比对 `index.html`、`shop.html`、`denied.html` 的内联样式和 CSP `style-src` 摘要，另比对前两页的库存 HTML 与脚本片段。随后重建并比对静态模板，运行共享报文及重入测试。在仓库外从 tarball 安装类型包，分别以 `bundler` 和 `NodeNext` 编译示例、核对反例诊断、导入擦除与库存数据校验。 |
| `consumer` | 在新目录和无 Node 的系统工具路径下核对 Debug / Release 配置，编译一次 Debug App。检查 App 内 `bridge.js` 与三个 HTML 各一份且逐字节匹配，核对 iPad 四个方向且未要求全屏。提取[接入指南](agent-integration.md)的 Swift 代码，用公开产品编译回显和宿主工厂。支持 `-default-isolation` 的编译器分别指定 `nonisolated`、`MainActor`，其余使用编译器默认值。 |
| `ios` | 在真实 WKWebView 中运行宿主测试、同一工程中的包测试及 UI 交互。用 Python 3 和 OpenSSL 在本机启动临时 HTTPS 服务。 |
| `package` | 以独立 SwiftPM scheme 重新构建并执行包测试。这里的用例也纳入 `ios`，两个总数有重叠。 |
| `docs` | DocC 将警告视为错误。从显式公开符号逐项核对中文摘要、参数、返回值和异常，检查代理基类和六个回调可以覆写。 |

`web` 阶段还在 Node VM 中检查首页缺少 SDK 时的提示、拒绝页的授权快照和未发送状态，并运行类型包 README 的首个 TypeScript 示例，核对回显契约、接口冲突和页面恢复。片段比对和 VM 测试都不验证整份 HTML 或完整 CSP，也不执行浏览器的 `script-src` 策略。改动脚本加载策略后，应在 WKWebView 中打开受影响的页面验证交互。

用 `xcrun simctl list devices available` 查询设备。若要指定环境，可在命令前加 `SIMULATOR_UDID="$DEVICE_UDID" REQUIRE_RUNTIME=26.5`。HTTPS 用例需要脚本创建的端口和测试信任锚，单独在 Xcode 点这个测试不会自动启动服务。

`Scripts/verify.sh` 和转发到它的 `Scripts/verify-ios.sh`、`Scripts/verify-consumer.sh` 会打印本次的 `.artifacts/verify.*/` 目录。`environment.log` 记录环境、命令和退出码，`logs/` 保存分阶段输出。`ios` 和 `package` 分别生成 `BridgeDemo.xcresult` 和 `JavascriptBridgeKit.xcresult`。`web` 将类型包消费证据保存在该目录的 `types-*/clean/`，不保留消费工程的 `node_modules`。这些产物由本机维护者保管，未纳入 Git。

单独运行 `Scripts/verify-web.sh` 会直接执行 WebSDK 的模板、测试和类型包检查，跳过离线页片段比对，不创建统一入口的产物目录或 `environment.log`。[类型包消费脚本](../WebSDK/tests/package-consumer.mjs)在终端打印证据路径，默认放在仓库外的系统临时目录下的 `types-*/clean/`。自定义证据位置时，`BRIDGE_WEB_ARTIFACTS` 必须指向已有目录。脚本会先切换到 `WebSDK/`，相对路径以该目录为基准。建议在仓库根目录先执行 `mkdir -p .artifacts`，再用绝对路径运行 `BRIDGE_WEB_ARTIFACTS="$PWD/.artifacts" Scripts/verify-web.sh`。证据将写入仓库根目录下的 `.artifacts/types-*/clean/`。

HTTPS 服务仅向测试进程传递临时文件路径。脚本退出时移除临时文件、停止本次启动的服务，并关闭本次启动的模拟器。服务启动失败见 `logs/fixture.log`。

## 核对行为

| 场景 | 复验入口及预期结果 |
| --- | --- |
| 会话和导航 | [EngineTests](../Tests/JavascriptBridgeKitTests/EngineTests.swift) 和 [SessionTests](../Tests/JavascriptBridgeKitTests/SessionTests.swift) 控制时钟、文档、来源和通知顺序。清空或替换观察者时让捕获对象析构并同步关闭，终态至多通知一次。DTO 解码期间关闭不进入业务，编码期间切页不把请求发给新文档。 |
| 宿主和代理 | [安装测试](../Examples/BridgeDemo/Tests/BrowserTests+Installation.swift) 与 [契约测试](../Examples/BridgeDemo/Tests/BrowserTests+Contract.swift) 验证自建视图、脚本保留、重定向、实际认证挑战和来源拒绝。按实际挑战检查完成次数，解绑后在同一视图访问另一回环端口。 |
| 注册和执行 | [批量注册](../Tests/JavascriptBridgeKitTests/BridgeRegistrationTests.swift)、[执行记录](../Tests/JavascriptBridgeKitTests/CallsTests.swift) 和 [传输](../Tests/JavascriptBridgeKitTests/PageTransportTests.swift) 分别核对冲突回滚、旧句柄、未退出任务和未完成投递。 |
| 业务一致性 | [库存测试](../Examples/BridgeDemo/Tests/BrowserTests+Inventory.swift) 让 7 件的读取晚于 8 件的事件。误传、卸载及无监听者不得撤销有效值或导致重复入库。 |
| 页面驻留和关闭 | [会话测试](../Examples/BridgeDemo/Tests/BrowserTests+Session.swift) 检查场景实际建窗、缓存恢复、握手超时、重复挂起和关闭后的释放。分别在宿主预装脚本和网页脚本中定义全局 `event`，核对四个监听器都进入原生、隐藏调用独立结束。[Web 测试](../WebSDK/tests/bridge.test.mjs)控制激活与恢复的先后顺序，核对单次握手和临时监听器清理。 |
| 共享信号与报文 | [浏览器调用](../Examples/BridgeDemo/Tests/BrowserTests+Calls.swift)和[重入测试](../WebSDK/tests/reentry.test.mjs)对照正常中止、事件受阻、单独派发同名事件和结算时换页。同源子窗口共享信号受阻后按正反顺序注入传输失败，另测先断联、混合请求和控制槽占用。 |
| 可选代际 | [共享样本](../Tests/JavascriptBridgeKitTests/Fixtures/call-generation.json)覆盖 Schema、[Swift](../Tests/JavascriptBridgeKitTests/SessionTests.swift) 和 [Web](../WebSDK/tests/contract.test.mjs) 的 `call`、`cancel`，以及 Schema 和 Web 的 `event`。非法代际不触发方法或事件，挂起的调用仍能正常返回。 |
| 控制报文 | [共享样本](../Tests/JavascriptBridgeKitTests/Fixtures/control-fields.json)核对 Schema 及两端的 `id`、`name` 校验。Swift 验证 `ready`、`confirm` 和 `cancel`，Web 验证 `cancel` 和 `retire`。非法字段不能绑定文档、中止挂起的执行或结束驻留。 |
| 拒绝页 | [宿主测试](../Examples/BridgeDemo/Tests/BrowserTests+Session.swift)区分主文档来源被拒（`forbiddenOrigin`）与网页调用未发送（`notReady`），确认重载后首次进入业务。[直接通道测试](../Tests/JavascriptBridgeKitTests/PageTransportTests.swift)另行验证未授权报文在原生分派前被拒绝。 |
| 演示与外观 | [UI 测试](../Examples/BridgeDemo/UITests/DemoUITests.swift) 操作两套界面、真实网页、业务弹窗和双实例。[颜色测试](../Examples/BridgeDemo/Tests/BrowserTests+Appearance.swift) 在主执行器和独立任务中解析四组颜色，核对按钮与状态文字的对比度。 |

[测试清单](../Scripts/xctest-baseline.txt) 固定 53 个行为标识，其中 10 个属于独立包。[符号清单](../Scripts/public-symbols.txt) 固定 76 个公开标识。运行时另从当前源码发现新增用例及跨文件扩展，并逐项核对真实结果树。以下命令可单独检查结果，`RESULT` 指向本次的 `BridgeDemo.xcresult` 或 `JavascriptBridgeKit.xcresult`。

```sh
xcrun xcresulttool get test-results summary --path "$RESULT"
xcrun xcresulttool get test-results tests --path "$RESULT"
```

## 复核外观

切换系统浅色和深色，分别开启、关闭增强对比度。每组都从冷启动开始录制，依次打开库存、商店、拒绝页，再重载、后退和前进。逐帧区分启动背景、页面占位、网页真实绘制和滚动越界。检查 [Apple 文档核对表](design/apple-platform-basis.md) 中明确的行为边界。交互稿只用于核对布局。

最大辅助字号下，在 UIKit 与 SwiftUI 的「第一次调用」里切换横竖屏，滚动到原生按钮并回显。核对网页输入和最近结果能够到达。在「两个业务视图」切换 A、B，确认切换后各自的事件计数仍在。进程中断测试需单独确认操作对象属于测试 App，重载后应重新握手并成功回显。

## 发布前验证

在同一份干净提交上分别检查最低编译环境和最低系统。准备 Xcode 16.0（16A242d）、Swift 6.0 和 iOS 18.0 SDK。运行系统测试还需该工具链可用的 iOS 15.0 模拟器，将其标识符赋给 `DEVICE_UDID`。若缺少准确的运行环境，单独记录未验证项。

```sh
export DEVELOPER_DIR=/Applications/Xcode_16.app/Contents/Developer
Scripts/verify.sh minimum-compiler
REQUIRE_RUNTIME=15.0 SIMULATOR_UDID="$DEVICE_UDID" Scripts/verify.sh minimum-runtime
```

- `minimum-compiler` 先检查两个 scheme 的通用模拟器目的地。仅在编译前明确缺平台时限时下载一次。然后验证清单、无 Node 消费及两套 `build-for-testing`。
- `minimum-runtime` 从干净工作树的当前提交导出独立源码。若已设置 `CANDIDATE_SHA`，脚本会先核对提交身份。运行两套测试后，再核对模拟器系统、结果包和工作树状态。
- 真机签名与设备端回环通路、系统主动回收 WebContent 和长时间后台冻结分别实测并记录。
