import JavascriptBridgeKit
import WebKit

@MainActor final class InventoryScene {
    let module: InventoryModule
    var log: ((String) -> Void)?
    private var confirmed: Int
    private var write: Task<Void, Never>?
    private var notification: Task<Void, Never>?
    private var needsNotification = false

    init(_ module: InventoryModule) {
        self.module = module
        confirmed = module.quantity
        module.didRead = { [weak self] quantity in
            self?.log?("Web → Swift · inventory.read · A1 返回 \(quantity) 件")
        }
    }

    func perform(_ action: DemoAction, on bridge: WebBridge) {
        guard bridge.state != .invalidated else { return }
        do {
            switch action {
            case .stock:
                stock(on: bridge)
                return
            case .uninstall:
                guard module.installed else { return }
                module.uninstall()
            case .reinstall:
                try module.install(on: bridge)
            default:
                return
            }
            cancel()
            needsNotification = true
            notifyIfReady(on: bridge)
            log?(module.installed ? "Swift · 已重新安装 inventory.read，请读取库存" : "Swift · 已卸载 inventory.read")
        } catch {
            log?("Swift · inventory.read · \(demoError(error))")
        }
    }

    func notifyIfReady(on bridge: WebBridge) {
        guard needsNotification, bridge.state == .ready else { return }
        needsNotification = false
        let available = module.installed
        let generation = bridge.generation
        notification = Task { [weak self, weak bridge] in
            guard let bridge, !Task.isCancelled, generation == bridge.generation else { return }
            do {
                try await bridge.emit("inventory.availability", available)
            } catch {
                guard !Task.isCancelled, generation == bridge.generation else { return }
                self?.log?("Swift → Web · inventory.availability · \(demoError(error))，请重新读取库存")
            }
        }
    }

    private func stock(on bridge: WebBridge) {
        guard module.installed else {
            log?("Swift · 库存模块已卸载，请先重新安装")
            return
        }
        guard write == nil else {
            log?("Swift · 正在核对库存，请勿重复入库")
            return
        }
        let generation = bridge.generation
        let previous = module.quantity
        // 上次写入可能已生效，网页却没收到快照。先核对显示值，避免把重试当作第二次入库。
        let needsCheck = confirmed != previous
        write = Task { [weak self, weak bridge, module] in
            guard let bridge, !Task.isCancelled, generation == bridge.generation else { return }
            defer { if !Task.isCancelled { self?.write = nil } }
            if needsCheck {
                let applied = await Self.displays(previous, in: bridge.webView)
                guard !Task.isCancelled, generation == bridge.generation else { return }
                guard applied else {
                    self?.reportUnsynced(previous)
                    return
                }
                self?.confirmed = previous
            }
            do {
                try await module.stock()
            } catch {
                guard !Task.isCancelled, generation == bridge.generation else { return }
                if module.quantity == previous {
                    self?.log?("Swift · 入库失败 · \(demoError(error))")
                } else {
                    self?.reportUnsynced(module.quantity)
                }
                return
            }
            guard !Task.isCancelled, generation == bridge.generation else { return }
            let quantity = module.quantity
            let applied = await Self.displays(quantity, in: bridge.webView)
            guard !Task.isCancelled, generation == bridge.generation else { return }
            guard applied else {
                self?.reportUnsynced(quantity)
                return
            }
            self?.confirmed = quantity
            self?.log?("Swift → Web · inventory.changed · 已入库，网页显示 \(quantity) 件")
        }
    }

    private static func displays(_ quantity: Int, in view: WKWebView) async -> Bool {
        // 零个监听者也能收到事件回执。只有这个受控页面约定了可用于核对的 DOM 字段。
        await withCheckedContinuation { continuation in
            view.callAsyncJavaScript(
                "return document.querySelector('#quantity')?.dataset.value ?? null", in: nil, in: .defaultClient
            ) { result in
                continuation.resume(returning: (try? result.get() as? String) == String(quantity))
            }
        }
    }

    private func reportUnsynced(_ quantity: Int) {
        log?("Swift → Web · inventory.changed · 已入库至 \(quantity) 件，网页未同步。请只点「读取库存」，不要重复入库。")
    }

    func cancel() {
        write?.cancel()
        write = nil
        notification?.cancel()
        notification = nil
    }

    deinit {
        write?.cancel()
        notification?.cancel()
    }
}
