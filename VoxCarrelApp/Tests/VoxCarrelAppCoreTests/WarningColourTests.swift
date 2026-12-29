import AppKit
import Testing
@testable import VoxCarrelAppCore

@Suite struct WarningColourTests {
    private func brightness(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG asks 4.5 to 1 of small text. White is a sheet, 244 the inspector, 236 a shade below it.
    @Test(arguments: [255.0, 244, 236])
    func smallWarningsCanBeReadOnALightPage(page: Double) {
        let words = WarningColour.light
        let behind = brightness(page / 255, page / 255, page / 255)
        let contrast = (behind + 0.05) / (brightness(words.red, words.green, words.blue) + 0.05)
        #expect(contrast >= 4.5)
    }

    @Test func eachLookHasItsOwnOrange() throws {
        func drawn(_ colour: NSColor, in name: NSAppearance.Name) throws -> [CGFloat] {
            var parts: [CGFloat] = []
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                let shown = colour.usingColorSpace(.sRGB)
                parts = [shown?.redComponent ?? -1, shown?.greenComponent ?? -1, shown?.blueComponent ?? -1]
            }
            return parts
        }
        #expect(try drawn(WarningColour.dynamic, in: .darkAqua) == drawn(.systemOrange, in: .darkAqua))
        #expect(try drawn(WarningColour.dynamic, in: .aqua) != drawn(.systemOrange, in: .aqua))
    }
}
