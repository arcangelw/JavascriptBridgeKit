import UIKit
import WebKit

@MainActor final class DemoBrowser: UIView {
    private let cover = UIView()
    private let progress = UIActivityIndicatorView(style: .medium)
    private let message = UILabel()
    private var observation: NSKeyValueObservation?
    private var browser: WKWebView?
    private var measuredWidth: CGFloat = 0
    private var measuredCategory: UIContentSizeCategory?
    var heightChanged: ((CGFloat) -> Void)?
    private var contentHeight: CGFloat = 180 {
        didSet {
            guard oldValue != contentHeight else { return }
            invalidateIntrinsicContentSize()
            heightChanged?(contentHeight)
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: contentHeight)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = DemoStyle.placeholder
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        clipsToBounds = true
        accessibilityContainerType = .semanticGroup
        cover.backgroundColor = DemoStyle.placeholder
        addSubview(cover)
        progress.color = DemoStyle.accent
        progress.isAccessibilityElement = false
        message.font = .preferredFont(forTextStyle: .headline)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        message.textAlignment = .center
        message.textColor = DemoStyle.detail
        let content = UIStackView(arrangedSubviews: [progress, message])
        content.axis = .vertical
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: cover.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func display(_ page: DemoPanelState) {
        let webView = page.webView
        if browser !== webView {
            observation = nil
            browser?.removeFromSuperview()
            browser = webView
            measuredWidth = 0
            insertSubview(webView, belowSubview: cover)
            accessibilityIdentifier = "page.\(page.instance)"
            webView.accessibilityIdentifier = "web.\(page.instance)"
            message.accessibilityIdentifier = "loading.\(page.instance)"
            observation = webView.scrollView.observe(\.contentSize, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.measureContent() }
            }
            setNeedsLayout()
        }
        let terminated = page.phase == .failed(.processTerminated) && !page.presenting
        cover.isHidden = !page.presenting && !terminated
        webView.accessibilityElementsHidden = !cover.isHidden
        if page.presenting {
            message.text = page.scenario == .host ? "正在载入商店页" : "正在载入离线网页"
            progress.startAnimating()
        } else {
            message.text = terminated ? "网页进程已结束" : nil
            progress.stopAnimating()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cover.frame = bounds
        guard let browser, bounds.width > 0 else { return }
        if bounds.width != measuredWidth || measuredCategory != traitCollection.preferredContentSizeCategory {
            measuredWidth = bounds.width
            measuredCategory = traitCollection.preferredContentSizeCategory
            browser.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 180)
            Task { @MainActor [weak self] in self?.measureContent() }
        } else {
            browser.frame = bounds
        }
    }

    private func measureContent() {
        guard let browser, bounds.width > 0 else { return }
        let height = ceil(browser.scrollView.contentSize.height)
        guard height.isFinite, !browser.scrollView.isZooming, browser.scrollView.zoomScale <= 1 else { return }
        contentHeight = max(180, height)
        if browser.frame != bounds { browser.frame = bounds }
    }
}
