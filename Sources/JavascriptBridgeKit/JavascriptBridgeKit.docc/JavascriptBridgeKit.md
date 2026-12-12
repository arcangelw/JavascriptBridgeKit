# ``JavascriptBridgeKit``

在 Swift 与 WKWebView 的 HTTPS 主文档之间双向调用异步方法，或从 Swift 向网页投递事件。

模块使用 Swift 6 语言模式，最低构建工具链为 Xcode 16.0，可部署到 iOS / iPadOS 15.0 及以上系统。

## 选择视图的创建方式

在 MainActor 上为每个页面创建并持有一个 ``WebBridge``。每个 ``BridgeOrigin`` 指定一个 HTTPS 来源。同一实例内的允许来源共享已注册的方法。页面脚本可以调用这些方法，处理器仍需核对当前用户的业务权限。

- 让库创建视图时，使用 ``WebBridge/init(allowedOrigins:configuration:)``，展示 ``WebBridge/webView``。可以通过 ``BridgeConfiguration`` 设置网站数据存储、App-Bound Domains 和内联媒体。
- 保留业务视图子类和代理时，在创建视图前调用 ``WebBridge/prepare(in:allowedOrigins:)``。使用同一专用内容控制器创建视图，在首次加载前调用 ``BridgeInstallation/bind(to:)``。已有导航代理同步转发六处生命周期回调给 ``WebBridge/handleNavigation(_:from:)``。继承 ``BridgeNavigationDelegate`` 的代理可用 ``BridgeNavigationDelegate/track(_:for:)`` 登记路由，由基类转发。页面须强持有两个业务代理。

## 完成第一次调用

1. 在加载前用 ``WebBridge/register(_:input:output:handler:)`` 注册原生方法，如 `native.echo`。输入和结果须符合 `Codable & Sendable`，用 ``BridgeNull`` 表示显式 JSON `null`。
2. 设置 ``WebBridge/onStateChange``，再加载网页。观察者在 MainActor 同步执行，赋值时不会回放旧状态。可以直接读取 ``WebBridge/state``。
3. 网页从 `window.JavascriptBridge` 取得 SDK，先用 `register` 注册 `web.echo`，再等待 `ready()` 并用 `call` 调用 `native.echo`。网页收到握手回复时，Swift 可能仍处于 ``BridgeState/activating``。
4. Swift 在 ``BridgeState/ready`` 后用 ``WebBridge/call(_:_:as:)`` 调用 `web.echo`。若业务脚本异步加载，另约定一个由网页发起的通知，让宿主知道方法已经注册。

## 管理模块和事件

用 ``WebBridge/install(_:)`` 一次安装一组相关方法。在构造闭包内向 ``BridgeMethodBatch`` 添加方法。构造或提交抛错会放弃本批登记，闭包中的其他业务操作由调用方负责。模块保存 ``BridgeRegistration``，停用时显式调用 ``BridgeRegistration/uninstall()``。卸载按注册身份移除方法，已接收的执行继续使用原处理器。

网页用 `on` 订阅事件并保存撤销函数，再读取业务快照。Swift 用 ``WebBridge/emit(_:_:)`` 发送变化。回执仅确认同步分发，零订阅也能成功。若新事件先于旧读取返回，网页应丢弃过期快照。

## 处理失败和离开页面

- **单次调用失败**时，按 ``BridgeError/code`` 处理，未知远端码可查 ``BridgeError/rawCode``。十秒期限到达或取消等待后，处理器可能还在执行。写操作重试前应先核对业务结果。
- **换页**时，结合实例和 ``WebBridge/generation`` 判断异步结果是否仍适用。从往返缓存恢复的网页应在 `pageshow` 的 `event.persisted` 分支重新等待 `ready()`，保留同一文档中已注册的方法。
- **会话失败**时，检查最终来源和导航转发，修正后重新加载。若旧文档的传输持续占用握手名额，关闭实例并更换视图和内容控制器。
- **结束通信**时，在 MainActor 调用 ``WebBridge/invalidate()``。自建视图可以继续处理业务链接和对话框。每个内容控制器只能成功安装一次。

## Topics

### 视图与来源

- ``WebBridge``
- ``BridgeInstallation``
- ``BridgeNavigationDelegate``
- ``BridgeOrigin``
- ``BridgeConfiguration``
- ``BridgeNavigationEvent``

### 方法与模块

- ``BridgeMethodBatch``
- ``BridgeRegistration``

### 状态与数据

- ``BridgeState``
- ``BridgeError``
- ``BridgeError/Code``
- ``BridgeNull``
