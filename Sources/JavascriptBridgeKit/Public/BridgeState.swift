import Foundation

/// 表示当前实例的导航与握手进度，供页面决定何时发起交互。
public enum BridgeState: Equatable, Sendable {
    /// 实例刚创建，或正在等待当前导航提交。
    case navigation
    /// 已开始激活允许的主文档。网页应用握手回复后可先调用原生方法，原生投递仍须等待 `.ready`。
    case activating
    /// 当前文档已完成双端握手，可以发送业务请求。异步加载的网页方法仍需另行确认注册完成。
    case ready
    /// 当前会话已失败，关联值为本端观察到的原因，可通过新导航恢复。单次业务调用超时不会进入此状态。
    case failed(BridgeError.Code)
    /// 本实例已关闭，重新交互需创建新实例。
    case invalidated
}
