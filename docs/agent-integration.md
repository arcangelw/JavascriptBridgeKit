# 为 App 接入 JavascriptBridgeKit

[双向回显](#双向回显) · [来源授权](#来源授权) · [自建 WKWebView](#自建-wkwebview) · [卸载与解绑](#卸载与解绑) · [业务方法与事件](#业务方法与事件) · [故障定位](#故障定位) · [交给编码助手](#交给编码助手)

## 双向回显

用一个 SwiftUI App 和一个本地 HTML 文件验证两次独立调用。需要 Xcode 16.0 或以上、Swift 6、iOS 15.0 或以上。只想运行现成项目可直接打开 [Demo](../README.md#运行-demo)。

### 1. 链接产品

在 Xcode 新建 iOS App，界面选 SwiftUI。在 **File → Add Package Dependencies** 里用 **Add Local** 选中包含 `Package.swift` 的仓库根目录，把 `JavascriptBridgeKit` 产品加到 App target。也可参照 [Demo 工程](../Examples/BridgeDemo/BridgeDemo.xcodeproj/project.pbxproj)的本地包引用。

### 2. 添加网页

新建 `echo.html`，勾选 App 的 Target Membership，确认 **Copy Bundle Resources** 包含该文件。App 在主文档开始时注入 SDK。网页先注册 `web.echo`，再等待握手并调用 `native.echo`。

```html
<!doctype html>
<html lang="zh-CN">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>双向回显</title>
<output id="result">等待握手</output>
<script>
async function start() {
  const sdk = window.JavascriptBridge
  if (!sdk) throw new Error("请在 App 主页面打开")
  sdk.register("web.echo", input => {
    if (typeof input?.text !== "string") throw new Error("回显输入无效")
    return { text: input.text }
  })
  await sdk.ready()
  const reply = await sdk.call("native.echo", { text: "来自网页" })
  if (reply?.text !== "来自网页") throw new Error("原生回显不符")
  return `网页收到：${reply.text}`
}
const result = document.querySelector("#result")
start().then(text => { result.textContent = text })
       .catch(error => { result.textContent = error.code || error.message })
</script>
</html>
```

示例让网页随系统外观选择默认前景和背景。自定义颜色时，浅色和深色都要同时检查文字、控件及底色。可参考 [Demo 的共享样式](../Examples/BridgeDemo/WebAssets/theme.css)和[平台依据](design/apple-platform-basis.md)。

### 3. 注册方法并加载

用下列代码替换 `ContentView.swift`。`loadSimulatedRequest` 把包内 HTML 作为指定 HTTPS 地址的响应，无需联网。只对受控内容这样做。这个页面离开屏幕时就结束通信。

`Echo` 只传递数据。Swift 6.2 起显式标注 `nonisolated`，让默认隔离为 `MainActor` 的 App 也能满足 `register` 和 `call` 的 `Codable & Sendable` 约束。编译器按版本选择声明，视图和桥接操作仍在 `MainActor` 上执行。

```swift
import Foundation
import JavascriptBridgeKit
import SwiftUI
import WebKit

#if compiler(>=6.2)
private nonisolated struct Echo: Codable, Sendable { let text: String }
#else
private struct Echo: Codable, Sendable { let text: String }
#endif

private struct Browser: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
struct ContentView: View {
    @State private var bridge: WebBridge?
    @State private var state = BridgeState.navigation
    @State private var webRegistered = false
    @State private var result = ""

    var body: some View {
        VStack {
            Text(String(describing: state))
            Text(result)
            if let bridge {
                Button("原生调网页") {
                    Task {
                        do {
                            let reply = try await bridge.call("web.echo", Echo(text: "来自 App"), as: Echo.self)
                            if self.bridge === bridge { result = "原生收到：\(reply.text)" }
                        } catch {
                            if self.bridge === bridge { result = String(describing: error) }
                        }
                    }
                }
                .disabled(state != .ready || !webRegistered)
                Browser(webView: bridge.webView)
            }
        }
        .onAppear(perform: openPage)
        .onDisappear {
            bridge?.invalidate()
            bridge = nil
        }
    }

    private func openPage() {
        guard bridge == nil else { return }
        result = ""
        webRegistered = false
        state = .navigation
        do {
            guard let file = Bundle.main.url(forResource: "echo", withExtension: "html"),
                let url = URL(string: "https://echo.invalid/")
            else { throw BridgeError(.invalidConfiguration) }
            let html = try String(contentsOf: file, encoding: .utf8)
            let origin = try BridgeOrigin(url.absoluteString)
            let candidate = try WebBridge(allowedOrigins: [origin])
            bridge = candidate
            try candidate.register("native.echo", input: Echo.self, output: Echo.self) { input in
                webRegistered = true
                return input
            }
            candidate.onStateChange = { next in
                if next == .navigation { webRegistered = false }
                state = next
            }
            candidate.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        } catch {
            bridge?.invalidate()
            bridge = nil
            result = String(describing: error)
        }
    }
}
```

### 4. 核对两端结果

1. 运行 App。网页应显示「网页收到：来自网页」。这里约定网页先注册 `web.echo` 再调用 `native.echo`，所以原生收到该请求就知道网页方法已安装。桥接层的 `.ready` 只确认握手，无法保证业务脚本已经执行。
2. 等状态为 `ready`，点「原生调网页」，原生应显示「原生收到：来自 App」。两次调用都使用[同一数据结构](../Contracts/v1/echo.json)，输入不同便于分辨方向。
3. 将 Swift **调用处**的 `web.echo` 改成 `web.missing` 再运行。点按钮应看到 `methodNotFound`，网页发起的回显仍成功。

示例只处理单页。需要重载、替换视图或保留隐藏页时，由页面拥有者控制关闭时机，按实例和 `generation` 丢弃旧操作的结果。参见 [DemoSession](../Examples/BridgeDemo/App/DemoSession.swift)、[场景容器](../Examples/BridgeDemo/App/DemoSceneController.swift)、[UIKit](../Examples/BridgeDemo/App/BridgeViewController.swift) 和 [SwiftUI](../Examples/BridgeDemo/App/BridgeScreen.swift)。

### 复用完整的 Demo 网页

1. 用 [Demo 的 `index.html`](../Examples/BridgeDemo/App/Web/index.html) 全文替换 `echo.html` 的内容，保留文件名和资源配置。如果做过缺失方法测试，先把 Swift 调用名改回 `web.echo`。
2. 保留 `native.echo`，在 `openPage()` 加载页面前另加一行 `try candidate.register("native.identity", input: BridgeNull.self, output: String.self) { _ in "演示" }`。
3. 运行 App，等网页显示「就绪 · 演示」。完整网页注册 `web.echo` 后，启动时只调用 `native.identity`。先点网页里的「网页调原生」，看到 `native.echo 回显一致`。
4. 本指南的 `native.echo` 处理器会把 `webRegistered` 设为 `true`。它和 `state == .ready` 同时成立时，「原生调网页」才会启用。点该按钮后，原生应显示「原生收到：来自 App」。

## 来源授权

接入线上页面时，将示例的来源改为 `try BridgeOrigin("https://shop.example")` 这样的实际站点来源，改用 `webView.load(_:)` 加载完整的 `URLRequest`。模拟响应只验证桥接流程，真实网络、重定向和证书挑战见 [HTTPS 宿主测试](../Examples/BridgeDemo/Tests/BrowserTests+Contract.swift)。

- 允许列表不能为空。用 HTTPS、ASCII DNS 主机和可选的 1–65535 端口，可带末尾 `/`。主机按小写比较，默认 443 省略。路径、查询、片段、通配符和 IP 地址均不适用。
- 按重定向后的主文档授权。入站消息的主 frame 安全来源、frame 请求地址和当前页面必须指向同一允许来源。导航策略仍由宿主决定，拒绝桥接的页面也可能正常显示。
- 同一实例的所有允许来源都能调用同一组方法。SDK 在 `.page` 中运行，该页执行的第三方脚本也能使用它。按权限拆分实例，并在原生处理器中检查用户授权和业务字段。

## 自建 WKWebView

先找到创建视图和第一次 `load` 的位置。只需配置数据存储、App-Bound Domains 或内联媒体时，可通过 `BridgeConfiguration` 使用[便捷入口](../Examples/BridgeDemo/App/Echo.swift)，由库安装默认导航代理。要保留子类、脚本或代理，在工厂中按以下顺序绑定。

1. 为新视图准备专用 `WKUserContentController`，在构造视图前调用 `WebBridge.prepare`。多视图可共享 `WKWebsiteDataStore`。
2. 使用同一内容控制器创建视图、设置两个业务代理，再调用 `bind(to:)`。工厂须保证视图从未加载过页面，`url == nil` 和 `!isLoading` 无法证明加载历史。
3. 页面强持有视图、代理、返回的 bridge 和业务模块。接通导航转发，注册方法并设置状态观察后再加载。注册失败时立即对候选实例调用 `invalidate()`。

**已有导航代理**可直接保留。在原始回调中按视图身份找到 bridge，同步传递原始 `WKNavigation`。例如在 `didCommit` 中调用 `bridge.handleNavigation(.committed(navigation), from: webView)`。完整实现见 [ShopPage.swift](../Examples/BridgeDemo/App/ShopPage.swift) 和 [NavigationForwarder.swift](../Examples/BridgeDemo/App/NavigationForwarder.swift)。

| `WKNavigationDelegate` 回调 | 传入事件 |
| --- | --- |
| `didStartProvisionalNavigation` | `.started(navigation)` |
| `didCommit` | `.committed(navigation)` |
| `didFinish` | `.finished(navigation)` |
| `didFailProvisionalNavigation`、`didFail` | `.failed(navigation)` |
| `webViewWebContentProcessDidTerminate` | `.processTerminated` |

**新代理**可继承 `BridgeNavigationDelegate`，由基类转发这六处回调。下面的工厂接收由页面持有的两个代理，返回后通过 `bridge.webView` 展示和加载。覆盖回调时先调用 `super`。

```swift
import JavascriptBridgeKit
import WebKit

@MainActor
func makeHostBridge(
    configuration: WKWebViewConfiguration, origin: BridgeOrigin,
    navigation: BridgeNavigationDelegate, presenter: any WKUIDelegate
) throws -> WebBridge {
    let installation = try WebBridge.prepare(
        in: configuration.userContentController, allowedOrigins: [origin])
    defer { installation.cancel() }
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = navigation
    view.uiDelegate = presenter
    let bridge = try installation.bind(to: view)
    navigation.track(bridge, for: view)
    return bridge
}
```

`track` 只记录弱映射。每个视图只选一种转发方式。导航决策、认证、下载和对话框由宿主处理，各自的 completion 只调用一次。更换代理时，在同一次 MainActor 操作中完成[代理交接](../Examples/BridgeDemo/Tests/HostNavigationTests.swift)或同步解绑。

## 卸载与解绑

| 目标 | 操作和保留的资源 |
| --- | --- |
| 放弃待绑定的安装 | `installation.cancel()` 同步移除通道。成功绑定后调用无副作用，适合放在 `defer`。准备失败可修正后重试，绑定时控制器错配可换正确视图重试。准备成功的控制器一生只安装一次。 |
| 停用一个方法或模块 | `unregister` 按名称移除当前方法。`registration.uninstall()` 只移除仍属于该批的方法，可重复调用。已接收的执行保留原处理器。其他模块及连接仍可用。 |
| 在原视图关闭通信 | 调用 `bridge.invalidate()` 并释放 bridge。宿主自行维护的路由表可同步移除映射，`track` 的弱映射无需手动清除。自建模式保留业务代理、业务通道和完整脚本清单。便捷模式移除 SDK 脚本及仍在使用的默认导航代理。 |
| 再次开启通信 | 用新控制器和新视图建立新实例。旧页面可能仍有 `window.JavascriptBridge`，其存在不能证明会话有效。 |

在 Demo「自建视图与代理」的[商店页](../Examples/BridgeDemo/App/Web/shop.html)解绑后，业务链接、弹窗和宿主通道应照常工作。点「新文档」，原有脚本应按「目录、收银」各执行一次，SDK 显示 `undefined`。参见[资源所有权](design/host-integration-design.md)和[安装与释放测试](../Examples/BridgeDemo/Tests/BrowserTests+Installation.swift)。

## 业务方法与事件

- **约定输入和结果。** 名称至少含两段，以点分隔，每段以小写英文字母开头，后续只用英文字母或数字。总长最多 96 字节，保留 `bridge.` 前缀。无参数或无结果时用 `BridgeNull()` 对应 `null`。网页用[类型包](../WebSDK/types/)辅助编译，并在运行时校验实际响应。
- **按模块注册。** 单个方法用 `register`。在 `bridge.install(_:)` 的闭包中用 `batch.register` 逐个添加方法，构造或提交抛错时本批均不生效。模块保存返回的 `BridgeRegistration`，释放句柄不会自动卸载。处理器在 MainActor 运行，耗时计算交给服务 actor。实例持有处理器和观察者，捕获页面拥有者时注意弱引用。
- **订阅后再读快照。** 网页保存 `sdk.on("inventory.changed", listener)` 返回的撤销函数，再调用 `inventory.read`。Swift 用 `try await bridge.emit("inventory.changed", snapshot)` 发送。回执只确认同步分发，零订阅也会成功。用本地序号丢弃晚于新事件的旧读取，组件结束时撤销订阅。
- **核对实际结果。** 对照[库存模块](../Examples/BridgeDemo/App/InventoryModule.swift)和[网页处理](../Examples/BridgeDemo/WebAssets/inventory.js)读取 A1 的 7 件库存，入库后应显示 8。错误样本应保留 8，卸载后读取应报 `methodNotFound`，重新安装后读取仍为 8。已入库但网页未同步时，只重读库存。

## 故障定位

先记录调用方向、方法名、`bridge.state`、`bridge.generation` 和最终来源。Swift 查看 `BridgeError.code`，未知码看 `rawCode`。网页捕获同步注册异常和 Promise 拒绝，检查 `error.code`。**单次调用报错与整个会话进入 `.failed` 的恢复方式不同。**

| 现象 | 优先检查和恢复方式 |
| --- | --- |
| `invalidConfiguration` | 检查来源格式和非空列表、App 的脚本资源、控制器是否已安装或错配、视图是否提前加载。回显示例另查 `echo.html` 的目标归属。 |
| 找不到 SDK 或停在 `.activating` | 确认在 App 主文档中运行并允许 JavaScript。页面若已占用 `JavascriptBridge`，SDK 会保留原属性并跳过安装。首次激活找不到 SDK 时，可在 `didFinish` 补试一次，共用原来的十秒期限。 |
| 停在 `.navigation` 或 `notReady` | 核对页面和代理是否仍被持有、六处回调是否同步转发。漏转 `didCommit` 时原生激活计时尚未开始。Swift 等 `.ready`，网页等 `ready()`，两者到达顺序可能不同。 |
| `forbiddenOrigin` / `forbiddenFrame` | 对照[来源授权](#来源授权)检查重定向、子域和端口，确认消息来自绑定视图的主 frame、正确的内容世界和通道。 |
| `methodNotFound` / `duplicateMethod` | 在接收端核对完整名称、注册时机和模块状态。网页按文档注册，Swift 按实例注册。恢复缓存文档时重复注册会冲突。 |
| `invalidPayload` / `payloadTooLarge` | 核对字段类型、空值和数值范围。完整信封最多 65,536 个 UTF-8 字节、32 层容器。精确金额或长整数用字符串。 |
| 单次 `cancelled` / `timedOut` / `busy` | 两端分别按十秒期限等待，调度暂停会推迟结果送达。取消只尽力通知对端，处理器退出和传输完成才各自归还名额。降低并发，先核对写入是否生效。 |
| `.failed(.navigationChanged)` | 当前会话已结束。检查导航失败、来源变化或目标失配。网页确认超时后，下一次原生投递也可能发现失配。等新导航就绪，丢弃旧结果。 |
| `.failed(.timedOut)` / `.failed(.busy)` | 修正注入问题后重载。普通换页不会归还尚未完成的 WebKit 传输名额。持续挂起时关闭实例并替换整个视图。 |
| `.failed(.processTerminated)` / `.invalidated` | 进程终止可重新加载受控页面。`.invalidated` 是实例终态，需要新实例。 |

**取消与超时**可在 Demo「订阅、取消与超时」验证。取消第一次长调用，第二次等待十秒，核对 `cancelled` 和 `timedOut` 后再回显。Swift 取消发起调用的 Task，网页给 `call` 传 `{ signal }` 后调用对应控制器的 `abort()`。共享同一信号的请求都会检查 `aborted`。需要独立取消时，为每次调用创建控制器。避免阻止中止事件传播，否则直接监听信号的环境可能到回复、传输失败或到期才发现取消。处理器要主动响应取消。

**后退与前进**会影响当前会话。`pagehide` 时停止页面任务。往返缓存恢复时，在 `pageshow` 的 `event.persisted` 分支直接等待 `ready()`。宿主先登记的监听器、网页捕获和普通监听器都可这样做。隐藏期间的旧等待不会转入新会话。已经就绪时再次调用会向宿主确认会话，并发确认共用一次请求。首次等待或确认超时后，本次页面驻留保留该错误，需等新会话。关闭时若退役通知未送达，网页可通过后续终态回复、通道错误或确认发现断联。冻结页面要等恢复调度。

更多细节见[通信契约与错误码](../Contracts/v1/README.md)、[会话架构](design/architecture.md)和[宿主测试](../Examples/BridgeDemo/Tests/)。维护库时按[验证指南](verification.md)选择命令，Swift 约定见[维护规范](design/swift6-quality-plan.md)。

## 交给编码助手

把目标 App、页面和已获授权的 HTTPS 来源告诉编码助手，附上本文及[宿主接入说明](design/host-integration-design.md)。已有 `WKWebView` 工厂的项目可直接使用这段任务描述。

> 在指定页面通过 SwiftPM 接入 `JavascriptBridgeKit`。先定位视图工厂、首次加载、页面关闭、两个代理和网页脚本入口。保留宿主的视图子类、配置、代理和业务脚本，仅允许指定的 HTTPS 来源。
>
> 按自建视图流程在首次加载前完成安装、绑定、六处导航转发和方法注册。页面持有 bridge，结束通信时显式解绑。用 `native.echo` 和 `web.echo` 验证双向调用。若网页使用 TypeScript，用 `import type` 引入所需类型。
>
> 核对双向回显、未知方法、拒绝来源以及解绑后宿主链接和弹窗是否仍可用。交付时列出改动文件、实际运行的命令、设备与结果。若网页由另一团队维护，给出双方约定的字段和待联调项，区分已验证和待验证的行为。
