import AppKit
import SwiftUI

enum LyricsFontFamily {
    private static var available = Set(NSFontManager.shared.availableFontFamilies)

    static func installedFamilies() -> [String] {
        available = Set(NSFontManager.shared.availableFontFamilies)
        return Array(available.filter { !$0.hasPrefix(".") })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func font(_ family: String, size: CGFloat, weight: Font.Weight) -> Font {
        let family = family.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !family.isEmpty, available.contains(family) else {
            return .system(size: size, weight: weight)
        }
        return .custom(family, size: size).weight(weight)
    }

    static func nativeFont(_ family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let family = family.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !family.isEmpty, available.contains(family) else {
            return .systemFont(ofSize: size, weight: weight)
        }
        return NSFont(name: family, size: size)
            ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: weight == .bold ? 9 : 5, size: size)
            ?? .systemFont(ofSize: size, weight: weight)
    }

    static func displayName(_ family: String) -> String {
        NSFontManager.shared.localizedName(forFamily: family, face: nil)
    }
}
