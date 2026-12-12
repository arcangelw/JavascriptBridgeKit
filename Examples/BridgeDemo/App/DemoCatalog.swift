import UIKit

@main @MainActor final class AppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor final class DemoSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard session.role == .windowApplication, let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = .systemGroupedBackground
        window.tintColor = DemoStyle.accent
        window.rootViewController = UINavigationController(rootViewController: DemoCatalog())
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        let navigation = window?.rootViewController as? UINavigationController
        for case let scene as DemoSceneController in navigation?.viewControllers ?? [] {
            scene.close()
        }
        window = nil
    }
}

@MainActor final class DemoCatalog: UITableViewController {
    let scenarios = DemoScenario.allCases
    let implementationSelector = UISegmentedControl(items: ["UIKit", "SwiftUI"])

    init() {
        super.init(style: .insetGrouped)
        title = "桥接示例"
        navigationItem.backButtonDisplayMode = .minimal
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.accessibilityIdentifier = "catalog"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 84
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "scenario")

        implementationSelector.accessibilityIdentifier = "catalog.implementation"
        implementationSelector.accessibilityLabel = "界面实现"
        implementationSelector.selectedSegmentIndex = 0
        let header = UIView()
        header.addSubview(implementationSelector)
        tableView.tableHeaderView = header
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let header = tableView.tableHeaderView else { return }
        let bounds = tableView.layoutMarginsGuide.layoutFrame
        let height = DemoStyle.sizeSelector(implementationSelector, width: bounds.width)
        implementationSelector.frame = CGRect(x: bounds.minX, y: 12, width: bounds.width, height: height)
        if header.frame.height != height + 12 {
            header.frame.size.height = height + 12
            tableView.tableHeaderView = header
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        scenarios.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "JavascriptBridgeKit · 六个示例均可离线运行"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let scenario = scenarios[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "scenario", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = scenario.rawValue
        content.textProperties.font = .preferredFont(forTextStyle: .headline)
        content.textProperties.numberOfLines = 0
        content.secondaryText = scenario.summary
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.secondaryTextProperties.color = DemoStyle.detail
        content.secondaryTextProperties.numberOfLines = 0
        content.textToSecondaryTextVerticalPadding = 4
        content.directionalLayoutMargins.top = 14
        content.directionalLayoutMargins.bottom = 14
        content.image = UIImage(systemName: scenario.symbol)
        content.imageProperties.tintColor = DemoStyle.accent
        content.imageProperties.reservedLayoutSize = CGSize(width: 30, height: 0)
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            content.image = nil
        }
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "catalog.\(scenario.key)"
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        open(scenarios[indexPath.row])
    }

    private func open(_ scenario: DemoScenario) {
        do {
            let controller = try DemoSceneController(
                scenario, swiftUI: implementationSelector.selectedSegmentIndex == 1)
            navigationController?.pushViewController(controller, animated: true)
        } catch {
            let alert = UIAlertController(
                title: "无法打开\(scenario.rawValue)", message: "请检查离线资源和桥接配置。\n\(error)", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in self?.open(scenario) })
            present(alert, animated: true)
        }
    }
}
