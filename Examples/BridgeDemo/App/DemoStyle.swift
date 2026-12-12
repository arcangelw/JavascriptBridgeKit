import UIKit

@MainActor enum DemoStyle {
    static let accent = color(0x005550, 0x73E1CD, highLight: 0x003732, highDark: 0xAAFFED)
    static let onAccent = color(0xF4FFFB, 0x0D2723, highLight: 0xFFFFFF, highDark: 0x051A16)
    static let detail = color(0x384E4B, 0xB0C7C4, highLight: 0x15312F, highDark: 0xE9F6F1)
    static let warning = color(0x832B22, 0xFFB8A4, highLight: 0x64160D, highDark: 0xFFDDD1)
    static let placeholder = color(0xE1F0EB, 0x1C3737, highLight: 0xF3FFF9, highDark: 0x0C2321)

    nonisolated private static func color(_ light: Int, _ dark: Int, highLight: Int, highDark: Int) -> UIColor {
        UIColor { @Sendable traits in
            let high = traits.accessibilityContrast == .high
            let value = traits.userInterfaceStyle == .dark ? (high ? highDark : dark) : (high ? highLight : light)
            return UIColor(
                red: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }

    static func sizeSelector(_ selector: UISegmentedControl, width: CGFloat) -> CGFloat {
        let metrics = UIFontMetrics(forTextStyle: .subheadline)
        let font = metrics.scaledFont(
            for: .systemFont(ofSize: 15, weight: .semibold),
            maximumPointSize: max(15, min(27, width / 11)), compatibleWith: selector.traitCollection)
        if selector.titleTextAttributes(for: .normal)?[.font] as? UIFont != font {
            selector.setTitleTextAttributes([.font: font, .foregroundColor: UIColor.label], for: .normal)
            selector.setTitleTextAttributes([.font: font, .foregroundColor: onAccent], for: .selected)
            selector.selectedSegmentTintColor = accent
        }
        return max(44, ceil(font.lineHeight) + 16)
    }
}
