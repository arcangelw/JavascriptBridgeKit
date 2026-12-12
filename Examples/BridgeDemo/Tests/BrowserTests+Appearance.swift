import UIKit
import XCTest

@testable import BridgeDemo

extension BrowserTests {
    func testDemoColorsResolveDuringBackgroundRendering() async {
        let colors = [DemoStyle.accent, DemoStyle.onAccent, DemoStyle.detail, DemoStyle.warning, DemoStyle.placeholder]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: style), UITraitCollection(accessibilityContrast: contrast),
                ])
                let foreground = colors.map { $0.resolvedColor(with: traits) }
                let background = await Task.detached {
                    colors.map { $0.resolvedColor(with: traits) }
                }.value
                XCTAssertEqual(foreground, background)
                let surface = UIColor.secondarySystemBackground.resolvedColor(with: traits)
                for ink in [DemoStyle.accent, DemoStyle.detail, DemoStyle.warning] {
                    let resolved = ink.resolvedColor(with: traits)
                    XCTAssertGreaterThanOrEqual(ratio(resolved, surface), 4.5)
                }
                let accent = DemoStyle.accent.resolvedColor(with: traits)
                let onAccent = DemoStyle.onAccent.resolvedColor(with: traits)
                XCTAssertGreaterThanOrEqual(ratio(onAccent, accent), 4.5)
            }
        }
    }

    private func ratio(_ text: UIColor, _ surface: UIColor) -> Double {
        func luminance(_ color: UIColor) -> Double {
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 0
            let converted = color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            XCTAssertTrue(converted, "颜色不能转换为 RGB")
            XCTAssertEqual(alpha, 1)
            func linear(_ component: Double) -> Double {
                component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        let first = luminance(text)
        let second = luminance(surface)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}
