import Foundation

struct JSONParser {
    let bytes: [UInt8]
    var index = 0
    var next: UInt8? { index < bytes.count ? bytes[index] : nil }
    mutating func whitespace() {
        while let byte = next, [9, 10, 13, 32].contains(byte) { index += 1 }
    }
    mutating func take(_ byte: UInt8) -> Bool {
        guard next == byte else { return false }
        index += 1
        return true
    }

    mutating func read(depth: Int) throws -> JSONValue {
        whitespace()
        switch next {
        case 123, 91:
            guard depth < 32 else { throw BridgeError(.payloadTooLarge) }
            if take(123) {
                var fields: [String: JSONValue] = [:]
                whitespace()
                if take(125) { return .object(fields) }
                repeat {
                    whitespace()
                    let key = try string()
                    // 解转义后按 Swift 字符串的规范等价性判重。先写入字典会覆盖同名字段，丢失冲突证据。
                    guard fields[key] == nil else { throw BridgeError(.invalidMessage) }
                    whitespace()
                    guard take(58) else { throw BridgeError(.invalidMessage) }
                    fields[key] = try read(depth: depth + 1)
                    whitespace()
                } while take(44)
                guard take(125) else { throw BridgeError(.invalidMessage) }
                return .object(fields)
            }
            index += 1
            var values: [JSONValue] = []
            whitespace()
            if take(93) { return .array(values) }
            repeat {
                values.append(try read(depth: depth + 1))
                whitespace()
            } while take(44)
            guard take(93) else { throw BridgeError(.invalidMessage) }
            return .array(values)
        case 34: return .string(try string())
        case 110: return try literal("null", .null)
        case 116: return try literal("true", .bool(true))
        case 102: return try literal("false", .bool(false))
        default:
            let start = index
            while let byte = next, (48...57).contains(byte) || [43, 45, 46, 69, 101].contains(byte) { index += 1 }
            let token = String(decoding: bytes[start..<index], as: UTF8.self)
            guard
                token.range(
                    of: #"\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z"#,
                    options: .regularExpression) != nil
            else { throw BridgeError(.invalidMessage) }
            // 区分合法的 0e-9 与非零数下溢得到的 0。指数中的非零数字不参与判断。
            let mantissa = token.prefix { $0 != "e" && $0 != "E" }
            guard let value = Double(token), value.isFinite, abs(value) <= 9_007_199_254_740_991,
                value != 0 || !mantissa.contains(where: { ("1"..."9").contains($0) })
            else {
                throw BridgeError(.invalidPayload)
            }
            return .number(value == 0 ? 0 : value)
        }
    }

    mutating func literal(_ text: String, _ value: JSONValue) throws -> JSONValue {
        guard bytes[index...].starts(with: text.utf8) else { throw BridgeError(.invalidMessage) }
        index += text.utf8.count
        return value
    }

    mutating func string() throws -> String {
        let start = index
        guard take(34) else { throw BridgeError(.invalidMessage) }
        while let byte = next {
            index += 1
            if byte == 92 {
                guard next != nil else { break }
                index += 1
            } else if byte == 34 {
                do { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) } catch {
                    throw BridgeError(.invalidMessage)
                }
            }
        }
        throw BridgeError(.invalidMessage)
    }
}
