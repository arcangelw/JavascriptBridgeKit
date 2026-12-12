import Combine
import UIKit

@MainActor final class BridgeViewController: UIViewController {
    private let snapshot: () -> DemoPanelState
    private var observation: AnyCancellable?
    private let native = UIStackView()
    private let header = UIStackView()
    private let heading = label(.headline)
    private let status = label(.subheadline)
    private let symbol = UIImageView()
    private let hint = label(.subheadline)
    private let input = UITextField()
    private let actions = UIStackView()
    private let browser = DemoBrowser()
    private let toggle = UIButton(type: .system)
    private let result = label(.subheadline)
    private let history = UIStackView()
    private var buttons: [UIButton] = []
    private var columns = 0
    private var availableWidth: CGFloat = 0
    private var category: UIContentSizeCategory?
    private var expanded = false
    private var entries: [String] = []

    convenience init(_ session: DemoSession, title: String = "UIKit") {
        self.init(model: session) { DemoPanelState(session: $0, title: title) }
    }

    init<Model: ObservableObject>(model: Model, content: @escaping (Model) -> DemoPanelState) {
        snapshot = { content(model) }
        super.init(nibName: nil, bundle: nil)
        observation = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refresh()
        }
    }

    required init?(coder: NSCoder) { nil }

    private static func label(_ style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView(arrangedSubviews: [native, browser, toggle, result, history])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(8, after: toggle)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            toggle.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
        configureNative()
        configureTimeline()
        refresh()
    }

    private func configureNative() {
        native.axis = .vertical
        native.spacing = 12
        native.isLayoutMarginsRelativeArrangement = true
        native.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        native.backgroundColor = .secondarySystemBackground
        native.layer.cornerRadius = 18
        native.layer.cornerCurve = .continuous
        native.addArrangedSubview(header)
        heading.accessibilityTraits.insert(.header)
        header.addArrangedSubview(heading)
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
        symbol.adjustsImageSizeForAccessibilityContentSizeCategory = true
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        symbol.isAccessibilityElement = false
        let badge = UIStackView(arrangedSubviews: [symbol, status])
        badge.alignment = .center
        badge.spacing = 6
        status.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        header.addArrangedSubview(badge)
        header.spacing = 8
        native.addArrangedSubview(hint)

        let page = snapshot()
        if let session = page.editable {
            input.font = .preferredFont(forTextStyle: .body)
            input.adjustsFontForContentSizeCategory = true
            input.borderStyle = .roundedRect
            input.autocorrectionType = .no
            input.autocapitalizationType = .none
            input.clearButtonMode = .whileEditing
            input.returnKeyType = .done
            input.placeholder = "原生输入"
            input.accessibilityLabel = "原生输入"
            input.accessibilityIdentifier = "input.\(page.instance)"
            input.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            input.addAction(
                UIAction { [weak input, weak session] _ in session?.input = input?.text ?? "" }, for: .editingChanged)
            input.addAction(UIAction { [weak input] _ in input?.resignFirstResponder() }, for: .editingDidEndOnExit)
            native.addArrangedSubview(input)
        }
        actions.axis = .vertical
        actions.spacing = 8
        native.addArrangedSubview(actions)
    }

    private func configureTimeline() {
        let instance = snapshot().instance
        toggle.accessibilityIdentifier = "timeline.\(instance)"
        toggle.tintColor = DemoStyle.accent
        toggle.contentHorizontalAlignment = .leading
        toggle.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                expanded.toggle()
                updateTimeline()
            }, for: .touchUpInside)
        result.accessibilityIdentifier = "result.\(instance)"
        history.axis = .vertical
        history.spacing = 16
        updateTimeline()
    }

    private func updateTimeline() {
        var configuration = UIButton.Configuration.plain()
        configuration.title = expanded ? "时间线" : "最近结果"
        configuration.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 10
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.contentInsets = .zero
        configuration.titleTextAttributesTransformer = Self.titleAttributes
        toggle.configuration = configuration
        toggle.accessibilityLabel = expanded ? "收起时间线" : "展开时间线"
        result.text = entries.first ?? "等待首次操作"
        history.isHidden = !expanded || entries.count < 2
        for item in history.arrangedSubviews { item.removeFromSuperview() }
        guard expanded else { return }
        let instance = snapshot().instance
        for (index, entry) in entries.dropFirst().enumerated() {
            let row = Self.label(.subheadline)
            row.text = entry
            row.accessibilityIdentifier = "history.\(instance).\(index)"
            history.addArrangedSubview(row)
        }
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let page = snapshot()
        heading.text = page.heading
        status.text = page.status
        status.accessibilityLabel = "\(page.instance)，\(page.status)"
        status.accessibilityIdentifier = "status.\(page.instance)"
        status.textColor = page.failed ? DemoStyle.warning : DemoStyle.accent
        symbol.image = UIImage(systemName: page.statusSymbol)
        symbol.tintColor = status.textColor
        hint.text = page.hint
        hint.textColor = page.failed ? DemoStyle.warning : DemoStyle.detail
        hint.isHidden = page.hint == nil
        if let session = page.editable, !input.isFirstResponder, input.text != session.input {
            input.text = session.input
        }
        if entries != page.entries {
            entries = page.entries
            updateTimeline()
        }
        browser.display(page)
        updateControls(page)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let size = traitCollection.preferredContentSizeCategory
        guard view.bounds.width != availableWidth || category != size else { return }
        availableWidth = view.bounds.width
        category = size
        updateControls(snapshot())
    }

    private static var titleAttributes: UIConfigurationTextAttributesTransformer {
        UIConfigurationTextAttributesTransformer { original in
            var attributes = original
            attributes.font = .preferredFont(forTextStyle: .headline)
            return attributes
        }
    }

    private func updateControls(_ page: DemoPanelState) {
        let width = view.bounds.width - 64
        guard width > 0 else { return }
        let vertical =
            traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            || page.needsStackedHeading(width: width)
        header.axis = vertical ? .vertical : .horizontal
        header.alignment = vertical ? .leading : .center
        let count = page.columns(width: width)
        let controls = page.controls
        if count != columns || controls.map({ "action.\($0.id)" }) != buttons.map(\.accessibilityIdentifier) {
            columns = count
            rebuildButtons(controls)
        }
        for (button, control) in zip(buttons, controls) {
            let filled = control.primary && control.enabled
            let ink = control.enabled ? DemoStyle.accent : DemoStyle.detail
            var configuration = UIButton.Configuration.plain()
            configuration.title = control.title
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.titleAlignment = .center
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
            configuration.titleTextAttributesTransformer = Self.titleAttributes
            configuration.baseForegroundColor = filled ? DemoStyle.onAccent : ink
            configuration.background.backgroundColor = filled ? DemoStyle.accent : .systemBackground
            configuration.background.strokeColor = ink
            configuration.background.strokeWidth = 1
            configuration.background.cornerRadius = 12
            configuration.cornerStyle = .fixed
            button.configuration = configuration
            button.isEnabled = control.enabled
        }
    }

    private func rebuildButtons(_ controls: [DemoControl]) {
        for row in actions.arrangedSubviews { row.removeFromSuperview() }
        buttons.removeAll()
        for start in stride(from: 0, to: controls.count, by: columns) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 8
            actions.addArrangedSubview(row)
            for control in controls[start..<min(start + columns, controls.count)] {
                let button = UIButton(type: .system)
                button.accessibilityIdentifier = "action.\(control.id)"
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
                button.addAction(
                    UIAction { [weak self] _ in
                        self?.view.endEditing(true)
                        control.run()
                    }, for: .touchUpInside)
                buttons.append(button)
                row.addArrangedSubview(button)
            }
        }
    }
}
