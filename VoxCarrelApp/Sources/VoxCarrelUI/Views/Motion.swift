import AppKit
import SwiftUI
import VoxCarrelAppCore

/// The app's movements, all in one place, so that they are of one kind: short, and
/// settling without a bounce. None of them holds up a click.
enum Motion {
    /// Something answers the pointer.
    static let lift = Animation.easeOut(duration: 0.15)
    /// Books go to new places.
    static let glide = Animation.snappy(duration: 0.28, extraBounce: 0)
    /// A picture that has been read takes the place of its empty box.
    static let fade = Animation.easeOut(duration: 0.18)
    /// A book comes to stand on the import's shelf.
    static let land = Animation.snappy(duration: 0.32, extraBounce: 0.08)
}

/// What the grid's cells share while something in the grid moves.
@MainActor @Observable
final class GridMotion {
    /// The books of a series coming out of the stack that was opened.
    struct Opening {
        /// Where the stack was clicked, in the window.
        var from: CGPoint
        /// 0 while they are all still in the stack, 1 when each is in its place.
        var progress: Double
    }

    var opening: Opening?
    /// The books an import has just brought in: light passes over their covers once.
    var landed: Set<Int64> = []

    /// A cover does not rise for a pointer that the grid is only scrolled under.
    @ObservationIgnored var isScrolling = false
    /// A stack was opened here, and its books have not come yet.
    @ObservationIgnored var openedAt: CGPoint?
    /// The covers on screen, so that one is not faded in a second time.
    @ObservationIgnored private var run = 0

    /// Call at the click that opens a stack.
    func noteOpening() {
        guard let event = NSApp.currentEvent, let content = event.window?.contentView else { return }
        let point = content.convert(event.locationInWindow, from: nil)
        openedAt = CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
    }

    /// Call when the items are others: the books come out if a stack was opened for them.
    func itemsChanged(reduceMotion: Bool) {
        guard let from = openedAt else { return }
        openedAt = nil
        guard !reduceMotion else { return }
        run += 1
        let mine = run
        opening = Opening(from: from, progress: 0)
        Task { @MainActor in
            withAnimation(Motion.glide) {
                opening?.progress = 1
            } completion: {
                if self.run == mine { self.opening = nil }
            }
        }
    }

    func point(out ids: Set<Int64>) {
        landed = ids
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if landed == ids { landed = [] }
        }
    }
}

extension View {
    /// A cell of the grid while a series comes out of its stack.
    func comingOutOfStack(_ opening: GridMotion.Opening?) -> some View {
        visualEffect { [from = opening?.from ?? .zero, progress = opening?.progress ?? 1] content, proxy in
            let frame = progress < 1 ? proxy.frame(in: .global) : .zero
            return content
                .scaleEffect(0.7 + 0.3 * progress)
                .offset(
                    x: progress < 1 ? (from.x - frame.midX) * (1 - progress) : 0,
                    y: progress < 1 ? (from.y - frame.midY) * (1 - progress) : 0)
                .opacity(min(1, 0.25 + progress))
        }
    }

    /// Tells when the pointer rests on the view, but not while the grid scrolls under it.
    func liftsUnderPointer(_ isLifted: Binding<Bool>, in motion: GridMotion) -> some View {
        onContinuousHover { phase in
            switch phase {
            case .active: if !isLifted.wrappedValue, !motion.isScrolling { isLifted.wrappedValue = true }
            case .ended: if isLifted.wrappedValue { isLifted.wrappedValue = false }
            }
        }
    }
}

/// The edge of a book's spine down the left of an upright cover: a line of light, then
/// the fold's shadow.
struct SpineEdge: View {
    var body: some View {
        GeometryReader { box in
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.22), location: 0),
                    .init(color: .white.opacity(0.05), location: 0.3),
                    .init(color: .black.opacity(0.22), location: 0.62),
                    .init(color: .white.opacity(0.10), location: 0.78),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: max(4, box.size.width * 0.055))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Light that passes over a cover once.
struct PassingLight: View {
    @State private var hasPassed = false

    var body: some View {
        GeometryReader { box in
            LinearGradient(colors: [.clear, .white.opacity(0.32), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: box.size.width * 0.7, height: box.size.height * 1.5)
                .rotationEffect(.degrees(18))
                .offset(x: hasPassed ? box.size.width * 1.4 : -box.size.width * 1.2, y: -box.size.height * 0.25)
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // After the import's sheet has gone.
        .onAppear { withAnimation(.easeInOut(duration: 0.7).delay(0.35)) { hasPassed = true } }
    }
}

/// An import as it runs: the books done with come to stand on a shelf, over how far it is.
struct ImportShowView: View {
    let show: ImportShow
    let label: String
    /// What is drawn: the import may be far quicker than can be seen.
    @State private var shown: ImportShow?
    @State private var lastDrawn = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let coverHeight: CGFloat = 88
    private static let coverWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach((shown ?? show).shelf) { standing in
                        cover(standing.book)
                            .frame(width: Self.coverWidth, height: Self.coverHeight, alignment: .bottom)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .offset(y: -46).combined(with: .opacity), removal: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Self.coverHeight + 40, alignment: .bottomLeading)
                Rectangle()
                    .fill(Color(red: 0.81, green: 0.62, blue: 0.36))
                    .frame(height: 5)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            }
            .clipped()
            .accessibilityHidden(true)
            ProgressView(value: show.fraction)
                .animation(reduceMotion ? nil : Motion.fade, value: show.fraction)
                .accessibilityIdentifier("progress.bar")
            Text(label)
                .monospacedDigit()
                .accessibilityIdentifier("progress.label")
        }
        .onChange(of: show.done) {
            let now = Date()
            guard shown == nil || show.done == show.total || now.timeIntervalSince(lastDrawn) > 0.14 else { return }
            lastDrawn = now
            withAnimation(reduceMotion ? nil : Motion.land) { shown = show }
        }
    }

    @ViewBuilder private func cover(_ book: ImportShow.Book) -> some View {
        Group {
            if let data = book.cover {
                DataCover(data: data, maxSide: Self.coverHeight, cornerRadius: 2)
            } else {
                CoverPlaceholder(
                    initials: book.initials, hue: book.hue, side: Self.coverHeight, cornerRadius: 2,
                    wording: book.wording)
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
    }
}
