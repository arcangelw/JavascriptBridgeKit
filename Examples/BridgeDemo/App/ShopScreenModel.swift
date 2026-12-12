import Combine
import JavascriptBridgeKit
import WebKit

@MainActor final class ShopScreenModel: ObservableObject {
    let page: ShopPage
    @Published private(set) var state = "准备"
    @Published private(set) var presenting = true
    @Published private(set) var entries: [String] = []

    private let html: String
    private let inventory: InventoryScene
    private let loading = DemoPageLoading()
    private var timeline = DemoTimeline("商店")
    private var visits = 0

    init() throws {
        guard let file = Bundle.main.url(forResource: "shop", withExtension: "html") else {
            throw BridgeError(.invalidConfiguration)
        }
        html = try String(contentsOf: file, encoding: .utf8)
        page = try ShopPage()
        inventory = InventoryScene(page.inventory)
        let report: (String) -> Void = { [weak self] in self?.log($0) }
        inventory.log = report
        page.navigation.log = report
        page.presenter.log = report
        loading.onChange = { [weak self] waiting in
            guard let self, self.presenting != waiting else { return }
            self.presenting = waiting
        }
        page.navigation.observe(loading, for: page.view)
        page.bridge?.onStateChange = { [weak self] state in self?.changed(state) }
        load()
    }

    private func changed(_ phase: BridgeState) {
        if phase == .ready, let bridge = page.bridge {
            inventory.notifyIfReady(on: bridge)
        } else if phase != .activating {
            inventory.cancel()
        }
        state = phase == .invalidated ? "已解绑" : phase.demoStatus
        log(state)
    }

    private func log(_ text: String) {
        entries = timeline.record(text, generation: page.bridge?.generation ?? visits)
    }

    func load() {
        visits += 1
        guard let url = URL(string: "https://bridge-demo.invalid/shop/\(visits)") else {
            loading.end()
            log("商店地址无效")
            return
        }
        inventory.cancel()
        let navigation = page.view.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        loading.begin(navigation, in: page.view)
        if page.bridge == nil { log("宿主 · 已请求新文档，桥接保持解绑") }
    }

    func perform(_ action: DemoAction) {
        if action == .reload {
            load()
            return
        }
        guard let bridge = page.bridge else { return }
        inventory.perform(action, on: bridge)
    }

    func disconnect() {
        inventory.cancel()
        page.disconnect()
    }
}
