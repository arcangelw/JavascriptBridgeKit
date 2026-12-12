import JavascriptBridgeKit
import WebKit

@MainActor final class DemoPageLoading {
    var onChange: ((Bool) -> Void)?
    private let seen = NSHashTable<WKNavigation>(options: [.weakMemory, .objectPointerPersonality])
    private var current: WKNavigation?
    private var deadline: Task<Void, Never>?
    private var checkingLayout = false

    func begin(_ navigation: WKNavigation?, in view: WKWebView) {
        guard let navigation else {
            end()
            return
        }
        guard !seen.contains(navigation) else { return }
        seen.add(navigation)
        current = navigation
        checkingLayout = false
        scheduleFallback(after: 6_000_000_000, loading: view)
        onChange?(true)
    }

    private func scheduleFallback(after nanoseconds: UInt64, loading view: WKWebView? = nil) {
        deadline?.cancel()
        deadline = Task { [weak self, weak view] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            if !Task.isCancelled, view?.isLoading == true {
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    func receive(_ event: BridgeNavigationEvent, in view: WKWebView) {
        switch event {
        case .started(let navigation):
            begin(navigation, in: view)
        case .committed:
            break
        case .finished(let navigation):
            guard let navigation, navigation === current, !checkingLayout else { return }
            checkLayout(in: view, navigation: navigation)
        case .failed(let navigation):
            if navigation == nil || navigation === current { end() }
        case .processTerminated:
            end()
        }
    }

    private func checkLayout(in view: WKWebView, navigation: WKNavigation) {
        guard let url = view.url, url.scheme == "https", url.port == nil,
            url.host == "bridge-demo.invalid" || url.host == "denied.invalid"
        else {
            end()
            return
        }
        checkingLayout = true
        scheduleFallback(after: 1_500_000_000)
        view.callAsyncJavaScript(
            """
            if (!document.hidden) await new Promise(resolve => requestAnimationFrame(resolve))
            const box = document.body?.getBoundingClientRect()
            return !!box && box.width > 0 && box.height > 0
            """, in: nil, in: .defaultClient
        ) { [weak self, weak navigation, weak view] result in
            guard let self, let navigation, navigation === self.current, let view,
                case .success(let laidOut) = result, laidOut as? Bool == true
            else { return }
            self.waitForDisplay(in: view, navigation: navigation)
        }
    }

    private func waitForDisplay(in view: WKWebView, navigation: WKNavigation) {
        guard view.window != nil, !view.bounds.isEmpty else {
            end()
            return
        }
        // DOM 已布局时 WebKit 仍可能在提交首帧。只请求一个点的区域，等屏幕更新后再撤掉占位。
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        configuration.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.takeSnapshot(with: configuration) { [weak self, weak navigation] image, _ in
            guard let self, let navigation, navigation === self.current, image != nil else { return }
            self.end()
        }
    }

    func end() {
        current = nil
        deadline?.cancel()
        deadline = nil
        onChange?(false)
    }

    deinit { deadline?.cancel() }
}
