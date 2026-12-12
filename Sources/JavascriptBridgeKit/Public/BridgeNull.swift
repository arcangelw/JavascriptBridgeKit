import Foundation

/// 表示业务输入或成功结果中的显式 JSON `null`。
public struct BridgeNull: Codable, Equatable, Sendable {
    /// 创建可作为无参数或无结果占位值的 JSON 空值。
    public init() {}
    /// 从单值容器读取 JSON 空值。
    ///
    /// - Parameter decoder: 提供业务值的解码器。
    /// - Throws: 容器读取错误，或非空输入导致的 `invalidPayload`。
    public init(from decoder: Decoder) throws {
        guard try decoder.singleValueContainer().decodeNil() else { throw BridgeError(.invalidPayload) }
    }
    /// 将显式 JSON 空值写入单值容器。
    ///
    /// - Parameter encoder: 接收空值的编码器。
    /// - Throws: 编码器写入空值时报告的错误。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encodeNil()
    }
}
