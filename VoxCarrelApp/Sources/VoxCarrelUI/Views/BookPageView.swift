import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// One book, as the inspector shows it before it is edited: its cover, what it is, and
/// what is made of it. Editing is one click away.
struct BookPageView: View {
    /// The tallest the cover is shown, in points.
    private static let coverHeight: CGFloat = 280

    @Environment(AppModel.self) private var model
    let detail: BookDetail
    /// Made with the view and not in its body, which is asked again at every step of work that
    /// is under way: the description is read from HTML for it.
    private let page: BookPage
    @State private var descriptionIsOpen = false
    @State private var filesAreShown = false

    init(detail: BookDetail) {
        self.detail = detail
        page = BookPage(detail)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                let reasons = detail.attentionLines
                if !reasons.isEmpty {
                    AttentionBanner(lines: reasons, canAcceptOffer: model.canAcceptMergeOffer) { offer in
                        Task { await model.beginMerge(with: offer.bookId) }
                    }
                }
                CoverWell(row: detail.row, cover: model.draftCover, height: Self.coverHeight, isObject: true)
                heading(page)
                OpenButtons(detail: detail, isPage: true)
                RatingStars(rating: detail.row.book.rating) { star in
                    Task { await model.rateInspectedBook(star) }
                }
                .disabled(!model.canEditFromPage)
                description(page)
                    .padding(.top, 2)
                facts(page)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bar }
        .accessibilityIdentifier("bookPage")
    }

    private func heading(_ page: BookPage) -> some View {
        VStack(spacing: 4) {
            Text(page.title)
                .font(.system(.title, design: .serif, weight: .semibold))
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("bookPage.title")
            if let subtitle = page.subtitle {
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bookPage.subtitle")
            }
            // One under another: a name is never cut short, and each leads to its own books.
            ForEach(page.authors.prefix(4), id: \.self) { author in
                Button(author) { model.showBooks(byAuthor: author) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .help("Show the books by \(author)")
                    .accessibilityIdentifier("bookPage.author")
            }
            if let series = page.seriesText, let name = page.seriesName {
                Button(series) { model.openSeries(name) }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("Show the series")
                    .accessibilityIdentifier("bookPage.series")
            }
            if let readBy = page.readBy {
                Text(readBy)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bookPage.readBy")
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func description(_ page: BookPage) -> some View {
        if let text = page.description {
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .lineSpacing(3)
                    .lineLimit(descriptionIsOpen ? nil : 7)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("bookPage.description")
                if text.count > 260 {
                    Button(descriptionIsOpen ? "Less" : "More") { descriptionIsOpen.toggle() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .accessibilityIdentifier("bookPage.more")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 8) {
                Text("No description yet.")
                    .foregroundStyle(.secondary)
                Button("Look Up…") { model.beginLookup() }
                    .disabled(!model.canLookUp)
                    .help(model.lookUpHelp)
                    .accessibilityIdentifier("bookPage.lookup")
            }
            .padding(.vertical, 6)
        }
    }

    private func facts(_ page: BookPage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                if !page.genres.isEmpty {
                    line("Genre") { Text(page.genres.joined(separator: ", ")) }
                }
                ForEach(page.facts) { fact in
                    line(fact.name) { Text(fact.value).textSelection(.enabled) }
                }
                ForEach(Array(detail.row.book.readDateLines().enumerated()), id: \.offset) { index, text in
                    line(index == 0 ? "Reading" : "") { Text(text) }
                }
                if let highlights = model.inspectedHighlights, !highlights.first.isEmpty || !highlights.others.isEmpty {
                    line("Highlights") {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(highlights.countText)
                            Button("Show") { model.beginHighlights() }
                                .buttonStyle(.plain)
                                .foregroundStyle(.tint)
                                .disabled(!model.canShowHighlights)
                                .accessibilityIdentifier("bookPage.highlights")
                        }
                    }
                }
                if let editions = detail.editionsText {
                    line("Editions") { Text(editions) }
                }
            }
            .font(.callout)
            if let none = detail.noFilesText {
                Text(none).font(.callout).foregroundStyle(.secondary)
            } else {
                // The list is below the line that opens it, not in it: a group that holds its
                // content is what VoiceOver finds under the pointer in place of every button there.
                DisclosureGroup(isExpanded: $filesAreShown) {
                    EmptyView()
                } label: {
                    Text(detail.files.count == 1 ? "1 file" : "\(detail.files.count) files")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("bookPage.files")
                // Opened when there is something to say of a file; never closed by a mend, whose
                // last words would go with it.
                .onChange(of: detail.filesNeedALook, initial: true) { _, needed in
                    if needed { filesAreShown = true }
                }
                .onChange(of: detail.row.id) { filesAreShown = detail.filesNeedALook }
                if filesAreShown { FileListView(detail: detail) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ name: String, @ViewBuilder _ value: () -> some View) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            value().fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The status, changed at once, and the way to the form.
    private var bar: some View {
        let id = detail.row.id
        return HStack {
            Picker(
                "Read status",
                selection: Binding(
                    get: { detail.row.book.readStatus },
                    set: { status in Task { await model.setReadStatus(status, for: [id]) } })
            ) {
                ForEach(ReadStatus.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("bookPage.readStatus")
            Spacer(minLength: 8)
            Button("Edit") { model.beginEditingBook() }
                .keyboardShortcut("e", modifiers: .command)
                .help("Edit this book’s details (⌘E)")
                .accessibilityIdentifier("bookPage.edit")
        }
        .padding(.horizontal, InspectorMetrics.padding)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Five stars that fill up to the pointer, and are given by a click.
private struct RatingStars: View {
    let rating: Int
    let rate: (Int) -> Void
    @State private var pointedAt: Int?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                let isFilled = star <= (pointedAt ?? rating)
                Button { rate(star) } label: {
                    Image(systemName: isFilled ? "star.fill" : "star")
                        .foregroundStyle(isFilled ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                        .opacity(pointedAt == nil ? 1 : 0.75)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace.offUp))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isOver in
                    guard isEnabled else { return }
                    if isOver { pointedAt = star } else if pointedAt == star { pointedAt = nil }
                }
                .accessibilityLabel(star == 1 ? "1 star" : "\(star) stars")
                .accessibilityAddTraits(star <= rating ? .isSelected : [])
                .accessibilityIdentifier("bookPage.rating.\(star)")
            }
        }
        .font(.title3)
        .animation(reduceMotion ? nil : Motion.lift, value: rating)
        .help("Click a star to rate the book. Click the same star again to clear the rating.")
    }
}
