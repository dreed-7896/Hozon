//
//  AccentIcon.swift
//  Hozon
//
//  The app icon follows the accent: each preset color in Settings has a copy of the icon with
//  the card in that color (AppIcon-Blue and so on in the asset catalog). The default green and
//  custom colors use the main icon. iOS confirms each icon change with a short alert.
//

import UIKit

enum AccentIcon {
    private static let presets: [(color: UIColor, icon: String)] = [
        (.systemBlue, "AppIcon-Blue"),
        (.systemIndigo, "AppIcon-Indigo"),
        (.systemPurple, "AppIcon-Purple"),
        (.systemPink, "AppIcon-Pink"),
        (.systemRed, "AppIcon-Red"),
        (.systemOrange, "AppIcon-Orange"),
        (.systemYellow, "AppIcon-Yellow"),
        (.systemGreen, "AppIcon-Green"),
        (.systemMint, "AppIcon-Mint"),
        (.systemTeal, "AppIcon-Teal"),
        (.systemCyan, "AppIcon-Cyan")
    ]

    /// The icon for an accent color, or nil for the main icon.
    static func iconName(for color: UIColor) -> String? {
        presets.first { matches($0.color, color) }?.icon
    }

    /// Switches the app icon to the one for `color`, unless it's already showing.
    static func apply(for color: UIColor) {
        let application = UIApplication.shared
        guard application.supportsAlternateIcons else { return }
        let name = iconName(for: color)
        guard application.alternateIconName != name else { return }
        application.setAlternateIconName(name) { error in
            if let error { print("App icon: \(error.localizedDescription)") }
        }
    }

    /// Same color, also after a trip through the settings storage (which may keep it as plain
    /// light or dark values): compared by its light and dark values.
    private static func matches(_ preset: UIColor, _ color: UIColor) -> Bool {
        if preset == color { return true }
        return [UIUserInterfaceStyle.light, .dark].contains { style in
            let traits = UITraitCollection(userInterfaceStyle: style)
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            guard preset.resolvedColor(with: traits).getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
                  color.resolvedColor(with: traits).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            else { return false }
            let tolerance: CGFloat = 1.5 / 255
            return abs(r1 - r2) < tolerance && abs(g1 - g2) < tolerance && abs(b1 - b2) < tolerance
        }
    }
}
