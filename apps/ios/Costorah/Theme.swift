import SwiftUI
import UIKit

/// The web app's light and dark palettes (`crates/costorah-cloud/src/web/app.css`).
enum Theme {
    /// The page behind everything.
    static let ink = adaptive(light: 0xEEEEE7, dark: 0x0F1110)
    static let panel = adaptive(light: 0xFAFCFC, dark: 0x181B1A)
    static let line = adaptive(light: 0xE2E2DA, dark: 0x2C312F)
    static let paper = adaptive(light: 0x121414, dark: 0xEDEDE6)
    static let quiet = adaptive(light: 0x6B6C66, dark: 0xA5A8A0)
    static let deny = adaptive(light: 0xD23F2A, dark: 0xFF6B5B)
    static let limeSoft = adaptive(light: 0xE4F2C0, dark: 0x2B3714)
    static let orange = Color(uiColor: UIColor(hex: 0xEC8A2C))

    /// The main button, and the colour of links and the selected tab.
    static let go = adaptive(light: 0x121414, dark: 0xC1EB5A)
    static let onGo = adaptive(light: 0xFAFCFC, dark: 0x121414)

    /// Banners carry white text in both modes.
    static let banner = adaptive(light: 0x121414, dark: 0x2C312F)
    static let bannerError = Color(uiColor: UIColor(hex: 0xC2331F))

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
