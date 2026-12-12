# Apple 平台约束与验证依据

供[设计与验收矩阵](rebuild-plan.md)使用。核对日期为 2026-12-12。下表左列链接到 Apple 原文，中列记录文档能支持的结论，右列是项目决策及需要实测的部分。HIG 是设计指引，项目的准入条件另列。

## 外观、启动与可访问性

| 官方依据 | 文档说明 | 设计取舍与验证 |
| --- | --- | --- |
| [HIG 颜色](https://developer.apple.com/cn/design/human-interface-guidelines/color) · [深色模式](https://developer.apple.com/cn/design/human-interface-guidelines/dark-mode) | 系统背景有普通和分组两套层级。外观在运行中也会变化。自定义颜色要考虑明暗和增强对比度。 | 目录用分组色，内容用系统背景色。仅在主操作、状态和业务图形上使用有含义的强调色。弹层沿用系统层次。浅色下系统解析为白色是允许的。 |
| [动态颜色](https://developer.apple.com/documentation/uikit/uicolor/init(dynamicprovider:)) | `UIColor` 通过传入的 trait 集合动态决定颜色。 | 实测 SwiftUI 异步渲染会在主执行器以外解析颜色。颜色工厂不隔离到 `MainActor`，闭包只用传入的 traits 和不可变色值。以两种外观和两档对比度对照解析结果。 |
| [HIG 启动](https://developer.apple.com/design/human-interface-guidelines/launching) · [UILaunchScreen.UIColorName](https://developer.apple.com/documentation/bundleresources/information-property-list/uilaunchscreen/uicolorname) | 启动屏应接近首屏并匹配当前外观。未指定颜色时启动屏默认使用 `systemBackground`，也能引用色彩资源。 | 先检查构建后的启动配置和冷启动录像。如果分组目录与默认启动底色明显跳变，再为启动与首屏共同使用的背景提供动态资源。 |
| [HIG 加载](https://developer.apple.com/design/human-interface-guidelines/loading) · [警告框](https://developer.apple.com/design/human-interface-guidelines/alerts) | 尽早展示可用内容，允许人在等待期间继续操作。普通信息适合在原处呈现。 | 导航、返回和说明始终可用。页面加载失败可重试，握手失败单独提示。教程放在详情页，业务对话框示例保留。 |
| [underPageBackgroundColor](https://developer.apple.com/documentation/webkit/wkwebview/underpagebackgroundcolor) · [themeColor](https://developer.apple.com/documentation/webkit/wkwebview/themecolor) | 两者均从 iOS 15 提供。前者是页面背后的颜色，越界滚动时可见，默认结合视图与 `html`、`body` 背景推导。后者读取网页元数据。 | 先验证默认越界表现。仅 Demo 自有视图可按实测覆盖底色。两项都没有承诺控制首次绘制或重载期间的每一帧。 |
| [快照](https://developer.apple.com/documentation/webkit/wkwebview/takesnapshot(with:completionhandler:)) · [afterScreenUpdates](https://developer.apple.com/documentation/webkit/wksnapshotconfiguration/afterscreenupdates) | WebKit 可以在合入待处理的屏幕更新后异步生成指定区域的快照。 | 受控离线页确认 DOM 布局后，用一个点的区域等待更新，不保存图像。仅当前导航可以撤掉占位，隐藏页面和异常路径单独处理。快照不代表所有设备的首帧保证，保留录屏回放。 |
| [WWDC19 网页深色模式](https://developer.apple.com/videos/play/wwdc2019/511/) · [iOS 深色模式](https://developer.apple.com/videos/play/wwdc2019/214/?time=2153) | WebKit 中的网页需要主动声明 `color-scheme`，自定义样式可用 `prefers-color-scheme` 分别指定。 | 三个离线文档在头部声明支持的外观，先应用首屏样式再执行脚本。测试禁用 JS、未注入 SDK、被拒绝的页面。宿主站点自行决定主题。 |
| [HIG 无障碍](https://developer.apple.com/design/human-interface-guidelines/accessibility) · [自动缩放字体](https://developer.apple.com/documentation/uikit/scaling-fonts-automatically) | iOS 常规控件默认尺寸为 44 × 44 pt。正文应有足够对比度，信息需要颜色之外的线索。UIKit 可通过文本样式、字体度量和自动调整响应字号变化。 | 项目将主要触控区至少 44 × 44 pt、正文与操作文字至少 4.5∶1 定为验收目标。自定义小字争取 7∶1。验证最大辅助字号、VoiceOver、增强对比度及降低透明度。 |
| [分段控件](https://developer.apple.com/design/human-interface-guidelines/segmented-controls) · [分栏](https://developer.apple.com/design/human-interface-guidelines/split-views) | 分段控件适合一组相关选项。分栏适合足够宽的窗口。 | 用一个场景目录选择 UIKit 或 SwiftUI 实现。双实例仅在宽度允许时并排，紧凑宽度切换当前查看的实例，保留两者状态。 |
| [支持的界面方向](https://developer.apple.com/documentation/bundleresources/information-property-list/uisupportedinterfaceorientations) · [TN3192](https://developer.apple.com/documentation/technotes/tn3192-migrating-your-app-from-the-deprecated-uirequiresfullscreen-key) | iPad 多任务需要支持四个方向，窗口尺寸可以独立于设备方向变化。 | Demo 在 `project.yml` 声明 `UISupportedInterfaceOrientations~ipad` 的四个值，允许窗口调整大小。构建后核对清单，另在 iPad 验证旋转和分屏。 |
| [自动无障碍检查](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication/performaccessibilityaudit%28for%3A_%3A%29) | 文档把自动检查接口列在 iOS 17 起。 | 仅在支持的现代测试环境执行自动检查。最低系统用人工交互与截图补足，单独记录网页内容的对比度和焦点顺序。 |

## WebKit 接入与生命周期

| 官方依据 | 文档说明 | 设计取舍与验证 |
| --- | --- | --- |
| [WKWebView 初始化](https://developer.apple.com/documentation/webkit/wkwebview/init%28frame%3Aconfiguration%3A%29) · [configuration](https://developer.apple.com/documentation/webkit/wkwebview/configuration) · [WKUserContentController](https://developer.apple.com/documentation/webkit/wkusercontentcontroller) | 创建视图时复制配置，读取配置也得到副本。Apple 建议在创建视图之前配置并关联内容控制器。 | 宿主准备专用控制器，再建视图并绑定。不能从配置的拷贝语义推导其中每个引用对象都被深拷贝。绑定时实核控制器身份。每控制器只安装一次是项目约束。 |
| [脚本时机](https://developer.apple.com/documentation/webkit/wkuserscriptinjectiontime/atdocumentstart) · [脚本范围](https://developer.apple.com/documentation/webkit/wkuserscript/init%28source%3Ainjectiontime%3Aformainframeonly%3Ain%3A%29) · [带回复的消息通道](https://developer.apple.com/documentation/webkit/wkusercontentcontroller/addscriptmessagehandler%28_%3Acontentworld%3Aname%3A%29) | 脚本能限定主 frame，在文档元素创建后、其他内容加载前注入。带回复的 handler 在指定 world 的所有 frame 中定义入口，名字须非空且唯一。 | 每条入站消息都核查来源视图、控制器、名字、world 和主 frame。单独验证同源子 frame 直接投递也被拒绝。仅给主 frame 注入脚本不足以完成授权。 |
| [WKContentWorld](https://developer.apple.com/documentation/webkit/wkcontentworld) · [page](https://developer.apple.com/documentation/webkit/wkcontentworld/page) | world 分隔 JS 变量，DOM 仍共享。`.page` 与站点脚本共享命名空间。 | 网页直接调用的入口放在 `.page`。冲突时保留外部属性，避免触发 getter。随机安装名用于路由，站点内脚本的业务权限由宿主约束。 |
| [WKScriptMessage](https://developer.apple.com/documentation/webkit/wkscriptmessage) · [WKFrameInfo](https://developer.apple.com/documentation/webkit/wkframeinfo) · [WKSecurityOrigin](https://developer.apple.com/documentation/webkit/wksecurityorigin) | frame 信息和来源对象均是临时快照，不能跨回调作为唯一标识。来源提供协议、主机和端口。 | 比较规范化的值。导航、会话和文档各有独立身份。对同源换页、重定向、非默认端口、继承来源和失效 frame 分别取证。 |
| [WKNavigation](https://developer.apple.com/documentation/webkit/wknavigation) · [WKNavigationDelegate](https://developer.apple.com/documentation/webkit/wknavigationdelegate) · [内容进程终止](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate%28_%3A%29) | `WKNavigation` 标识一次加载。代理接收主文档导航、失败及内容进程终止通知，也能决定策略和处理认证。 | 只同步转发六处生命周期通知。策略、下载、认证和 UI 交互只由宿主处理。重复、迟到、空身份均有单独测试。进程终止与普通导航分别回收资源。 |
| [navigationDelegate](https://developer.apple.com/documentation/webkit/wkwebview/navigationdelegate) · [uiDelegate](https://developer.apple.com/documentation/webkit/wkwebview/uidelegate) | 两个属性均为弱引用。 | 持有页面的对象强持有两个代理与 bridge。验证绑定前后代理身份相同，解绑后业务脚本、链接策略和弹窗仍工作。 |
| [didCommit](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webview%28_%3Adidcommit%3A%29) · [didFinish](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webview%28_%3Adidfinish%3A%29) · [estimatedProgress](https://developer.apple.com/documentation/webkit/wkwebview/estimatedprogress) | 前两者分别表示开始接收主 frame 内容和导航完成。进度是按加载量估算的值。 | 三者均不证明像素已经上屏、桥接握手已完成或业务方法已注册。分别验证呈现、通信与业务状态。 |
| [callAsyncJavaScript](https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript%28_%3Aarguments%3Ain%3Ain%3Acompletionhandler%3A%29) | 可传命名参数。`nil` 目标指向主 frame，失效目标可能报错。函数返回 thenable 时等待其结算，显式 `null` 映射为 `NSNull`。 | 传固定函数体和独立参数。失效 frame 不改投当前页。模板裸 `null` 作为约定的目标失配，协议内 `value:null` 保留为空业务结果。 |
| [按名移除 handler](https://developer.apple.com/documentation/webkit/wkusercontentcontroller/removescriptmessagehandler%28forname%3Acontentworld%3A%29) · [脚本管理](https://developer.apple.com/documentation/webkit/wkusercontentcontroller) | 可按名与 world 移除 handler。公开接口列出整组移除用户脚本。 | 宿主控制器上仅移除自己的 handler，保留脚本清单及顺序，验证后续文档启动脚本失活。库自有控制器的清理另测。 |
| [loadSimulatedRequest](https://developer.apple.com/documentation/webkit/wkwebview/loadsimulatedrequest%28_%3Aresponsehtml%3A%29) · [域名限制](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/limitsnavigationstoappbounddomains) | iOS 15 可把给定的 HTML 当作请求响应载入。限制导航到 App 绑定域是独立的视图配置。 | 保留离线 Demo，真实 HTTPS 跳转另测。SDK 不改宿主域名策略。模拟响应无法证明网络、TLS 或真实跳转行为。 |
| [UIKit 场景生命周期](https://developer.apple.com/documentation/uikit/transitioning-to-the-uikit-scene-based-life-cycle) · [TN3187](https://developer.apple.com/documentation/technotes/tn3187-migrating-to-the-uikit-scene-based-life-cycle) | 窗口归场景管理，可用静态 manifest 配置。采用场景生命周期可同时保留单窗口。 | 单窗口 Demo 由场景代理建窗。检查构建后的配置、冷启动日志、前后台恢复和断开清理。SDK 不注册应用生命周期回调。 |
| [UIViewRepresentable](https://developer.apple.com/documentation/swiftui/uiviewrepresentable) · [WebKit.WebView](https://developer.apple.com/documentation/webkit/webview-swift.struct) | 前者从 iOS 13 支持 UIKit 视图的创建、更新和拆卸。后者从 iOS 26 提供。 | iOS 15 统一使用 `WKWebView`。SwiftUI 包装层只负责展示，避免状态更新触发重复加载或直接修改 SwiftUI 管理的布局。 |
| [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview) · [MainActor](https://developer.apple.com/documentation/swift/mainactor) · [Swift 6](https://developer.apple.com/documentation/swift/adoptingswift6) | `WKWebView` 隔离到 MainActor。Swift 6 的数据竞争检查关注可变状态隔离与跨隔离域传值。 | 视图、frame、观察回调和 WebKit completion 留在 MainActor。可变状态的写入位置仍需由项目明确指定。耗时业务由宿主服务接收可发送的值。 |
| [Task.cancel](https://developer.apple.com/documentation/swift/task/cancel%28%29) · [CheckedContinuation](https://developer.apple.com/documentation/swift/checkedcontinuation) | 取消是协作式的，调用时可能同步执行任意取消处理器。每条路径都要恰好恢复一次 continuation。 | 先固定旧目标、提交状态并摘下等待，再取消。测试同步关闭、解码重入、连续挂起及不响应取消的任务。结束等待、执行退出和传输回收各自记账。 |

网页正文优先使用 `-apple-system-body` 配合相对单位。以 iOS 实际字号变化、焦点次序和可操作性为准。iOS 17 起可增做自动无障碍审计，各版本均保留实际交互断言。

## 如何复核

本地对照了 Xcode 26.6（17F113）随附的 iPhoneOS 26.5 SDK。以下只读命令可在选定的 Xcode 下重复核对关键声明。头文件能证明可用性标注，无法替代 iOS 15.0 运行结果。

```sh
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
headers="$sdk/System/Library/Frameworks/WebKit.framework/Headers"
grep -nE 'navigationDelegate|UIDelegate|underPageBackgroundColor|callAsyncJavaScript:|loadSimulatedRequest:' "$headers/WKWebView.h"
grep -nE 'UserScript|ScriptMessageHandlerWithReply|removeScriptMessageHandlerForName:' "$headers/WKUserContentController.h"
grep -nE 'isMainFrame|securityOrigin|world' "$headers/WKFrameInfo.h" "$headers/WKScriptMessage.h"
```

补充原始资料用于核对 [WebKit 网页配色](https://webkit.org/blog/8840/dark-mode-support-in-webkit/)、[App-Bound Domains](https://webkit.org/blog/10882/app-bound-domains/)、[W3C 相对亮度与对比度](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)、[TypeScript 模块解析](https://www.typescriptlang.org/docs/handbook/modules/reference.html)和[类型收窄](https://www.typescriptlang.org/docs/handbook/2/narrowing.html)。涉及原生 WebKit 行为的决策以 Apple 接口说明和目标系统实测为准。
