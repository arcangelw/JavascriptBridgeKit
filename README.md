# JavascriptBridgeKit

让 Swift 和 `WKWebView` 中的 HTTPS 主文档互调异步方法。Swift 用 `Codable & Sendable` 定义输入和结果，网页用 Promise 等待回复、用 `AbortSignal` 取消。Swift 还可以向网页发送事件。

[在自己的 App 跑通双向回显](docs/agent-integration.md#双向回显) · [接入自建 WKWebView](docs/agent-integration.md#自建-wkwebview) · [网页与 TypeScript](WebSDK/types/README.md) · [排查错误](docs/agent-integration.md#故障定位)

通过 Swift Package Manager 分发，无外部运行时依赖。部署目标为 iOS / iPadOS 15.0 起，最低构建工具链为 Xcode 16.0、Swift 6.0。[验证记录](docs/verification.md)覆盖 Xcode 26.6（17F113）、Swift 6.3.3 和 iOS 26.5 模拟器。最低工具链编译、iOS 15.0 运行和真机验收仍待验证。

## 运行 Demo

用 Xcode 打开 [BridgeDemo.xcodeproj](Examples/BridgeDemo/BridgeDemo.xcodeproj)，选择 `BridgeDemo` scheme 和 iPhone 模拟器，点击 Run。工程引用本地包，从 App 资源加载模拟 HTTPS 响应，无需服务器、Node 或 XcodeGen。

1. 选择 UIKit 或 SwiftUI，进入「第一次调用」，等两端显示就绪。
2. 在原生输入框填入「来自 App」，点「原生调网页」。网页应显示「来自 App」，最近结果应显示 `web.echo 回显一致`。
3. 在网页输入框填入「来自网页」，点「网页调原生」。网页应显示 `native.echo 回显一致`，原生日志应记录「来自网页」。

每个场景的[「说明」](Examples/BridgeDemo/App/DemoGuide.swift)都列出操作和源码入口。要验证代理保留，进入「自建视图与代理」，解绑后再试业务链接和弹窗。要验证方法卸载，进入「库存模块」，入库后卸载再读应得到 `methodNotFound`，重装后仍能读到 8 件。

## 集成

在 Xcode 的 **Add Package Dependencies** 中选本仓库或本地包根目录，将 `JavascriptBridgeKit` 产品链接到 App target。用 `WebBridge(allowedOrigins:)` 创建并持有实例，只允许[受信任的 HTTPS 来源](docs/agent-integration.md#来源授权)。App 在主文档开始时注入 SDK，网页从 `window.JavascriptBridge` 取得下表中的 `sdk`。

| 方向 | 接收方先注册 | 发送方何时调用 |
| --- | --- | --- |
| 网页 → Swift | [Swift](Examples/BridgeDemo/App/Echo.swift) 在首次加载前注册 `native.echo` | `await sdk.ready()` 成功后，执行 `await sdk.call("native.echo", { text: "你好" })` |
| Swift → 网页 | [网页](Examples/BridgeDemo/App/Web/index.html) 在入口注册 `web.echo` | `bridge.state == .ready` 且网页方法已注册时，执行 `try await bridge.call("web.echo", Echo(text: "你好"), as: Echo.self)` |

两端交换相同的 [Echo 数据](Contracts/v1/echo.json)。如果用完整的 Demo 网页替换[接入示例的 `echo.html`](docs/agent-integration.md#复用完整的-demo-网页)，加载前还要注册 `native.identity`。网页就绪后先点「网页调原生」。示例收到 `native.echo` 且桥接状态为 `.ready` 时，才会启用「原生调网页」。

加载与状态观察见 [DemoSession.swift](Examples/BridgeDemo/App/DemoSession.swift)。页面结束通信时调用 [`invalidate()`](docs/agent-integration.md#卸载与解绑)。

## 文档

- [App 接入与诊断](docs/agent-integration.md) · [给编码助手的接入任务](docs/agent-integration.md#交给编码助手) · [Swift DocC](Sources/JavascriptBridgeKit/JavascriptBridgeKit.docc/JavascriptBridgeKit.md) · [通信协议与错误码](Contracts/v1/README.md)
- [宿主视图与解绑](Examples/BridgeDemo/App/ShopPage.swift) · [转发导航回调](Examples/BridgeDemo/App/NavigationForwarder.swift) · [代理与资源所有权](docs/design/host-integration-design.md)
- [安装和卸载库存模块](Examples/BridgeDemo/App/InventoryModule.swift) · [网页校验与迟到结果处理](Examples/BridgeDemo/WebAssets/inventory.js) · [Web SDK 维护](WebSDK/README.md)
- [架构与会话](docs/design/architecture.md) · [设计与验收矩阵](docs/design/rebuild-plan.md) · [Apple 平台依据](docs/design/apple-platform-basis.md)
- [本地验证](docs/verification.md) · [按改动选择检查](docs/design/implementation-plan.md) · [Swift 维护规范](docs/design/swift6-quality-plan.md) · [MIT 许可证](LICENSE)
