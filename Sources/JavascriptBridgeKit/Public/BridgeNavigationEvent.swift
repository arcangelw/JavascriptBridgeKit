import WebKit

/// 承载宿主从当前 WebView 导航回调同步转发的事件。
public enum BridgeNavigationEvent {
    /// 开始 provisional 导航。仅首次收到某个导航对象时切换代际，空值使当前会话失败。
    case started(WKNavigation?)
    /// 主文档提交。匹配当前导航时开始激活，已退役的提交会被忽略，空值或从未开始的提交使当前会话失败。
    case committed(WKNavigation?)
    /// 文档完成加载，匹配当前导航时可补试一次激活，空值被忽略。
    case finished(WKNavigation?)
    /// 转发 provisional 或提交后的导航失败，空值或当前导航会结束会话。
    case failed(WKNavigation?)
    /// WebContent 进程已终止，后续重新加载可建立新会话。
    case processTerminated
}
