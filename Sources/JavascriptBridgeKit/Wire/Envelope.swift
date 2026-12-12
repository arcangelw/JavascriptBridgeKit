import Foundation

enum Wire {
    static let limit = 65_536
    static func webKitText(_ value: Any) throws -> String {
        // 先检查原始码元，桥接到 Swift.String 后孤立代理项会被替换。
        guard let text = value as? NSString else { throw BridgeError(.invalidMessage) }
        guard text.length <= limit else { throw BridgeError(.payloadTooLarge) }
        var needsLow = false
        for index in 0..<text.length {
            let unit = text.character(at: index)
            if needsLow {
                guard (0xDC00...0xDFFF).contains(unit) else { throw BridgeError(.invalidMessage) }
                needsLow = false
            } else if (0xD800...0xDBFF).contains(unit) {
                needsLow = true
            } else if (0xDC00...0xDFFF).contains(unit) {
                throw BridgeError(.invalidMessage)
            }
        }
        guard !needsLow else { throw BridgeError(.invalidMessage) }
        return text as String
    }
    static func parse(_ text: String) throws -> JSONValue {
        guard text.utf8.prefix(limit + 1).count <= limit else { throw BridgeError(.payloadTooLarge) }
        var scanner = JSONParser(bytes: Array(text.utf8))
        let value = try scanner.read(depth: 0)
        scanner.whitespace()
        guard scanner.index == scanner.bytes.count else { throw BridgeError(.invalidMessage) }
        return value
    }

    static func envelope(_ fields: [String: JSONValue], for session: DocumentSession) throws -> String {
        guard let document = session.document else { throw BridgeError(.navigationChanged) }
        var fields = fields
        fields["session"] = .string(session.id)
        fields["document"] = .string(document)
        return try envelope(fields)
    }

    static func envelope(_ fields: [String: JSONValue]) throws -> String {
        var fields = fields
        fields["v"] = .number(1)
        let wire = try encode(JSONValue.object(fields))
        _ = try parse(wire)
        return wire
    }

    static func success(_ value: JSONValue) throws -> String {
        try envelope(["ok": .bool(true), "value": value])
    }
    static func failure(_ code: BridgeError.Code, retired: Bool = false) -> String {
        let terminal = retired ? #","retired":true"# : ""
        return #"{"v":1,"ok":false,"error":{"code":"\#(code.rawValue)","message":"\#(code.rawValue)"}\#(terminal)}"#
    }
    static func result(_ wire: String) throws -> JSONValue {
        let reply = try parse(wire)
        try version(reply)
        guard reply["kind"] == nil else { throw BridgeError(.invalidMessage) }
        switch reply["ok"] {
        case .bool(true) where reply["error"] == nil && reply["retired"] == nil:
            if let value = reply["value"] { return value }
        case .bool(false) where reply["value"] == nil && (reply["retired"] == nil || reply["retired"] == .bool(true)):
            if let code = reply["error"]?["code"]?.text, !code.isEmpty, code.utf8.count <= 96,
                let message = reply["error"]?["message"]?.text, message.utf8.count <= 256
            {
                throw BridgeError(rawCode: code)
            }
        default: break
        }
        throw BridgeError(.invalidMessage)
    }
    static func version(_ value: JSONValue) throws {
        guard case .number(let version) = value["v"] else { throw BridgeError(.invalidMessage) }
        guard version == 1 else { throw BridgeError(.unsupportedVersion) }
    }
}
