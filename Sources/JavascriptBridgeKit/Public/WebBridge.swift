import WebKit

/// 在 MainActor 管理一个 WebView 及其与当前 HTTPS 主文档之间的业务会话。
///
/// 页面应强持有实例，在首次加载前注册原生方法，结束通信时调用 ``invalidate()``。
/// 要保留自建视图的配置、子类和代理，请在创建视图前调用 ``prepare(in:allowedOrigins:)``。
@MainActor public final class WebBridge {
    private let core: BridgeRuntime
    private let transport: PageTransport
    private let navigation = NavigationAdapter()
    /// 实例强持有的 WebView，宿主负责展示、加载和页面生命周期。
    public var webView: WKWebView { transport.webView }
    /// 此实例的导航代际，开始不同导航或收到进程终止事件时递增。
    ///
    /// 更新界面前同时核对实例身份和代际。不同实例即使代际相同，也可能对应不同页面。
    public var generation: Int { core.generation }
    /// 当前导航和握手状态，进入 `.ready` 后可以发起原生调用。
    public var state: BridgeState { core.state }
    /// 在 MainActor 发布状态时同步调用的可重入观察者，赋值时不回放当前状态。
    ///
    /// 设置后可读取 ``state`` 获取当前值。在观察者内调用 ``invalidate()`` 可能同步收到 `.invalidated` 通知。
    /// 替换或清空观察者后才释放旧闭包。若此时捕获对象析构并关闭实例，只有新观察者会收到终态。
    /// 实例持有此 `@MainActor @Sendable` 闭包，页面拥有者可弱捕获自身以避免引用环。
    public var onStateChange: (@MainActor (BridgeState) -> Void)? {
        get { core.observer }
        set { core.observer = newValue }
    }

    /// 在 MainActor 创建带专用内容控制器、注入脚本及导航代理的 WebView。
    ///
    /// - Parameters:
    ///   - allowedOrigins: 共享已注册方法的非空 HTTPS 来源集合。
    ///   - configuration: 创建视图时读取的设置，省略时采用默认配置。
    /// - Throws: 来源集合为空或包内脚本无法读取时抛出 `invalidConfiguration`。
    public convenience init(allowedOrigins: Set<BridgeOrigin>, configuration: BridgeConfiguration? = nil) throws {
        try self.init(
            origins: allowedOrigins, configuration: configuration ?? BridgeConfiguration(),
            duration: 10_000_000_000, evaluate: PageTransport.evaluatePage)
    }
    /// 在 MainActor 为宿主预装启动脚本和通道，绑定前拒绝请求。
    ///
    /// 每个内容控制器只允许一次成功安装。多个视图需要共享登录态时，可以共享 `WKWebsiteDataStore`。
    /// 创建视图后、首次加载前调用 ``BridgeInstallation/bind(to:)``，由宿主代理转发导航回调。
    ///
    /// - Parameters:
    ///   - controller: 仅用于一个新视图的 controller，业务保留其脚本与配置的所有权。
    ///   - allowedOrigins: 共享本实例方法的非空 HTTPS 来源集合。
    /// - Returns: 首次加载前用来绑定的句柄，释放或取消后，此 controller 不能再次安装。
    /// - Throws: 缺少来源、资源不可读或 controller 已被安装时抛出 `invalidConfiguration`。
    public static func prepare(in controller: WKUserContentController, allowedOrigins: Set<BridgeOrigin>) throws
        -> BridgeInstallation
    {
        try BridgeInstallation(
            ContentInstallation(controller: controller, origins: allowedOrigins, ownsController: false))
    }

    convenience init(
        origins: Set<BridgeOrigin>, configuration: BridgeConfiguration, duration: UInt64,
        evaluate: @escaping PageEvaluation
    ) throws {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = configuration.websiteDataStore
        settings.allowsInlineMediaPlayback = configuration.allowsInlineMediaPlayback
        settings.limitsNavigationsToAppBoundDomains = configuration.limitsNavigationsToAppBoundDomains
        let content = try ContentInstallation(
            controller: settings.userContentController, origins: origins, ownsController: true)
        let pending = BridgeInstallation(content)
        let view = WKWebView(frame: .zero, configuration: settings)
        self.init(view: view, installation: try pending.consume(for: view), duration: duration, evaluate: evaluate)
        transport.defaultObserver = BridgeNavigationDelegate()
        transport.defaultObserver?.track(self, for: view)
        view.navigationDelegate = transport.defaultObserver
    }

    init(
        view: WKWebView, installation: ContentInstallation, duration: UInt64 = 10_000_000_000,
        evaluate: @escaping PageEvaluation = PageTransport.evaluatePage
    ) {
        transport = PageTransport(view: view, installation: installation, evaluate: evaluate)
        core = BridgeRuntime(transport: transport, origins: installation.origins, duration: duration)
        installation.endpoint.core = core
        installation.endpoint.transport = transport
    }
    var channelName: String { transport.installation.channel }
    var slotName: String { transport.installation.slot }
    deinit {
        let core = core
        Task { @MainActor in core.invalidate() }
    }

    /// 为允许的文档注册可在 MainActor 异步调用的原生方法。
    ///
    /// 注册在本实例的多次导航间保留。网页一收到握手回复就能发起调用，因此应在加载前完成注册。
    ///
    /// - Parameters:
    ///   - name: 至少两段的 ASCII 点分名称，各段以小写字母开始，后接字母或数字。限 96 字节，`bridge.` 为保留前缀。
    ///   - input: 输入 DTO 类型，无参数可使用 ``BridgeNull``。
    ///   - output: 成功结果 DTO 类型，无返回值可使用 ``BridgeNull``。
    ///   - handler: 实例持有的可发送闭包，负责业务校验并协作响应取消；已开始的执行可以持续到闭包实际退出。
    /// - Throws: 实例失效、名称无效或重复注册时抛出对应的 ``BridgeError``。
    public func register<Input: Codable & Sendable, Output: Codable & Sendable>(
        _ name: String, input: Input.Type, output: Output.Type,
        handler: @escaping @MainActor @Sendable (Input) async throws -> Output
    ) throws {
        guard state != .invalidated else { throw BridgeError(.invalidated) }
        try core.methods.register(name, input: input, output: output, handler: handler)
    }

    /// 在 MainActor 同步构造并一次安装整批原生方法。
    ///
    /// 只对本批登记的方法提供原子性。`build` 中直接调用其他 API 产生的副作用由宿主负责。
    /// 闭包可重入，提交前会重新检查实例和方法名。模块应保留返回的句柄，结束时显式卸载。
    ///
    /// - Parameter build: 使用临时批次登记方法的同步闭包。抛错时整批放弃。
    /// - Returns: 仅能卸载本次注册身份的 ``BridgeRegistration``。
    /// - Throws: 透传构造错误。实例失效、名称无效或冲突时抛出 ``BridgeError``。
    public func install(_ build: (inout BridgeMethodBatch) throws -> Void) throws -> BridgeRegistration {
        guard state != .invalidated else { throw BridgeError(.invalidated) }
        return try core.methods.install(build)
    }

    /// 移除后续请求的方法映射，已经开始的执行保留原闭包。
    ///
    /// 此操作按名称移除当前处理器。业务模块交接后，旧模块可用 ``BridgeRegistration/uninstall()`` 避免误删新注册。
    ///
    /// - Parameter name: 要注销的名称，尚未注册时直接返回。
    public func unregister(_ name: String) { core.methods.remove(name) }

    /// 调用当前就绪文档的方法并解码成功结果。
    ///
    /// 编码前固定目标会话，十秒的逻辑期限包含输入编码。编码时换页不会改投新文档。
    /// 若 MainActor 调度暂停，调用方要等调度恢复后才能观察到结果。
    /// 任务取消和回复按 MainActor 处理顺序决定结果。回复先完成时，取消任务仍可能收到成功值。
    ///
    /// - Parameters:
    ///   - name: 网页注册的点分方法名。
    ///   - input: 满足协议预算的可编码输入。
    ///   - as: 接收成功值的 DTO 类型。
    /// - Returns: 按指定类型解码的网页返回值。
    /// - Throws: 名称、输入或结果无效，未就绪、超限、超时、取消、导航改变、传输或对端业务失败时抛出 ``BridgeError``。
    ///   取消结束本地等待，并在已协商时尽力通知对端。
    public func call<Input: Codable & Sendable, Output: Codable & Sendable>(
        _ name: String, _ input: Input, as: Output.Type
    ) async throws -> Output {
        let reply = try await core.send(kind: .call, name: name, input: input)
        return try Wire.decode(Output.self, Wire.result(reply))
    }
    /// 向已协商事件能力的文档投递事件并等待同步分发确认，无监听者也可成功。
    ///
    /// 网页用 `on` 订阅事件。监听器返回的 Promise 和页面最终显示的结果由网页自行处理。
    /// 编码前固定目标会话，十秒的逻辑期限包含载荷编码。编码时换页不会改投新文档。
    /// 若 MainActor 调度暂停，调用方要等调度恢复后才能观察到结果。
    ///
    /// - Parameters:
    ///   - name: 网页订阅的点分事件名。
    ///   - value: 传给监听者的可编码载荷。
    /// - Throws: 名称或载荷无效、能力未协商、未就绪、超限、超时、取消、导航改变或投递失败时抛出 ``BridgeError``。
    ///   取消结束本地等待，已投递的监听器可能仍在运行。
    public func emit<Value: Codable & Sendable>(_ name: String, _ value: Value) async throws {
        let reply = try await core.send(kind: .event, name: name, input: value)
        guard try Wire.result(reply) == .null else { throw BridgeError(.invalidMessage) }
    }
    /// 接受宿主强持有的导航代理在六处生命周期回调中的同步转发。
    ///
    /// 按视图身份路由并保留回调中的原始导航对象。若已通过 ``BridgeNavigationDelegate`` 转发，请勿重复调用。
    ///
    /// - Parameters:
    ///   - event: 开始、提交、完成、两种导航失败（均映射到 `.failed`）或进程终止。
    ///   - webView: 回调提供的视图，其他实例的视图会被忽略。
    public func handleNavigation(_ event: BridgeNavigationEvent, from webView: WKWebView) {
        guard webView === self.webView, state != .invalidated else { return }
        navigation.forward(event, to: core)
    }
    /// 在页面所有权结束时同步关闭本地等待、尽力通知网页并进入终态。
    ///
    /// 可重复调用。仅释放实例时清理会异步调度，需要立即关闭通道时应显式调用此方法。
    /// 关闭时清空注册方法，向正在执行的任务请求取消。处理器仍需协作退出。
    /// 移除本次消息通道，便捷模式同时移除自身脚本与仍在使用的默认代理。
    /// 宿主模式保留原代理与整份脚本清单，残留启动脚本在新文档中检测到通道缺失即退出。
    public func invalidate() { core.invalidate() }
}
