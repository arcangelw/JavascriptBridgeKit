import Foundation

/// 标识允许访问同一组原生方法的 HTTPS 来源。
///
/// 例如 `https://shop.example` 和 `https://shop.example:443/` 表示同一来源。
/// 子域和非默认端口需分别列出。页面引入的脚本也能调用已授权方法，处理器应另行校验用户权限。
public struct BridgeOrigin: Hashable, Sendable {
    /// 规范化的 HTTPS 来源，主机为小写，省略默认端口 443。
    public let serialized: String
    /// 校验并规范化允许列表中的来源。
    ///
    /// - Parameter origin: 带 ASCII DNS 主机和可选端口（1–65535）的 HTTPS 来源。
    ///   可带末尾斜杠，不接受 IP 地址、通配符、业务路径、查询或片段。
    /// - Throws: 主机、端口或来源形式无效时抛出 `invalidConfiguration`。
    public init(_ origin: String) throws {
        let prefix = "https://"
        guard origin.utf8.allSatisfy({ $0 < 128 }), origin.lowercased().hasPrefix(prefix) else {
            throw BridgeError(.invalidConfiguration)
        }
        var authority = origin.dropFirst(prefix.count)
        if authority.last == "/" { authority.removeLast() }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { throw BridgeError(.invalidConfiguration) }
        let host = parts[0].lowercased()
        guard host.utf8.count <= 253,
            host.range(of: #"\A[a-z0-9.-]+\z"#, options: .regularExpression) != nil
        else {
            throw BridgeError(.invalidConfiguration)
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" }),
            let last = labels.last,
            last.range(
                of: #"^(?:[0-9]+|0x[0-9a-f]*)$"#,
                options: .regularExpression) == nil
        else {
            throw BridgeError(.invalidConfiguration)
        }
        let portText = parts.count == 2 ? parts[1] : "443"
        guard portText.count <= 5, portText.allSatisfy(\.isNumber), let port = Int(portText) else {
            throw BridgeError(.invalidConfiguration)
        }
        guard (1...65535).contains(port) else { throw BridgeError(.invalidConfiguration) }
        serialized = "https://" + host + (port == 443 ? "" : ":\(port)")
    }

    static func from(_ url: URL?) -> BridgeOrigin? {
        guard let text = url?.absoluteURL.absoluteString, text.prefix(8).lowercased() == "https://" else { return nil }
        let authority = text.dropFirst(8).prefix { !"/?#".contains($0) }
        return try? BridgeOrigin("https://" + authority)
    }
}
