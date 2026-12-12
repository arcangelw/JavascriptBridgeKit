import JavascriptBridgeKit

struct DemoTimeline {
    private let label: String
    private var serial = 0
    private var history: [String] = []

    init(_ label: String) {
        self.label = label
    }

    mutating func record(_ text: String, generation: Int) -> [String] {
        serial += 1
        history.insert("\(label) · \(serial) · 第 \(generation) 代 · \(text)", at: 0)
        if history.count > 64 { history.removeLast() }
        return history
    }
}

extension BridgeState {
    var demoStatus: String {
        switch self {
        case .navigation: return "加载中"
        case .activating: return "握手中"
        case .ready: return "就绪"
        case .failed(let code): return code.rawValue
        case .invalidated: return "已关闭"
        }
    }
}

func demoError(_ error: Error) -> String {
    (error as? BridgeError)?.code.rawValue ?? "资源读取失败"
}
