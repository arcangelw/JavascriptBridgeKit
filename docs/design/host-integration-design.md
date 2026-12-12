# 接入自有 WKWebView

从第一次执行 `load` 的页面工厂接入。视图子类、`WKWebsiteDataStore`、内容规则和两个代理都由业务方决定。可直接使用[工厂示例](../agent-integration.md#自建-wkwebview)，或查看[商店页完整实现](../../Examples/BridgeDemo/App/ShopPage.swift)。

```text
工厂     准备专用内容控制器 → prepare → 创建视图并设置代理 → bind
页面     持有 bridge 和代理 → 接通导航转发 → 注册方法和观察者 → 首次加载
网页     注册网页方法并订阅事件 → 等待 ready() → 发起调用
页面     结束通信时撤下桥接路由并调用 invalidate() → 继续使用原视图或关闭页面
```

## 谁拥有资源

| 对象 | 谁持有 | 关闭时的责任 |
| --- | --- | --- |
| 自有 `WKWebView` 和业务脚本 | 页面拥有者 | 关闭 bridge 后仍能使用原视图、脚本和业务通道。页面结束时自行清理业务资源 |
| 导航和 UI 代理 | 页面强持有，视图弱引用 | 负责导航策略、挑战、对话框、下载等回调和各自的 completion |
| `BridgeInstallation` | 创建视图的工厂 | 绑定前放弃安装时调用 `cancel()`。绑定成功后由 `WebBridge` 接手 |
| `WebBridge` | 页面强持有，路由表和端点反向弱引用 | `invalidate()` 同步结束等待并移除本次注册的 handler。若还要使用视图，保留业务代理 |
| `BridgeRegistration` | 业务模块 | 调用 `uninstall()` 只撤回仍属于本批的处理器。释放句柄本身不会撤销注册 |

创建视图时会复制配置。安装和绑定必须使用同一个 `WKUserContentController`。需要共享登录态时可以共享数据存储，每个新视图仍要有专用的内容控制器。`url == nil` 和 `!isLoading` 无法证明从未加载。工厂负责保证视图第一次加载之前就已绑定。

## 准备或绑定失败时

| 所处阶段 | 如何处理 |
| --- | --- |
| `prepare` 抛错 | 检查允许列表、包内脚本和控制器是否已经使用过。预检失败不会占用新的控制器。 |
| `prepare` 成功，视图尚未绑定 | 此时通道拒绝消息。视图错配时，可以保留安装句柄并换正确视图重试。放弃安装时调用 `cancel()`。 |
| `bind` 成功，业务注册抛错 | 对刚绑定的实例调用 `invalidate()`。此时 `installation.cancel()` 已经无效。 |
| 绑定完成，页面继续使用 | 只想停止某个业务模块时，调用对应句柄的 `uninstall()`。结束整条连接时调用 `invalidate()`。 |

同一控制器一生只允许成功准备一次，取消或解绑后也不能再次准备。工厂可在 `prepare` 成功后立即写 `defer { installation.cancel() }`。若要在工厂返回后重试绑定，须把待绑定句柄交给调用方持有，避免提前取消。

## 两种入口的导航转发

- 自建路径见[宿主导航代理](../../Examples/BridgeDemo/App/NavigationForwarder.swift)。保留页面已有代理并在其中转发六个生命周期回调。
- 快速路径见 [Echo](../../Examples/BridgeDemo/App/Echo.swift)。库创建自己的视图、专用控制器和默认导航代理。切换到已有代理时，在同一次 MainActor 操作中交接转发责任。失效时仅解除仍由库占用的代理引用。

每个视图只选一种转发方式。现有代理可直接调用 `bridge.handleNavigation(_:from:)`。新代理也可继承 `BridgeNavigationDelegate`，调用 `track(_:for:)` 登记，覆写时先调用 `super`。`track` 仅记录弱映射，宿主仍要设置 `view.navigationDelegate` 并持有代理。

转发时保留回调中的视图和导航对象，在原始回调中同步完成。两个视图或两次导航可能访问同一个 URL，不能用网址匹配目标。

| `WKNavigationDelegate` 回调 | `BridgeNavigationEvent` |
| --- | --- |
| `didStartProvisionalNavigation` | `.started(navigation)` |
| `didCommit` | `.committed(navigation)` |
| `didFinish` | `.finished(navigation)` |
| `didFailProvisionalNavigation` | `.failed(navigation)` |
| `didFail` | `.failed(navigation)` |
| `webViewWebContentProcessDidTerminate` | `.processTerminated` |

## 解绑后检查哪些行为

在 Demo「自建视图与代理」中，先确认网页能读到库存，再解绑并留在同一页面。此时原业务链接、弹窗和 `shopStatus` 通道仍须工作。当前文档可能保留已注入的对象，不能只凭 `window.JavascriptBridge` 存在就判断连接可用。再次调用 `ready()` 可以确认会话是否仍有效。

然后在原视图打开新文档，检查原先的业务脚本仍按序执行，SDK 不再注入。两个入口都按通道名称和 `.page` 移除自己的消息处理器，用户脚本的清理方式取决于控制器归属。

| 控制器归属 | `invalidate()` 后 |
| --- | --- |
| 宿主提供 | 保留整份脚本清单和两个业务代理。残留的启动脚本在新文档中找不到本次随机通道，会自行退出。 |
| 库创建 | 移除 SDK 脚本并按原顺序保留外部脚本。若宿主已经接管导航代理，清理时保留该代理。 |

站点已占用公开全局或专属属性时，SDK 会跳过安装，保留原属性描述符，不调用同名方法或读取 getter。随机通道和安装标记只用于确认安装归属。同页脚本共享权限，涉及敏感业务时仍须落实[来源与用户授权](../agent-integration.md#来源授权)。

## 验证入口

- [安装、冲突与释放](../../Examples/BridgeDemo/Tests/BrowserTests+Installation.swift)覆盖错配、自动清理、脚本顺序和绑定前消息。
- [真实 HTTPS 与来源](../../Examples/BridgeDemo/Tests/BrowserTests+Contract.swift)使用回环证书和两个端口，分别验证绑定和解绑后的挑战。证书信任锚只存在于测试宿主。
- [示例库存](../../Examples/BridgeDemo/Tests/BrowserTests+Inventory.swift)用真实 WKWebView 验证迟到结果、非法字段和卸载。
- [平台依据](apple-platform-basis.md)区分 Apple 公开承诺、库的约束和需实际采集的证据。
