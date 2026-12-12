import WebKit

/// 在 MainActor 持有专用 controller 上的一次安装，工厂须在首次加载前将它和视图一起交付。
///
/// 工厂可在准备成功后用 `defer` 调用 ``cancel()``。绑定成功即移交所有权，之后由 ``WebBridge/invalidate()`` 关闭通信。
@MainActor public final class BridgeInstallation {
    private var pending: ContentInstallation?
    var channelName: String? { pending?.channel }

    init(_ content: ContentInstallation) {
        pending = content
    }

    /// 将待绑定安装移交给页面，保留业务的视图、配置和两个代理。
    ///
    /// 宿主须保证视图从未加载过文档，`url` 和 `isLoading` 只能检测部分迟接入情况。
    /// 检查视图时若宿主同步取消或先完成了另一次绑定，本次绑定失败。
    /// 绑定后由宿主代理向 ``WebBridge/handleNavigation(_:from:)`` 转发导航事件。
    ///
    /// - Parameter view: 使用同一个专用 controller 创建且从未开始加载的视图，调用方保证其历史。
    /// - Returns: 需要由宿主强持有、关闭时显式失效的实例。
    /// - Throws: 已消费、已取消、视图错配或已观察到加载时抛出 `invalidConfiguration`，错配可重试。
    public func bind(to view: WKWebView) throws -> WebBridge {
        WebBridge(view: view, installation: try consume(for: view))
    }

    func consume(for view: WKWebView) throws -> ContentInstallation {
        // 宿主可覆写视图属性并同步重入，读完所有属性后再核对安装身份。
        guard let pending, view.configuration.userContentController === pending.controller,
            !view.isLoading, view.url == nil, self.pending === pending
        else { throw BridgeError(.invalidConfiguration) }
        self.pending = nil
        return pending
    }

    /// 同步移除待绑定的消息通道，保留宿主的完整脚本清单。
    ///
    /// 可重复调用。取消后该内容控制器仍保留安装记录，后续安装需要新控制器。
    public func cancel() {
        // 先结束待绑定状态，避免宿主移除通道时再次取得这份安装。
        let content = pending
        pending = nil
        content?.remove()
    }

    deinit {
        let content = pending
        Task { @MainActor in content?.remove() }
    }
}
