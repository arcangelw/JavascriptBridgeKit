import WebKit

/// 在 MainActor 上设置创建 WebView 时读取的配置。
@MainActor public struct BridgeConfiguration {
    /// 新视图使用的网站数据存储，默认为 WebKit 的持久化默认存储。
    public var websiteDataStore: WKWebsiteDataStore
    /// 是否限制导航到 App-Bound Domains，默认关闭。
    public var limitsNavigationsToAppBoundDomains = false
    /// 是否允许页面内播放媒体，默认关闭。
    public var allowsInlineMediaPlayback = false
    /// 创建用于下一次实例初始化的配置。
    ///
    /// - Parameter websiteDataStore: 站点数据存储，传入 `nil` 时使用系统默认存储。
    public init(websiteDataStore: WKWebsiteDataStore? = nil) {
        self.websiteDataStore = websiteDataStore ?? .default()
    }
}
