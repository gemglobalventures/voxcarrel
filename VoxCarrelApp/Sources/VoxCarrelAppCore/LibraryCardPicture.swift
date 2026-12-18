import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A library card drawn as a picture: cream paper, typewriter lettering, a red rule and
/// stamp, a strip of covers, a box of totals and a small chart.
///
/// It is drawn with Core Graphics at a fixed size and always in the same colours, so the
/// picture is the same on any screen and in any appearance, and no part of it is fetched:
/// the covers are what it is given.
public enum LibraryCardPicture {
    /// The picture's size in pixels.
    public static let size = (width: 1600, height: 900)

    /// A book's cover as the card needs it: the picture if the book has one, else the
    /// words of the cover that is made for it.
    public struct Cover {
        public var image: CGImage?
        public var title: String
        public var authors: [String]

        public init(image: CGImage?, title: String = "", authors: [String] = []) {
            self.image = image
            self.title = title
            self.authors = authors
        }
    }

    // MARK: The look

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static func colour(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(
            colorSpace: space,
            components: [
                CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
            ])!
    }
    private static let paper = colour(0xF3EAD7)
    private static let paperEdge = colour(0xE8DCC3)
    private static let ink = colour(0x2B2A26)
    private static let red = colour(0xB8443A)
    private static let grey = colour(0x6B6456)
    private static let white = colour(0xFFFFFF)

    /// The card is laid out in the units of a picture 1520 wide (as the owner's mockups
    /// are) and scaled to the pixels.
    private static let unit = CGFloat(size.width) / 1520
    private static let left: CGFloat = 64
    private static let right: CGFloat = 1456
    /// The list ends here, before the box and the chart.
    private static let listEnd: CGFloat = 1010
    private static let sideLeft: CGFloat = 1056

    private static func font(_ points: CGFloat) -> CTFont {
        let font = CTFontCreateWithName("AmericanTypewriter" as CFString, points, nil)
        return CTFontCopyFamilyName(font) as String == "American Typewriter"
            ? font : CTFontCreateWithName("Courier" as CFString, points, nil)
    }

    private static func line(_ words: String, _ points: CGFloat, _ colour: CGColor, kern: CGFloat = 0) -> CTLine {
        // A line break or a tab in a title is drawn as a space.
        let text = String(words.map { $0.isNewline || $0 == "\t" ? " " : $0 })
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font(points), kCTForegroundColorAttributeName: colour, kCTKernAttributeName: kern,
        ]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!)
    }

    private static func width(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The text cut with an ellipsis to fit `limit`; never wrapped.
    private static func fitted(_ text: String, _ points: CGFloat, _ colour: CGColor, within limit: CGFloat) -> CTLine {
        let whole = line(text, points, colour)
        guard width(whole) > limit else { return whole }
        let ellipsis = line("…", points, colour)
        return CTLineCreateTruncatedLine(whole, Double(max(limit, 0)), .end, ellipsis) ?? whole
    }

    // MARK: Drawing

    /// The card as a picture; nil only if the drawing could not be made.
    public static func image(_ content: LibraryCardContent, covers: [Int64: Cover]) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldSmoothFonts(false)
        context.interpolationQuality = .high
        // From the top left, in the units of the mockups.
        context.translateBy(x: 0, y: CGFloat(size.height))
        context.scaleBy(x: unit, y: -unit)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let canvas = CGSize(width: 1520, height: CGFloat(size.height) / unit)
        drawPaper(context, canvas)
        drawTitle(context, content.title)
        drawCovers(context, content.coverBookIds, covers)
        drawRows(context, content)

        var below: CGFloat = 133
        if !content.box.isEmpty { below = drawBox(context, content.box, top: below) + 28 }
        drawBars(context, content.bars, top: below)
        if let stamp = content.stamp, !stamp.isEmpty { drawStamp(context, stamp, canvas) }
        return context.makeImage()
    }

    /// The card as PNG data, in pixels exactly `size`.
    public static func png(_ content: LibraryCardContent, covers: [Int64: Cover]) -> Data? {
        guard let picture = image(content, covers: covers) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, picture, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func text(_ context: CGContext, _ line: CTLine, x: CGFloat, baseline: CGFloat) {
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
    }

    private static func drawPaper(_ context: CGContext, _ canvas: CGSize) {
        context.setFillColor(paper)
        context.fill(CGRect(origin: .zero, size: canvas))
        // A little darker toward the edges, as a card is.
        if let gradient = CGGradient(colorsSpace: space, colors: [paper, paperEdge] as CFArray, locations: [0.55, 1]) {
            context.drawRadialGradient(
                gradient, startCenter: CGPoint(x: canvas.width / 2, y: canvas.height / 2), startRadius: 0,
                endCenter: CGPoint(x: canvas.width / 2, y: canvas.height / 2), endRadius: canvas.width * 0.62,
                options: [.drawsAfterEndLocation])
        }
    }

    private static func drawTitle(_ context: CGContext, _ title: String) {
        let name = line("VoxCarrel", 24, grey)
        let nameWidth = width(name)
        text(context, name, x: right - nameWidth, baseline: 86)
        text(context, fitted(title, 44, ink, within: right - left - nameWidth - 40), x: left, baseline: 84)
        context.setFillColor(red)
        context.fill(CGRect(x: left, y: 104, width: right - left, height: 3))
    }

    // MARK: Covers

    private static let tilts: [CGFloat] = [-3, 2, -1, 3, -2]
    private static let frameSize = CGSize(width: 150, height: 228)

    private static func drawCovers(_ context: CGContext, _ ids: [Int64], _ covers: [Int64: Cover]) {
        for (n, id) in ids.prefix(LibraryCardContent.coverCount).enumerated() {
            let frame = CGRect(x: 70 + CGFloat(n) * 143, y: 139, width: frameSize.width, height: frameSize.height)
            context.saveGState()
            context.translateBy(x: frame.midX, y: frame.midY)
            context.rotate(by: tilts[n] * .pi / 180)
            let box = CGRect(x: -frame.width / 2, y: -frame.height / 2, width: frame.width, height: frame.height)

            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 4), blur: 9, color: colour(0x000000, alpha: 0.28))
            context.setFillColor(white)
            context.fill(box)
            context.restoreGState()

            let inner = box.insetBy(dx: 7, dy: 7)
            context.saveGState()
            context.clip(to: inner)
            drawCover(context, covers[id], in: inner, seed: id)
            context.restoreGState()
            context.restoreGState()
        }
    }

    /// The cover, filling the space and cropped to it; the made cover when there is no picture.
    private static func drawCover(_ context: CGContext, _ cover: Cover?, in box: CGRect, seed: Int64) {
        var picture = cover?.image
        if picture == nil, let cover, !cover.title.isEmpty {
            let wording = PlaceholderCover.wording(title: cover.title, authors: cover.authors)
            if let made = MadeCover.image(wording: wording, hue: PlaceholderCover.hue(for: cover.title)),
                let source = CGImageSourceCreateWithData(made.data as CFData, nil)
            {
                picture = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
        }
        guard let picture else {
            // Nothing to say on it: a tint of its own, as a made cover has.
            let hue = Double(abs(seed % 97)) / 97
            let top = MadeCover.rgb(hue: hue, saturation: 0.38, brightness: 0.70)
            let bottom = MadeCover.rgb(hue: hue, saturation: 0.50, brightness: 0.48)
            let colours = [
                CGColor(colorSpace: space, components: [top.r, top.g, top.b, 1])!,
                CGColor(colorSpace: space, components: [bottom.r, bottom.g, bottom.b, 1])!,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: colours, locations: [0, 1]) {
                context.drawLinearGradient(
                    gradient, start: CGPoint(x: 0, y: box.minY), end: CGPoint(x: 0, y: box.maxY), options: [])
            }
            return
        }
        let scale = max(box.width / CGFloat(picture.width), box.height / CGFloat(picture.height))
        let drawn = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        context.saveGState()
        // Pictures are upright in a context that counts from the bottom.
        context.translateBy(x: box.midX, y: box.midY)
        context.scaleBy(x: 1, y: -1)
        context.draw(picture, in: CGRect(x: -drawn.width / 2, y: -drawn.height / 2, width: drawn.width, height: drawn.height))
        context.restoreGState()
    }

    // MARK: The list

    private static let rowStep: CGFloat = 37
    private static let rowSize: CGFloat = 26
    private static let starSpacing: CGFloat = 21

    private static func drawRows(_ context: CGContext, _ content: LibraryCardContent) {
        let rows = content.rows
        var baseline: CGFloat = 421
        if !rows.isEmpty {
            let leftWidth = rows.map { width(line($0.left, rowSize, red)) }.max() ?? 0
            let middleX = left + leftWidth + 28
            let hasRight = rows.contains { !$0.right.isEmpty }
            let starsWidth = rows.contains { $0.stars > 0 } ? 5 * starSpacing : 0
            let rightNatural = rows.map { width(line($0.right, rowSize, grey)) }.max() ?? 0
            let rightWidth = hasRight ? min(rightNatural, 200) : 0
            let gap: CGFloat = 24
            let middleLimit = listEnd - middleX - (hasRight ? rightWidth + gap : 0) - (starsWidth > 0 ? starsWidth + gap : 0)
            let middleNatural = rows.map { width(line($0.middle, rowSize, ink)) }.max() ?? 0
            let middleWidth = min(middleNatural, middleLimit)
            let rightX = middleX + middleWidth + gap
            let starsX = rightX + (hasRight ? rightWidth + gap : 0)

            for row in rows {
                text(context, fitted(row.left, rowSize, red, within: leftWidth), x: left, baseline: baseline)
                text(context, fitted(row.middle, rowSize, ink, within: middleWidth), x: middleX, baseline: baseline)
                if hasRight, !row.right.isEmpty {
                    text(context, fitted(row.right, rowSize, grey, within: rightWidth), x: rightX, baseline: baseline)
                }
                if row.stars > 0 { drawStars(context, min(row.stars, 5), x: starsX, centre: baseline - 8) }
                baseline += rowStep
            }
        }
        if let more = content.more {
            text(context, fitted(more, 22, grey, within: listEnd - left), x: left, baseline: baseline + 4)
        }
    }

    private static func drawStars(_ context: CGContext, _ count: Int, x: CGFloat, centre: CGFloat) {
        context.setFillColor(ink)
        let outer: CGFloat = 9.5, inner: CGFloat = 4
        for n in 0..<count {
            let cx = x + CGFloat(n) * starSpacing + outer
            let path = CGMutablePath()
            for point in 0..<10 {
                let radius = point % 2 == 0 ? outer : inner
                let angle = -CGFloat.pi / 2 + CGFloat(point) * .pi / 5
                let p = CGPoint(x: cx + radius * cos(angle), y: centre + radius * sin(angle))
                point == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            path.closeSubpath()
            context.addPath(path)
            context.fillPath()
        }
    }

    // MARK: The box and the chart

    private static let boxPitch: CGFloat = 43
    private static let boxPadding: CGFloat = 20
    private static let boxTextRight: CGFloat = 1344

    /// Draws the box of totals from `top` and returns where it ends.
    private static func drawBox(_ context: CGContext, _ lines: [LibraryCardContent.BoxLine], top: CGFloat) -> CGFloat {
        let height = CGFloat(lines.count) * boxPitch + 2 * boxPadding
        let frame = CGRect(x: sideLeft, y: top, width: right - sideLeft, height: height)
        context.setStrokeColor(ink)
        context.setLineWidth(3)
        context.stroke(frame.insetBy(dx: 1.5, dy: 1.5))
        let textLeft = sideLeft + 28
        for (n, entry) in lines.enumerated() {
            let baseline = top + boxPadding + CGFloat(n) * boxPitch + 30
            let label = line(entry.label, rowSize, ink)
            let value = line(entry.value, rowSize, ink)
            text(context, label, x: textLeft, baseline: baseline)
            text(context, value, x: boxTextRight - width(value), baseline: baseline)
            // Dots between them, in a line of their own spacing.
            let dot = line(".", rowSize, ink)
            let dotWidth = width(dot)
            var x = textLeft + width(label) + 10
            let end = boxTextRight - width(value) - 10
            while x + dotWidth <= end {
                text(context, dot, x: x, baseline: baseline)
                x += dotWidth
            }
        }
        return top + height
    }

    private static func drawBars(_ context: CGContext, _ bars: [LibraryCardContent.Bar], top: CGFloat) {
        guard !bars.isEmpty else { return }
        let narrow = bars.count > 8
        let barWidth: CGFloat = narrow ? 19 : 40
        let pitch: CGFloat = narrow ? 28.4 : 52
        let tallest: CGFloat = 80
        let base = top + tallest
        let largest = max(bars.map(\.value).max() ?? 0, 1)
        for (n, bar) in bars.enumerated() {
            // Drawing text changes the colour that fills.
            context.setFillColor(ink)
            let x = sideLeft + CGFloat(n) * pitch
            let height = bar.value > 0 ? max(tallest * CGFloat(bar.value) / CGFloat(largest), 4) : 2
            context.fill(CGRect(x: x, y: base - height, width: barWidth, height: height))
            let label = line(bar.label, narrow ? 17 : 18, grey, kern: narrow ? 0 : 0.5)
            text(context, label, x: x + (barWidth - width(label)) / 2, baseline: base + 24)
        }
    }

    // MARK: The stamp

    private static func drawStamp(_ context: CGContext, _ stamp: String, _ canvas: CGSize) {
        let words = line(stamp, 30, red, kern: 2)
        let wordsWidth = width(words)
        let box = CGSize(width: wordsWidth + 56, height: 68)
        context.saveGState()
        context.translateBy(x: right - box.width / 2 - 8, y: canvas.height - 70)
        context.rotate(by: -8 * .pi / 180)
        context.setAlpha(0.8)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setStrokeColor(red)
        context.setLineWidth(3.5)
        context.stroke(CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height))
        text(context, words, x: -wordsWidth / 2 + 1, baseline: 10)
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
