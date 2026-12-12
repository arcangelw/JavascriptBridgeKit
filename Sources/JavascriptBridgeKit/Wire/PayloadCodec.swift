import Foundation

extension Wire {
    static func encode<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data: Data
        do { data = try encoder.encode(value) } catch EncodingError.invalidValue(let invalid, _) {
            if let number = invalid as? Double, !number.isFinite { throw BridgeError(.invalidPayload) }
            if let number = invalid as? Float, !number.isFinite { throw BridgeError(.invalidPayload) }
            if let number = invalid as? Decimal, number.isNaN { throw BridgeError(.invalidPayload) }
            throw BridgeError(.encodingFailed)
        } catch { throw BridgeError(.encodingFailed) }
        guard data.count <= limit else { throw BridgeError(.payloadTooLarge) }
        return String(decoding: data, as: UTF8.self)
    }

    static func payload<Value: Encodable>(_ value: Value) throws -> JSONValue {
        let text = try encode(value)
        do { return try parse(text) } catch let error as BridgeError where error.code == .invalidMessage {
            throw BridgeError(.invalidPayload)
        }
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ value: JSONValue) throws -> Value {
        // 入站报文已经通过预算检查，重新编码同一数值可能使用更长的十进制表示。
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: JSONEncoder().encode(value)) } catch {
            throw BridgeError(.invalidPayload)
        }
    }
}
