import Foundation

/// 描述本端观察到的请求、会话或配置错误，并保留对端的原始错误码。
public struct BridgeError: Error, Equatable, Sendable {
    /// 将协议错误归入可在调用方分支处理的类别。
    public enum Code: String, Codable, Sendable {
        /// 来源无效、允许列表为空、注入资源不可读，或安装句柄、内容控制器与视图不满足绑定条件。
        case invalidConfiguration
        /// 同名方法已经注册。
        case duplicateMethod
        /// 业务名称未满足点分段、长度或保留前缀约束。
        case invalidName
        /// 页面或请求 frame 的来源未通过允许列表和一致性检查。
        case forbiddenOrigin
        /// 消息的视图、内容控制器、通道或内容世界不匹配，或消息来自子 frame。
        case forbiddenFrame
        /// 收到本端不支持的协议版本。
        case unsupportedVersion
        /// 当前会话未协商所请求的可选能力。
        case unsupportedFeature
        /// 消息语法、信封字段或标识无效。
        case invalidMessage
        /// 此会话内的请求 ID 仍由正在执行的任务占用。
        case duplicateRequest
        /// 当前无法投递业务请求，通常是握手尚未完成或会话已经失败。
        case notReady
        /// 导航或目标身份改变，原文档会话已结束或失配。
        case navigationChanged
        /// WebContent 进程已终止。
        case processTerminated
        /// 实例已显式关闭。
        case invalidated
        /// 接收端没有注册对应名称的方法。
        case methodNotFound
        /// 输入输出与业务类型不匹配，或数值超出协议范围。
        case invalidPayload
        /// 本地编码器无法编码业务值。
        case encodingFailed
        /// 报文超过字节预算或容器嵌套上限。
        case payloadTooLarge
        /// 请求所属通道或业务执行名额已满。
        case busy
        /// 本端等待已到期。单次调用到期后业务可能仍在执行，激活到期则需要重新导航。
        case timedOut
        /// 调用已取消。仅在请求已发出且协商了取消能力时，调用方才尽力通知对端。
        case cancelled
        /// 业务处理器抛出未分类的错误。
        case handlerFailed
        /// WebKit 投递失败或消息通道不可用。
        case transportError
        /// 对端返回本端未识别的错误码，可从 `rawCode` 读取原值。
        case unknown
    }

    /// 本地类别的原始值，或对端返回的原始错误字符串。
    public let rawCode: String
    /// 可识别的错误类别，未识别的远端码映射到 `.unknown`。
    public var code: Code { Code(rawValue: rawCode) ?? .unknown }
    /// 创建指定类别的桥接错误。
    ///
    /// - Parameter code: 本端观察到的错误类别。
    public init(_ code: Code) { rawCode = code.rawValue }
    init(rawCode: String) { self.rawCode = rawCode }
}
