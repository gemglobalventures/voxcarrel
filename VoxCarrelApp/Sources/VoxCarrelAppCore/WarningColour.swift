import AppKit
import SwiftUI

/// The orange of a warning's words in the light look. The system's own orange is about 2 to 1
/// against a light page, which small text cannot be read by; in the dark look it is used as it is.
enum WarningColour {
    static let light = (red: 168.0 / 255, green: 76.0 / 255, blue: 0.0)

    static let dynamic = NSColor(name: nil) { appearance in
        guard appearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua else { return .systemOrange }
        return NSColor(srgbRed: light.red, green: light.green, blue: light.blue, alpha: 1)
    }
}

extension ShapeStyle where Self == Color {
    /// The orange of everything that warns (`WarningColour`). Stars keep the plain orange.
    public static var warning: Color { Color(nsColor: WarningColour.dynamic) }
}
