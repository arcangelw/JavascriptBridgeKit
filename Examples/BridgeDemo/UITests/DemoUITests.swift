import XCTest

@MainActor private struct DemoApp {
    let app = XCUIApplication()

    init(_ task: String, using implementation: String = "UIKit") {
        app.launch()
        open(task, using: implementation)
    }

    func open(_ task: String, using implementation: String) {
        let catalog = app.tables["catalog"]
        let option = catalog.buttons[implementation]
        tap(option)
        XCTAssertTrue(option.isSelected)
        tap(catalog.cells["catalog.\(task)"])
    }

    func back() {
        tap(app.navigationBars.buttons.firstMatch)
    }

    func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard element.exists || element.waitForExistence(timeout: 8) else {
            XCTFail("找不到操作控件 \(element)", file: file, line: line)
            return
        }
        if !element.isEnabled {
            let predicate = NSPredicate(format: "enabled == true")
            let enabled = XCTNSPredicateExpectation(predicate: predicate, object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed, file: file, line: line)
        }
        element.tap()
    }

    func perform(_ action: String, on instance: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(app.buttons["action.\(action).\(instance)"], file: file, line: line)
    }

    var web: XCUIElement { app.webViews.firstMatch }

    func pane(_ instance: String) -> XCUIElement {
        let option = app.buttons[instance]
        if option.exists {
            tap(option)
            XCTAssertTrue(option.isSelected)
        }
        let page = app.descendants(matching: .any).matching(identifier: "page.\(instance)").firstMatch
        if page.exists { return page }
        return app.webViews.containing(.staticText, identifier: "新文档 · \(instance)").firstMatch
    }

    func shows(
        _ text: String, in container: XCUIElement? = nil, timeout: TimeInterval = 8,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let match = (container ?? web).staticTexts.matching(predicate).firstMatch
        XCTAssertTrue(match.exists || match.waitForExistence(timeout: timeout), "未展示 \(text)", file: file, line: line)
    }

    func result(
        _ instance: String, contains text: String, replacing previous: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let predicate = NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@ AND label != %@", "result.\(instance)", text, previous)
        let match = app.staticTexts.matching(predicate).firstMatch
        XCTAssertTrue(
            match.exists || match.waitForExistence(timeout: 8),
            "\(instance) 最近结果未更新为 \(text)", file: file, line: line)
    }

    func edit(_ field: XCUIElement, initial: String, typing suffix: String) throws -> String {
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, initial)
        tap(field)
        field.typeText(suffix)
        let actual = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(actual.contains(suffix))
        XCTAssertNotEqual(actual, initial)
        return actual
    }

    func verifyInventory(_ implementation: String) {
        shows("A1 库存 7")
        tap(web.buttons["读取库存"])
        shows("Web → Swift · inventory.read")
        perform("stock", on: implementation)
        shows("A1 库存 8")
        shows("Swift → Web · inventory.changed")
        tap(web.buttons["错误库存样本"])
        shows("库存响应字段无效，已保留最近一次有效值。")
        shows("A1 库存 8")
        perform("uninstall", on: implementation)
        shows("已卸载，再次读取可查看错误。")
        tap(web.buttons["读取库存"])
        shows("methodNotFound")
        perform("reinstall", on: implementation)
        shows("已安装，请重新读取。")
        tap(web.buttons["读取库存"])
        shows("Web → Swift · inventory.read")
        shows("A1 库存 8")
    }

    func verifyDisconnectedDocument(_ implementation: String) {
        perform("document", on: implementation)
        shows("目录 → 收银 · SDK undefined")
        shows("宿主可用，库存桥接未连接。")
        XCTAssertFalse(web.buttons["读取库存"].isEnabled)
        result(implementation, contains: "已请求新文档，桥接保持解绑")
    }

    func verifyPanes() {
        for instance in ["A", "B"] {
            let page = pane(instance)
            shows("就绪 · \(instance)", in: page, timeout: 45)
            perform("echo", on: instance)
            result(instance, contains: "\(instance) 你好 → \(instance) 你好")
            shows("Swift → Web · \(instance) 你好", in: page)
        }
        let first = pane("A")
        perform("event", on: "A")
        shows("事件 1", in: first)
        let second = pane("B")
        shows("事件 0", in: second)
        tap(second.buttons["网页调原生"])
        shows("native.echo 回显一致", in: second)
        perform("rebuild", on: "B")
        shows("就绪 · B", in: second)
        perform("echo", on: "B")
        shows("Swift → Web · B 你好", in: second)
        shows("事件 0", in: second)
        let original = pane("A")
        shows("事件 1", in: original)
        perform("echo", on: "A")
        result("A", contains: "A 你好 → A 你好")
        shows("事件 1", in: original)
    }
}

final class DemoUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor func testRunUIKitSwiftUIAndIndependentPanes() throws {
        let demo = DemoApp("first")
        for label in ["UIKit", "SwiftUI"] {
            if label == "SwiftUI" { demo.open("first", using: label) }
            demo.shows("就绪 · \(label)")
            demo.perform("echo", on: label)
            demo.result(label, contains: "\(label) 你好 → \(label) 你好")
            demo.tap(demo.web.buttons["网页调原生"])
            demo.shows("Web → Swift · \(label) 你好 → \(label) 你好")
            demo.back()
        }
        demo.open("pair", using: "SwiftUI")
        demo.verifyPanes()
    }

    @MainActor func testUIKitIndependentPanesKeepFirstSession() {
        DemoApp("pair").verifyPanes()
    }

    @MainActor func testEditedMessagesTimelineAndGuidePreserveSession() throws {
        let demo = DemoApp("first")
        let app = demo.app
        for label in ["UIKit", "SwiftUI"] {
            if label == "SwiftUI" { demo.open("first", using: label) }
            demo.shows("就绪 · \(label)")
            let native = app.textFields["input.\(label)"]
            let outgoing = try demo.edit(native, initial: "\(label) 你好", typing: "17")
            demo.perform("echo", on: label)
            demo.result(label, contains: "\(outgoing) → \(outgoing)")
            demo.shows("Swift → Web · \(outgoing)")
            let field = demo.web.textFields["网页输入"]
            let incoming = try demo.edit(field, initial: "\(label) 你好", typing: "42")
            XCTAssertNotEqual(outgoing, incoming)
            demo.tap(demo.web.buttons["网页调原生"])
            demo.shows("Web → Swift · \(incoming) → \(incoming)")
            demo.result(label, contains: "\(incoming) → \(incoming)")
            demo.tap(app.buttons["timeline.\(label)"])
            let prior = app.staticTexts["history.\(label).0"]
            XCTAssertTrue(prior.waitForExistence(timeout: 5))
            XCTAssertTrue(prior.label.contains("\(outgoing) → \(outgoing)"))
            demo.tap(app.navigationBars.buttons["scene.guide"])
            demo.shows("Echo.swift", in: app)
            demo.back()
            XCTAssertTrue(native.waitForExistence(timeout: 8))
            XCTAssertEqual(native.value as? String, outgoing)
            XCTAssertEqual(field.value as? String, incoming)
            demo.result(label, contains: "\(incoming) → \(incoming)")
            demo.back()
        }
    }

    @MainActor func testSubscriptionsCancelDeadlineAndNextCall() {
        let demo = DemoApp("events", using: "SwiftUI")
        demo.shows("就绪 · SwiftUI")
        let web = demo.web
        demo.tap(web.buttons["订阅事件"])
        demo.perform("event", on: "SwiftUI")
        demo.shows("事件 1")
        demo.result("SwiftUI", contains: "app.notice 已投递")
        let first = demo.app.staticTexts["result.SwiftUI"].label
        demo.tap(web.buttons["解除监听"])
        demo.perform("event", on: "SwiftUI")
        demo.result("SwiftUI", contains: "app.notice 已投递", replacing: first)
        demo.shows("事件 1")
        demo.tap(web.buttons["长调用"])
        demo.shows("等待长调用")
        demo.tap(web.buttons["取消调用"])
        demo.shows("cancelled")
        demo.tap(web.buttons["长调用"])
        demo.shows("timedOut", timeout: 16)
        demo.tap(web.buttons["未知方法"])
        demo.shows("methodNotFound")
        demo.tap(web.buttons["网页调原生"])
        demo.shows("native.echo 回显一致")
        demo.shows("事件 1")
    }

    @MainActor func testForegroundRestoresInteractiveRecipeAndTabs() {
        let demo = DemoApp("first", using: "SwiftUI")
        let app = demo.app
        demo.shows("就绪 · SwiftUI")
        let echo = app.buttons["action.echo.SwiftUI"]
        let foregroundFrame = echo.frame
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        XCTAssertTrue(echo.wait(for: \.frame, toEqual: foregroundFrame, timeout: 8))
        XCTAssertTrue(echo.isHittable)
        demo.tap(echo)
        demo.result("SwiftUI", contains: "SwiftUI 你好 → SwiftUI 你好")
        demo.shows("Swift → Web · SwiftUI 你好")
        demo.back()
        demo.open("first", using: "UIKit")
        demo.shows("就绪 · UIKit")
        demo.tap(demo.web.buttons["网页调原生"])
        demo.shows("Web → Swift · UIKit 你好 → UIKit 你好")
    }

    @MainActor func testShopPolicyDialogAndReloadAfterDisconnect() {
        let demo = DemoApp("host")
        let web = demo.web
        demo.shows("目录 → 收银 · SDK object")
        demo.verifyInventory("UIKit")
        for step in 0...1 {
            if step == 1 { demo.perform("disconnect", on: "UIKit") }
            demo.tap(web.links["业务链接"])
            demo.tap(web.buttons["检查宿主"])
            demo.shows("link-\(step * 2 + 1) · 策略 1 · 对话框 0")
            demo.tap(web.buttons["网页对话框"])
            demo.tap(demo.app.alerts.buttons["关闭"])
            demo.shows("弹窗-\(step * 2 + 2) · 策略 0 · 对话框 1")
        }
        demo.verifyDisconnectedDocument("UIKit")
        demo.tap(web.links["业务链接"])
        demo.tap(web.buttons["检查宿主"])
        demo.shows("2-link-1 · 策略 1 · 对话框 0")
    }

    @MainActor func testSwiftUIShopKeepsHostAfterInventoryAndDisconnect() {
        let demo = DemoApp("host", using: "SwiftUI")
        demo.shows("目录 → 收银 · SDK object")
        demo.verifyInventory("SwiftUI")
        demo.perform("disconnect", on: "SwiftUI")
        demo.tap(demo.web.links["业务链接"])
        demo.tap(demo.web.buttons["检查宿主"])
        demo.shows("link-1 · 策略 1 · 对话框 0")
        demo.verifyDisconnectedDocument("SwiftUI")
    }

    @MainActor func testInventoryChangesValidationAndRemoval() {
        let demo = DemoApp("inventory", using: "SwiftUI")
        demo.shows("就绪 · SwiftUI")
        demo.verifyInventory("SwiftUI")
    }

    @MainActor func testRecoveryRejectsOldGenerationAndResumesHistory() {
        let demo = DemoApp("recovery")
        demo.shows("就绪 · UIKit")
        demo.perform("hold", on: "UIKit")
        demo.result("UIKit", contains: "native.held 等待")
        let prior = demo.app.staticTexts["result.UIKit"].label
        demo.perform("hold", on: "UIKit")
        demo.result("UIKit", contains: "native.held 等待", replacing: prior)
        demo.perform("denied", on: "UIKit")
        demo.result("UIKit", contains: "主文档来源被拒 · forbiddenOrigin")
        demo.shows("来源检查时原生业务进入 0 次")
        demo.shows("业务调用未发送 · notReady")
        demo.perform("reload", on: "UIKit")
        demo.shows("就绪 · UIKit")
        demo.perform("echo", on: "UIKit")
        demo.result("UIKit", contains: "UIKit 你好 → UIKit 你好")
        demo.perform("release", on: "UIKit")
        demo.shows("Swift → Web · UIKit 你好")
        demo.tap(demo.app.buttons["timeline.UIKit"])
        let stale = NSPredicate(format: "label CONTAINS '旧代结果'")
        XCTAssertFalse(demo.app.staticTexts.matching(stale).firstMatch.exists)
        demo.perform("back", on: "UIKit")
        demo.shows("主文档来源被拒 · forbiddenOrigin")
        demo.shows("来源检查时原生业务进入 0 次")
        demo.shows("业务调用未发送 · notReady")
        demo.perform("forward", on: "UIKit")
        demo.shows("就绪 · UIKit")
        demo.tap(demo.web.buttons["网页调原生"])
        demo.shows("native.echo 回显一致")
    }
}
