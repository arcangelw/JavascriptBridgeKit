import JavascriptBridgeKit
import UIKit
import WebKit

@MainActor struct DemoControl: Identifiable {
    let id: String
    let title: String
    let primary: Bool
    let enabled: Bool
    let run: () -> Void
}

@MainActor struct DemoPanelState {
    let scenario: DemoScenario
    let instance: String
    let webView: WKWebView
    let phase: BridgeState?
    let presenting: Bool
    let entries: [String]
    private let perform: (DemoAction) -> Void
    private var session: DemoSession?
    private var host: ShopScreenModel?

    init(session: DemoSession, title: String) {
        scenario = session.scenario
        instance = title
        webView = session.bridge.webView
        phase = session.bridge.state
        presenting = session.presenting
        entries = session.entries
        perform = session.perform
        self.session = session
    }

    init(host: ShopScreenModel, title: String) {
        scenario = .host
        instance = title
        webView = host.page.view
        phase = host.page.bridge?.state
        presenting = host.presenting
        entries = host.entries
        perform = host.perform
        self.host = host
    }

    var heading: String {
        switch scenario {
        case .host: "ShopWebView · \(instance)"
        case .inventory: "原生仓库 · \(instance)"
        case .pair: "实例 \(instance)"
        default: "原生端 · \(instance)"
        }
    }

    var status: String {
        switch phase {
        case .navigation: "载入中"
        case .activating: "握手中"
        case .ready: "已就绪"
        case .failed(.forbiddenOrigin): "来源被拒"
        case .failed(.processTerminated): "连接中断"
        case .failed: "连接失败"
        case .invalidated, nil: scenario == .host ? "已解绑" : "已关闭"
        }
    }

    var failed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var statusSymbol: String {
        switch phase {
        case .navigation, .activating: "hourglass"
        case .ready: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .invalidated, nil: "minus.circle"
        }
    }

    var hint: String? {
        switch phase {
        case .navigation: "正在载入离线页面，连接就绪后即可调用。"
        case .activating: "等待网页确认连接，桥接调用暂不可用。"
        case .failed(.forbiddenOrigin): "此来源无权调用原生方法。点「重载」回到允许页。"
        case .failed(.processTerminated): "网页内容进程已结束，请重新载入。"
        case .failed(let error): "未能建立连接（\(error.rawValue)），请重新载入页面。"
        case .invalidated, nil:
            scenario == .host ? "库存已断开，宿主仍能处理链接和弹窗。打开新文档可核对脚本。" : "请返回目录重新打开示例。"
        case .ready: nil
        }
    }

    var editable: DemoSession? {
        scenario == .first || scenario == .pair ? session : nil
    }

    var controls: [DemoControl] {
        let perform = self.perform
        let actions = scenario.actions
        let main = failed ? DemoAction.reload : actions.first
        var controls = actions.map { action in
            DemoControl(
                id: "\(action).\(instance)", title: action.rawValue, primary: action == main, enabled: enabled(action)
            ) { perform(action) }
        }
        if let host {
            controls.append(
                DemoControl(
                    id: "disconnect.\(instance)", title: "解绑", primary: false, enabled: host.page.bridge != nil,
                    run: host.disconnect))
            controls.append(
                DemoControl(
                    id: "document.\(instance)", title: "新文档", primary: failed || phase == nil, enabled: true,
                    run: host.load))
        } else if failed && !actions.contains(.reload) {
            controls.insert(
                DemoControl(id: "reload.\(instance)", title: "重新载入", primary: true, enabled: true) {
                    perform(.reload)
                }, at: 0)
        }
        return controls
    }

    func needsStackedHeading(width: CGFloat) -> Bool {
        let title = UIFont.preferredFont(forTextStyle: .headline)
        let badge = UIFont.preferredFont(forTextStyle: .subheadline)
        let textWidth = (heading as NSString).size(withAttributes: [.font: title]).width
        let badgeWidth = (status as NSString).size(withAttributes: [.font: badge]).width
        return textWidth + badgeWidth + badge.lineHeight + 26 > width
    }

    private func enabled(_ action: DemoAction) -> Bool {
        switch action {
        case .reload, .rebuild, .denied, .release, .cancel: true
        case .uninstall, .reinstall: phase != nil && phase != .invalidated
        case .back: webView.canGoBack
        case .forward: webView.canGoForward
        default: phase == .ready
        }
    }

    func columns(width: CGFloat) -> Int {
        let labels = controls.map { $0.title as NSString }
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .headline)]
        let widest = labels.map { ceil($0.size(withAttributes: attributes).width) }.max() ?? 0
        return max(1, min(labels.count, Int((width + 8) / (widest + 32))))
    }
}
