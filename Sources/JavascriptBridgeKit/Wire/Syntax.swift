import Foundation

enum Syntax {
    static func validName(_ name: String) -> Bool {
        name.utf8.count <= 96 && !name.hasPrefix("bridge.")
            && name.range(
                of: #"\A[a-z][A-Za-z0-9]*(?:\.[a-z][A-Za-z0-9]*)+\z"#,
                options: .regularExpression) != nil
    }

    static func validID(_ value: String?) -> Bool {
        guard let value, value.utf8.count == 36 else { return false }
        return value.range(
            of: #"\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z"#,
            options: .regularExpression) != nil
    }

    static func validGeneration(_ value: Double) -> Bool {
        value > 0 && value <= 9_007_199_254_740_991 && value.rounded() == value
    }

    static func id() -> String { UUID().uuidString.lowercased() }
}
