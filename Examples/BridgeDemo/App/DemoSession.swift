import Combine
import JavascriptBridgeKit
import WebKit

@MainActor final class DemoSession: ObservableObject {
    let scenario: DemoScenario
    @Published var input: String
    @Published private(set) var bridge: WebBridge
    @Published private(set) var status = "等待加载"
    @Published private(set) var presenting = true
    @Published private(set) var entries: [String] = []

    private let label: String
    private let resources: Bundle
    private let forwarder: NavigationForwarder
    private var timeline: DemoTimeline
    private var instance: DemoInstance
    private var closed = false

    init(
        _ label: String, forwarder: NavigationForwarder? = nil, resources: Bundle = .main,
        scenario: DemoScenario = .first
    ) throws {
        let page = try DemoDocument(scenario, resources: resources)
        self.label = label
        self.scenario = scenario
        self.resources = resources
        self.forwarder = forwarder ?? NavigationForwarder()
        input = "\(label) 你好"
        timeline = DemoTimeline(label)
        instance = try DemoInstance(label, scenario: scenario)
        bridge = instance.bridge
        connect(page)
    }

    private func connect(_ page: DemoDocument) {
        let bridge = bridge
        forwarder.route(bridge)
        forwarder.observe(instance.loading, for: bridge.webView)
        instance.loading.onChange = { [weak self] waiting in
            guard let self, self.presenting != waiting else { return }
            self.presenting = waiting
        }
        // 新实例的代际会从头计数。用实例身份挡住重建前尚未返回的日志和状态通知。
        let report: (String) -> Void = { [weak self, weak bridge] text in
            guard let self, self.bridge === bridge, !self.closed else { return }
            self.log(text)
        }
        instance.calls.log = report
        instance.recovery.log = report
        instance.inventory?.log = report
        bridge.onStateChange = { [weak self, weak bridge] state in
            guard let self, self.bridge === bridge else { return }
            self.changed(state)
        }
        instance.load(page)
    }

    private func changed(_ state: BridgeState) {
        var diagnostic: String?
        switch state {
        case .navigation:
            instance.navigationStarted()
        case .ready:
            instance.inventory?.notifyIfReady(on: bridge)
        case .failed(.forbiddenOrigin):
            diagnostic = instance.recovery.showDenial(in: bridge.webView)
        case .invalidated, .failed(.processTerminated):
            instance.stop()
        case .activating, .failed:
            break
        }
        status = state.demoStatus
        log(diagnostic ?? status)
    }

    func log(_ text: String) {
        entries = timeline.record(text, generation: bridge.generation)
    }

    func load(denied: Bool = false) throws {
        guard !closed else { throw BridgeError(.invalidated) }
        let page = try DemoDocument(scenario, resources: resources, denied: denied)
        instance.load(page)
    }

    func perform(_ action: DemoAction) {
        guard !closed else { return }
        do {
            switch action {
            case .echo, .event, .pause, .missing, .cancel:
                instance.calls.perform(action, input: input, on: bridge)
            case .stock, .uninstall, .reinstall:
                instance.inventory?.perform(action, on: bridge)
            case .hold:
                if scenario == .recovery { instance.recovery.hold(on: bridge) }
            case .release:
                instance.recovery.release()
            case .back, .forward:
                let view = bridge.webView
                if let navigation = action == .back ? view.goBack() : view.goForward() {
                    instance.begin(navigation)
                }
            case .reload, .denied:
                try load(denied: action == .denied)
            case .rebuild:
                // 资源读取和方法安装都可能抛错。两步完成前，原视图与进行中的调用保持可用。
                let page = try DemoDocument(scenario, resources: resources)
                let next = try DemoInstance(label, scenario: scenario)
                detach()
                presenting = true
                instance = next
                bridge = next.bridge
                connect(page)
            }
        } catch {
            log(demoError(error))
        }
    }

    private func detach() {
        bridge.onStateChange = nil
        forwarder.observe(nil, for: bridge.webView)
        forwarder.unroute(bridge)
        instance.loading.onChange = nil
        instance.stop()
        instance.inventory?.module.uninstall()
        bridge.invalidate()
    }

    func close() {
        guard !closed else { return }
        closed = true
        detach()
        presenting = false
        status = BridgeState.invalidated.demoStatus
    }
}

@MainActor private final class DemoInstance {
    let bridge: WebBridge
    let calls = DemoCalls()
    let recovery = DemoRecovery()
    let inventory: InventoryScene?
    let loading = DemoPageLoading()

    init(_ label: String, scenario: DemoScenario) throws {
        inventory = scenario == .inventory ? InventoryScene(InventoryModule()) : nil
        bridge = try calls.makeBridge()
        do {
            try bridge.register("native.identity", input: BridgeNull.self, output: String.self) { _ in label }
            try recovery.install(on: bridge, allowHolds: scenario == .recovery)
            try inventory?.module.install(on: bridge)
        } catch {
            bridge.invalidate()
            throw error
        }
    }

    func load(_ page: DemoDocument) {
        begin(bridge.webView.loadSimulatedRequest(page.request, responseHTML: page.html))
    }

    func begin(_ navigation: WKNavigation?) {
        navigationStarted()
        loading.begin(navigation, in: bridge.webView)
    }

    func navigationStarted() {
        calls.cancel()
        inventory?.cancel()
        recovery.navigationStarted()
    }

    func stop() {
        calls.cancel()
        inventory?.cancel()
        recovery.reset()
        loading.end()
    }

    deinit {
        let bridge = bridge
        Task { @MainActor in bridge.invalidate() }
    }
}

private struct DemoDocument {
    let request: URLRequest
    let html: String

    init(_ scenario: DemoScenario, resources: Bundle, denied: Bool = false) throws {
        let resource = denied ? "denied" : "index"
        let address =
            denied
            ? "https://denied.invalid/index.html"
            : "https://bridge-demo.invalid/index.html?scene=\(scenario.webScene)"
        guard let file = resources.url(forResource: resource, withExtension: "html"), let url = URL(string: address)
        else {
            throw BridgeError(.invalidConfiguration)
        }
        request = URLRequest(url: url)
        html = try String(contentsOf: file, encoding: .utf8)
    }
}
