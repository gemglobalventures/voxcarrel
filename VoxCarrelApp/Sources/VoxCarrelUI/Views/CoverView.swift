import SwiftUI
import VoxCarrelAppCore

/// A book's cover, fitted (never cropped) into the space it is given; for a book with no
/// cover, a tinted upright box with the title's initials.
struct CoverView: View {
    let row: BookRow
    /// The longest side the cover is ever shown at here, in points. The cover is shrunk
    /// to this, so that a list of small covers does not hold large images.
    let maxSide: CGFloat
    var cornerRadius: CGFloat = 4
    /// Plan 6, V2: in the grid and the list the cover of a book that has no files here
    /// is drawn dimmed, so that it is told from the books that are on this Mac; that of
    /// a book the library does not have, fainter still (`BookRow.dimmedCoverOpacity`).
    var dimsWithoutFiles = false
    /// Drawn as a book that stands on the page, with a spine and a shadow, rather than
    /// as a flat picture; and as one that is raised a little from it.
    var isObject = false
    var isLifted = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// The outcome of the last read: the request it was for, and the image if there was one.
    @State private var loaded: (request: CoverThumbnails.Request, image: CGImage?)?

    private var request: CoverThumbnails.Request? {
        row.coverURL.map {
            CoverThumbnails.Request(
                url: $0, modified: row.coverModified, maxPixel: Int((maxSide * displayScale).rounded(.up)))
        }
    }

    var body: some View {
        let request = request
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let request {
                if let image = image(for: request) {
                    Image(decorative: image, scale: displayScale)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        // An audiobook's square cover has no spine.
                        .overlay { if isObject, image.height > image.width { SpineEdge() } }
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                        .transition(.opacity)
                } else if loaded?.request == request {
                    // The file is there and is not a picture.
                    CoverPlaceholder(row: row, side: maxSide, cornerRadius: cornerRadius)
                } else {
                    // Being read: a quiet box, so that scrolling does not flash initials.
                    shape.fill(.quaternary)
                        .aspectRatio(CoverPlaceholder.aspectRatio, contentMode: .fit)
                }
            } else {
                CoverPlaceholder(row: row, side: maxSide, cornerRadius: cornerRadius)
            }
        }
        .background {
            if isObject {
                shape.fill(.black)
                    .shadow(
                        color: .black.opacity(isLifted ? 0.42 : 0.30), radius: isLifted ? 9 : 3, y: isLifted ? 7 : 2)
            }
        }
        .opacity(dimsWithoutFiles ? row.dimmedCoverOpacity : 1)
        .task(id: request) {
            guard let request else { return }
            // One that was in memory is on screen already.
            let isNew = CoverThumbnails.shared.cached(request) == nil
            let image = await CoverThumbnails.shared.image(for: request)
            guard !Task.isCancelled else { return }
            withAnimation(isNew && !reduceMotion ? Motion.fade : nil) { loaded = (request, image) }
        }
    }

    /// What was read for this request, or what is in memory from an earlier time it was shown.
    private func image(for request: CoverThumbnails.Request) -> CGImage? {
        if let loaded, loaded.request == request { return loaded.image }
        return CoverThumbnails.shared.cached(request)
    }
}

/// G1: what stands in for a cover: a cover made for the book, its title and author set
/// on a tint of the title's own; where there is no room for words, the title's initials.
struct CoverPlaceholder: View {
    /// Width to height, as a paperback.
    static let aspectRatio: CGFloat = 2.0 / 3.0

    let initials: String
    /// The tint, from 0 up to 1.
    let hue: Double
    /// The longest side it is shown at, which sizes the letters.
    let side: CGFloat
    var cornerRadius: CGFloat = 4
    /// The title and author the made cover says; nil for the initials alone.
    var wording: PlaceholderCover.Wording?

    init(
        initials: String, hue: Double, side: CGFloat, cornerRadius: CGFloat = 4,
        wording: PlaceholderCover.Wording? = nil
    ) {
        self.initials = initials
        self.hue = hue
        self.side = side
        self.cornerRadius = cornerRadius
        self.wording = wording
    }

    init(row: BookRow, side: CGFloat, cornerRadius: CGFloat = 4) {
        self.init(
            initials: row.coverInitials, hue: row.placeholderHue, side: side, cornerRadius: cornerRadius,
            wording: row.madeCoverWording)
    }

    /// The words to set out, when there are any and there is room for them.
    private var words: PlaceholderCover.Wording? {
        guard let wording, !wording.title.isEmpty, side >= PlaceholderCover.wordsFromSide else { return nil }
        return wording
    }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.38, brightness: 0.70),
                        Color(hue: hue, saturation: 0.50, brightness: 0.48),
                    ],
                    startPoint: .top, endPoint: .bottom)
            )
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .overlay {
                if let words {
                    // The made cover: the title above a rule, the author below it.
                    VStack(spacing: side * 0.035) {
                        Spacer(minLength: 0)
                        Text(words.title)
                            .font(.system(size: side * 0.085, weight: .semibold, design: .serif))
                            .multilineTextAlignment(.center)
                            .lineLimit(6)
                            .minimumScaleFactor(0.55)
                        Rectangle()
                            .fill(.white.opacity(0.55))
                            .frame(width: side * 0.16, height: 1)
                        if !words.author.isEmpty {
                            Text(words.author)
                                .font(.system(size: side * 0.058, weight: .regular, design: .serif))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.6)
                                .opacity(0.9)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, side * 0.055)
                    .padding(.vertical, side * 0.07)
                } else if side >= 60 {
                    // Too small to read in a list's thumbnail.
                    Text(initials)
                        .font(.system(size: side * 0.2, weight: .semibold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .padding(side * 0.06)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A cover that is not a file of the library: one chosen and not yet saved, or one found
/// in a file that is about to be imported. Shrunk from its data off the main thread, and
/// kept in memory, by `CoverThumbnails`.
struct DataCover: View, Equatable {
    let data: Data
    /// The longest side it is shown at, in points.
    let maxSide: CGFloat
    let cornerRadius: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (key: CoverThumbnails.DataRequest, image: CGImage?)?

    nonisolated static func == (a: DataCover, b: DataCover) -> Bool {
        a.maxSide == b.maxSide && a.cornerRadius == b.cornerRadius && a.data == b.data
    }

    var body: some View {
        let request = CoverThumbnails.DataRequest(data: data, maxPixel: Int((maxSide * displayScale).rounded(.up)))
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let image = loaded?.key == request ? loaded?.image : CoverThumbnails.shared.cached(request) {
                Image(decorative: image, scale: displayScale)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
            } else {
                shape.fill(.quaternary)
                    .aspectRatio(CoverPlaceholder.aspectRatio, contentMode: .fit)
            }
        }
        .task(id: request) {
            let image = await CoverThumbnails.shared.image(for: request)
            if !Task.isCancelled { loaded = (request, image) }
        }
    }
}
