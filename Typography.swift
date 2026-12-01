import SwiftUI
import AppKit
import CoreText

/// JuiceBar's typeface: Inter (bundled, SIL Open Font License), falling back to the system font.
enum Typography {
    static let family = "Inter"

    /// Registers the bundled Inter for this process if the system doesn't already have it.
    static func register() {
        guard NSFont(name: "Inter", size: 12) == nil,
              let url = Bundle.main.url(forResource: "Inter", withExtension: "ttf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    static var available: Bool { NSFont(name: "Inter", size: 12) != nil }
}

extension Font {
    /// Use instead of `.system(size:weight:design:)`; monospaced text stays in SF Mono.
    static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        guard design == .default, Typography.available else { return .system(size: size, weight: weight, design: design) }
        return .custom(Typography.family, size: size).weight(weight)
    }
}
