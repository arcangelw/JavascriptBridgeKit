import SwiftUI
import UIKit

@MainActor final class DemoSceneController: UIViewController {
    private let scenario: DemoScenario
    private let selector = UISegmentedControl(items: ["A", "B"])
    private var cleanup: [() -> Void] = []

    init(_ scenario: DemoScenario, swiftUI: Bool) throws {
        self.scenario = scenario
        super.init(nibName: nil, bundle: nil)
        title = scenario.rawValue
        navigationItem.backButtonDisplayMode = .minimal
        let guide = UIBarButtonItem(
            title: "说明", primaryAction: UIAction { [weak self] _ in self?.showGuide() })
        guide.accessibilityIdentifier = "scene.guide"
        navigationItem.rightBarButtonItem = guide

        let implementation = swiftUI ? "SwiftUI" : "UIKit"
        if scenario == .host {
            let model = try ShopScreenModel()
            let pane: UIViewController =
                swiftUI
                ? UIHostingController(rootView: ShopScreen(model: model))
                : BridgeViewController(shop: model)
            addChild(pane)
            cleanup.append { model.disconnect() }
        } else {
            let router = scenario == .pair ? NavigationForwarder() : nil
            do {
                for label in scenario == .pair ? ["A", "B"] : [implementation] {
                    let session = try DemoSession(label, forwarder: router, scenario: scenario)
                    let pane: UIViewController =
                        swiftUI
                        ? UIHostingController(rootView: BridgeScreen(session, title: label))
                        : BridgeViewController(session, title: label)
                    addChild(pane)
                    cleanup.append { session.close() }
                }
            } catch {
                close()
                throw error
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        if scenario == .pair {
            selector.accessibilityIdentifier = "pair.instance"
            selector.accessibilityLabel = "查看实例"
            selector.selectedSegmentIndex = 0
            selector.addAction(
                UIAction { [weak self] _ in
                    self?.view.endEditing(true)
                    self?.view.setNeedsLayout()
                }, for: .valueChanged)
            view.addSubview(selector)
        }
        for pane in children {
            view.addSubview(pane.view)
            pane.didMove(toParent: self)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var frame = view.safeAreaLayoutGuide.layoutFrame
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        if keyboardTop > frame.minY {
            frame.size.height = min(frame.height, keyboardTop - frame.minY)
        }
        let compact = frame.width < 720 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let switching = scenario == .pair && compact
        let columns = switching ? 1 : children.count
        let width = min(700, frame.width / CGFloat(columns))
        let origin = frame.midX - width * CGFloat(columns) / 2
        selector.isHidden = !switching
        if switching {
            let height = DemoStyle.sizeSelector(selector, width: width - 32)
            selector.frame = CGRect(x: origin + 16, y: frame.minY + 4, width: width - 32, height: height)
            frame = frame.inset(by: UIEdgeInsets(top: height + 8, left: 0, bottom: 0, right: 0))
        }
        for (index, pane) in children.enumerated() {
            let visible = !switching || selector.selectedSegmentIndex == index
            if !visible && !pane.view.isHidden { pane.view.endEditing(true) }
            pane.view.isHidden = !visible
            pane.view.accessibilityElementsHidden = !visible
            let offset = switching ? 0 : CGFloat(index) * width
            pane.view.frame = CGRect(x: origin + offset, y: frame.minY, width: width, height: max(0, frame.height))
        }
    }

    private func showGuide() {
        view.endEditing(true)
        let guide = UIHostingController(rootView: DemoGuide(scenario: scenario))
        guide.title = "接入说明"
        navigationController?.pushViewController(guide, animated: true)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { close() }
    }

    func close() {
        let operations = cleanup
        cleanup.removeAll()
        for operation in operations { operation() }
    }
}
