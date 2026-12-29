import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// I1–I9: the inspector column: one book's details to edit, a selection's shared
/// fields, or a few words when nothing is selected.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack { shown }
            // The column says how wide this is, and never what is in it: the window must
            // not grow when a book goes from its page to its form.
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            // From the page to the form and back. Another book is shown at once.
            .animation(reduceMotion ? nil : Motion.fade, value: model.showsBookPage)
    }

    @ViewBuilder private var shown: some View {
        switch model.inspecting {
        case .nothing:
            InspectorEmptyView()
        case .missing(let entry):
            // Plan 9: a book that is on Audible's list of the series and not in the library.
            MissingBookInspector()
                .id(entry.id)
        case .one(let detail, _) where model.showsBookPage:
            BookPageView(detail: detail)
                .id(detail.row.id)
        case .one(let detail, let draft):
            BookInspector(detail: detail, draft: draft)
                // Another book is another form: its own scroll position, and no field
                // left focused. The same book keeps its form while it is typed in.
                .id(detail.row.id)
        case .many(let draft):
            BulkInspectorView(draft: draft)
                .id(draft.books.map(\.id))
        }
    }
}

/// I9: a few words when there is nothing to inspect.
struct InspectorEmptyView: View {
    var body: some View {
        Text("No book selected")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("inspector.empty")
    }
}

/// The sizes the inspector's parts share.
enum InspectorMetrics {
    static let padding: CGFloat = 14
    static let sectionSpacing: CGFloat = 16
    static let fieldSpacing: CGFloat = 10
    static let semicolonHint = "Separate with semicolons"
}

/// I1: one book.
private struct BookInspector: View {
    @Environment(AppModel.self) private var model
    let detail: BookDetail
    let draft: BookDraft

    var body: some View {
        // The genre field is handed the model's commands: it does not read the model.
        let model = model
        let markers = model.appOnlyMarkers
        let reasons = detail.attentionLines

        InspectorPane(offersLookUp: true) {
            if !reasons.isEmpty {
                AttentionBanner(lines: reasons, canAcceptOffer: model.canAcceptMergeOffer) { offer in
                    Task { await model.beginMerge(with: offer.bookId) }
                }
            }

            if model.formHasPage {
                // The book has its page: here a small cover says which book it is.
                HStack(spacing: 12) {
                    CoverWell(row: detail.row, cover: model.draftCover, height: 84)
                        .frame(width: 74)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail.row.book.title)
                            .font(.headline)
                            .lineLimit(2)
                        Button("Change Cover…") { Panels.chooseCover(for: model) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                            .accessibilityIdentifier("inspector.changeCover")
                        if markers.contains(.cover) { AppOnlyMarker() }
                    }
                    Spacer(minLength: 0)
                }
            } else {
            VStack(spacing: 6) {
                CoverWell(row: detail.row, cover: model.draftCover)
                if markers.contains(.cover) {
                    AppOnlyMarker()
                }
                OpenButtons(detail: detail)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            }

            InspectorSection("Details") {
                field("Title", \.title, .title, id: "title")
                field("Subtitle", \.subtitle, .subtitle, id: "subtitle")
                field("Authors", \.authors, .authors, id: "authors", hint: InspectorMetrics.semicolonHint)
                // Merge books plan: for a book whose file had the two in each other's place.
                Button("Swap Title and Author") {
                    model.swapTitleAndAuthor()
                }
                .controlSize(.small)
                .disabled(!model.canSwapTitleAndAuthor)
                .help("Exchange the title and the first author. Nothing is written until you save.")
                .accessibilityIdentifier("inspector.swapTitleAndAuthor")
                if detail.row.hasAudio {
                    field(
                        "Narrators", \.narrators, .narrators, id: "narrators",
                        hint: InspectorMetrics.semicolonHint)
                }
                HStack(alignment: .top, spacing: 8) {
                    field("Series", \.series, .series, id: "series")
                    InspectorField("Number", isAppOnly: markers.contains(.seriesNumber), compactMarker: true) {
                        textField("Number", \.seriesNumber, id: "seriesNumber")
                    }
                    .frame(width: 64)
                }
                // G21, G22: chips, and a box that offers the library's genres as it is typed in.
                InspectorField("Genre", isAppOnly: markers.contains(.genre)) {
                    GenreChipsField(
                        chips: draft.genres.map { GenreChipsField.Chip(name: $0) }, note: draft.genreSourceNote,
                        identifier: "inspector.genres",
                        suggestions: { model.genreSuggestions(for: $0) },
                        add: { model.addDraftGenre($0) },
                        remove: { model.removeDraftGenre($0) },
                        move: { model.moveDraftGenre(from: $0, to: $1) },
                        create: { name, group in
                            Task { await model.createDraftGenre(name, group: group) }
                        })
                }
                field("Tags", \.tags, nil, id: "tags", hint: InspectorMetrics.semicolonHint)
                InspectorField("Rating") {
                    RatingControl(rating: draft.rating)
                }
            }

            InspectorSection("Publishing") {
                HStack(alignment: .top, spacing: 8) {
                    field("Year", \.year, .year, id: "year")
                    field("Language", \.language, .language, id: "language")
                }
                field("Publisher", \.publisher, .publisher, id: "publisher")
                if model.showsEditionKind {
                    EditionControl()
                }
                field("ISBN", \.isbn, .isbn, id: "isbn")
                field("ASIN", \.asin, .asin, id: "asin")
            }

            // The owner's own fields, when the library has any. In the catalogue only.
            if !model.shownCustomFields.isEmpty {
                InspectorSection("Your Fields") {
                    ForEach(model.shownCustomFields) { field in
                        CustomFieldRow(field: field, draft: draft)
                    }
                }
            }

            InspectorSection("Description", isAppOnly: markers.contains(.summary)) {
                TextEditor(text: text(\.summary))
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 5)
                    .frame(height: 120)
                    .background(.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 1)
                    }
                    .accessibilityLabel("Description")
                    .accessibilityIdentifier("inspector.description")
            }

            InspectorSection("Reading") {
                ReadingControls(detail: detail)
            }

            if let highlights = model.inspectedHighlights {
                InspectorSection("Highlights") {
                    // Handed what it shows and what its buttons do.
                    InspectorHighlights(
                        summary: highlights, canShow: model.canShowHighlights, canAdd: model.canAddHighlight,
                        showAll: { model.beginHighlights() }, add: { model.beginHighlights(adding: true) })
                }
            }

            InspectorSection("Files") {
                if let none = detail.noFilesText {
                    // Plan 6, V3: a book that is owned on Audible and has no files here.
                    Text(none)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inspector.noFiles")
                } else {
                    FileListView(detail: detail)
                }
            }
        }
    }

    /// I2: a field's text, read from the draft as it is now and written through the model.
    private func text(_ keyPath: WritableKeyPath<BookDraft, String>) -> Binding<String> {
        let model = model
        let shown = draft
        return Binding(
            get: {
                // The model's draft, not the one this view was made with: what was
                // typed a moment ago is already there.
                if case .one(_, let current) = model.inspecting { return current[keyPath: keyPath] }
                return shown[keyPath: keyPath]
            },
            set: { newValue in
                model.updateDraft { $0[keyPath: keyPath] = newValue }
            })
    }

    private func textField(_ title: String, _ keyPath: WritableKeyPath<BookDraft, String>, id: String) -> some View {
        TextField(text: text(keyPath), prompt: Text("")) {
            Text(title)
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(title)
        .accessibilityIdentifier("inspector.\(id)")
    }

    /// A titled text field; `marked` is the field whose "saved in app only" marker it shows.
    private func field(
        _ title: String, _ keyPath: WritableKeyPath<BookDraft, String>, _ marked: MetadataField?, id: String,
        hint: String? = nil
    ) -> some View {
        InspectorField(title, isAppOnly: marked.map(model.appOnlyMarkers.contains) ?? false, hint: hint) {
            textField(title, keyPath, id: id)
        }
    }
}

// MARK: - Parts

/// One of the owner's own fields on a book: a box to type its value in, or a menu for
/// a field that is yes or no, or one of a list.
private struct CustomFieldRow: View {
    @Environment(AppModel.self) private var model
    let field: CustomField
    let draft: BookDraft

    private var current: BookDraft {
        if case .one(_, let now) = model.inspecting { return now }
        return draft
    }

    private var text: Binding<String> {
        let model = model
        let field = field
        return Binding(
            get: { self.current.customText(for: field) },
            set: { typed in model.updateDraft { $0.setCustomText(typed, for: field) } })
    }

    private var choices: [String]? {
        switch field.kind {
        case .yesNo: [CustomFieldText.yes, CustomFieldText.no]
        case .choice where !field.options.isEmpty: field.options
        default: nil
        }
    }

    var body: some View {
        InspectorField(field.name, hint: current.customProblem(for: field) ?? field.kind.flatMap(CustomFieldText.hint)) {
            if let choices {
                Picker(field.name, selection: text) {
                    Text("—").tag("")
                    ForEach(choices, id: \.self) { Text($0).tag($0) }
                    // A value that is no longer on the list is still the book's.
                    if !text.wrappedValue.isEmpty, !choices.contains(text.wrappedValue) {
                        Text(text.wrappedValue).tag(text.wrappedValue)
                    }
                }
                .labelsHidden()
                .accessibilityLabel(field.name)
                .accessibilityIdentifier("inspector.field.\(field.key)")
            } else {
                TextField(text: text, prompt: Text(""), axis: field.kind == .longText ? .vertical : .horizontal) {
                    Text(field.name)
                }
                .lineLimit(field.kind == .longText ? 3...8 : 1...1)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(field.name)
                .accessibilityIdentifier("inspector.field.\(field.key)")
            }
        }
    }
}

/// What both inspectors are laid out in: their sections one under another, as wide as
/// the column less the same padding on both sides, scrolling over Revert and Save.
struct InspectorPane<Content: View>: View {
    /// V1: whether Look Up… stands beside Revert: for one book, not for several.
    var offersLookUp = false
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                content
            }
            .padding(InspectorMetrics.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Above everything, and not scrolled away: it stays in sight while it is true.
        .safeAreaInset(edge: .top, spacing: 0) {
            InspectorEditedLabel()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            InspectorActions(offersLookUp: offersLookUp)
        }
    }
}

/// The colour of everything that says "there are edits not yet saved".
enum EditedMark {
    static let tint = Color.warning
}

/// A pencil and a few words across the top of the inspector while there are edits not
/// yet saved; nothing when there are none.
private struct InspectorEditedLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = model.inspectorEditedText {
            Label(text, systemImage: "pencil.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(EditedMark.tint)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, InspectorMetrics.padding)
                .padding(.vertical, 6)
                .background(.bar)
                .overlay(alignment: .bottom) {
                    Divider()
                }
                .accessibilityIdentifier("inspector.edited")
        }
    }
}

/// A heading and what belongs under it.
struct InspectorSection<Content: View>: View {
    let title: String
    var isAppOnly = false
    @ViewBuilder var content: Content

    init(_ title: String, isAppOnly: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.isAppOnly = isAppOnly
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.fieldSpacing) {
            Divider()
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if isAppOnly {
                    AppOnlyMarker()
                }
            }
            content
        }
    }
}

/// A small title, the control under it, and a hint under that.
struct InspectorField<Content: View>: View {
    let title: String
    var isAppOnly = false
    /// For a narrow field: the marker's symbol without its words.
    var compactMarker = false
    var hint: String?
    @ViewBuilder var content: Content

    init(
        _ title: String, isAppOnly: Bool = false, compactMarker: Bool = false, hint: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.isAppOnly = isAppOnly
        self.compactMarker = compactMarker
        self.hint = hint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if isAppOnly {
                    AppOnlyMarker(isCompact: compactMarker)
                }
            }
            content
            if let hint {
                // I3
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// I4: marks a field that none of the book's files can hold.
struct AppOnlyMarker: View {
    static let title = "Saved in app only"
    static let explanation = "None of this book's files can hold this field. It is kept in VoxCarrel's library."

    var isCompact = false

    var body: some View {
        Group {
            if isCompact {
                Image(systemName: "internaldrive")
            } else {
                Label(Self.title, systemImage: "internaldrive")
                    .lineLimit(1)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .help(Self.explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.title)
        .accessibilityHint(Self.explanation)
        .accessibilityIdentifier("inspector.appOnly")
    }
}

/// I7: why the book needs attention, and under a reason what can be done about it:
/// merging with the book that has this book's folder.
struct AttentionBanner: View {
    let lines: [AttentionLine]
    let canAcceptOffer: Bool
    let accept: (MergeOffer) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines) { line in
                    Text(line.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inspector.attention.reason")
                    if let offer = line.offer {
                        Button(offer.actionTitle) {
                            accept(offer)
                        }
                        .controlSize(.small)
                        .disabled(!canAcceptOffer)
                        .padding(.vertical, 2)
                        .accessibilityIdentifier("inspector.mergeOffer")
                    }
                }
            }
            .font(.callout)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        // The reasons are read as they were, each a text of the banner; the button is a
        // control of its own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector.attention")
    }
}

/// I1: five stars. A click on a star gives that rating; on the rating's own star, none.
private struct RatingControl: View {
    @Environment(AppModel.self) private var model
    let rating: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    model.updateDraft { $0.clickStar(star) }
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .foregroundStyle(star <= rating ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(star == 1 ? "1 star" : "\(star) stars")
                .accessibilityAddTraits(star <= rating ? .isSelected : [])
                .accessibilityIdentifier("inspector.rating.\(star)")
            }
        }
        .font(.title3)
        .help("Click a star to rate the book. Click the same star again to clear the rating.")
    }
}

/// Plan 7, K9, K10: what kind of edition an audiobook is: chosen by hand here and saved
/// with the book, or as it was worked out. Under the choice, the label the book carries
/// in the list, and how the kind is known.
private struct EditionControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let help = model.inspectorEditionHelp

        InspectorField("Edition", isAppOnly: model.editionKindIsAppOnly) {
            Picker("Edition", selection: kind) {
                ForEach(AppModel.editionKindChoices) { choice in
                    Text(choice.title).tag(choice.kind)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Edition")
            .accessibilityIdentifier("inspector.edition")
            if let label = model.inspectorEditionLabel {
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                    .help(help ?? label)
                    .accessibilityIdentifier("inspector.edition.label")
            }
            if let help {
                Text(help)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inspector.edition.help")
            }
        }
    }

    /// The kind as the draft has it now, changed through the model: nothing is written
    /// until Save.
    private var kind: Binding<EditionKind?> {
        let model = model
        return Binding(
            get: { model.inspectorEditionKind },
            set: { model.setEditionKind($0) })
    }
}

/// The inspected book's highlights: how many, the first three, and the way to them all
/// and to adding one. Both buttons open the sheet.
private struct InspectorHighlights: View {
    let summary: HighlightsSummary
    let canShow: Bool
    let canAdd: Bool
    let showAll: () -> Void
    let add: () -> Void

    var body: some View {
        Text(summary.countText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("inspector.highlights.count")

        ForEach(summary.first) { row in
            HighlightBody(row: row, lineLimit: 4)
                .accessibilityIdentifier("inspector.highlights.row.\(row.id)")
        }

        ForEach(summary.others, id: \.self) { line in
            Text(line)
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("inspector.highlights.others")
        }

        HStack(spacing: 8) {
            if summary.canShowAll {
                Button("Show All…", action: showAll)
                    .disabled(!canShow)
                    .accessibilityIdentifier("inspector.highlights.showAll")
            }
            Button("Add Highlight…", action: add)
                .disabled(!canAdd)
                .accessibilityIdentifier("inspector.highlights.add")
        }
        .controlSize(.small)
    }
}

/// Listen and Read, under the cover: the first things to hand for a book with files.
struct OpenButtons: View {
    @Environment(AppModel.self) private var model
    let detail: BookDetail
    /// On the book's page the first of the two is the one to press.
    var isPage = false

    var body: some View {
        let id = detail.row.id
        // A book that is only on Kindle, with no ID to open it by, has nothing to read.
        if detail.row.hasAudio || detail.row.canRead {
            HStack(spacing: 8) {
                if detail.row.hasAudio {
                    Button {
                        model.listen(id)
                    } label: {
                        Label(detail.row.listenTitle, systemImage: detail.row.listenSymbol)
                    }
                    .modifier(MainButton(isMain: isPage))
                    .help(detail.row.listenHelpText)
                    .accessibilityIdentifier("inspector.listen")
                }
                if detail.row.canRead {
                    Button {
                        model.read(id)
                    } label: {
                        Label(detail.row.readTitle, systemImage: detail.row.readSymbol)
                    }
                    .modifier(MainButton(isMain: isPage && !detail.row.hasAudio))
                    .help(detail.row.readHelpText)
                    .accessibilityIdentifier("inspector.read")
                }
            }
        }
    }
}

/// The one button of a few that is drawn as the one to press.
private struct MainButton: ViewModifier {
    let isMain: Bool

    func body(content: Content) -> some View {
        if isMain { content.buttonStyle(.borderedProminent) } else { content }
    }
}

/// I1: read status, its dates, and the audiobook's length; where the
/// book is owned other than as files, and the switch that says it is on Audible (plan 6, V3).
private struct ReadingControls: View {
    @Environment(AppModel.self) private var model
    let detail: BookDetail

    private func statusPicker(_ status: ReadStatus, _ id: Int64) -> some View {
        Picker(
            "Read status",
            selection: Binding(
                get: { status },
                set: { status in
                    Task { await model.setReadStatus(status, for: [id]) }
                })
        ) {
            ForEach(ReadStatus.allCases, id: \.self) { status in
                Text(status.title).tag(status)
            }
        }
        .labelsHidden()
    }

    var body: some View {
        let book = detail.row.book
        let id = detail.row.id

        // Side by side where all four fit the column; else as a menu. They must not make
        // the column, and the window with it, wider.
        ViewThatFits(in: .horizontal) {
            statusPicker(book.readStatus, id).pickerStyle(.segmented)
            statusPicker(book.readStatus, id).pickerStyle(.menu).fixedSize()
        }
        .accessibilityIdentifier("inspector.readStatus")

        ForEach(book.readDateLines(), id: \.self) { line in
            Text(line)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("inspector.readDates")

        ReadingsEditor()
        TimeSpentOnBook()

        if let summary = detail.audioSummaryText {
            Label(summary, systemImage: "clock")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("inspector.audioSummary")
        }
        // The chapters themselves, closed until they are asked for.
        if !detail.chapters.isEmpty {
            ChapterList(chapters: detail.chapters)
        }

        if let extent = detail.extentText() {
            Label(extent, systemImage: "text.book.closed")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("inspector.extent")
        }

        if let editions = detail.editionsText {
            Label(editions, systemImage: "square.on.square")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inspector.editions")
        }

        // Send to phone plan, PH29.
        if let sent = detail.sentToPhoneText() {
            Label(sent, systemImage: "iphone")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("inspector.sentToPhone")
        }

        if let ownership = model.inspectorOwnershipText {
            Label(ownership, systemImage: detail.row.ownershipSymbol)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inspector.ownership")
        }

        if let hardcover = model.inspectorHardcoverText {
            Label(hardcover, systemImage: "books.vertical")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inspector.hardcover")
        }

        // Applied at once, like the read status: it is not part of what Save saves.
        Toggle(
            "On Audible",
            isOn: Binding(
                get: { model.inspectorIsOnAudible },
                set: { on in
                    Task { await model.setOnAudible(on, for: [id]) }
                })
        )
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(!model.canMarkOnAudible(for: [id]))
        .help("You own this book on Audible. Changes nothing in the book’s files.")
        .accessibilityIdentifier("inspector.onAudible")

        HeldElsewhere(bookId: id)
    }
}

/// Where the book is held other than as files, a line each, and the way to add a place.
private struct HeldElsewhere: View {
    @Environment(AppModel.self) private var model
    let bookId: Int64
    @State private var adding = false

    var body: some View {
        let lines = model.inspectorHeldLines
        VStack(alignment: .leading, spacing: 6) {
            if !lines.isEmpty {
                Text(HeldText.heading)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: line.kind.symbol)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(line.place): \(line.status)")
                            .font(.callout)
                            .foregroundStyle(line.hasEnded ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let dates = line.dates {
                            Text(dates)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("inspector.held.\(line.id)")
                .contextMenu {
                    Button(HeldText.remove) {
                        Task { await model.release(line, ofBook: bookId) }
                    }
                }
            }
            Button(HeldText.add) { adding = true }
                .controlSize(.small)
                .disabled(!model.canMarkOnAudible(for: [bookId]))
                .help(HeldText.help)
                .accessibilityIdentifier("inspector.held.add")
                .popover(isPresented: $adding, arrowEdge: .leading) {
                    HeldForm { copy in
                        adding = false
                        Task { await model.hold(copy, for: [bookId]) }
                    }
                }
        }
    }
}

/// The few questions of holding a book somewhere: where, as what, how, and for a loan until when.
///
/// Given a `book`, it also asks what the book is, for one added by hand with no files.
struct HeldForm: View {
    /// What is typed of a new book; nil when the book is one the library already has.
    var book: Binding<NewHeldBook>?
    /// Another question than the usual, and what is said beside the buttons, when the
    /// place is being asked of a whole list.
    var heading: String?
    var note: String?
    var confirm = HeldText.confirm
    var cancel: (() -> Void)?
    var done: (ExternalCopy) -> Void

    @State private var kind = ExternalKind.kobo
    @State private var name = ""
    @State private var form = ExternalKind.kobo.usualForm
    @State private var holding = ExternalKind.kobo.usualHolding
    @State private var ends = false
    @State private var until = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()

    private var copy: ExternalCopy {
        ExternalCopy(
            kind: kind, form: form, placeName: kind == .other ? name : nil, holding: holding,
            until: holding == .borrowed && ends ? until : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading ?? (book == nil ? HeldText.sheetTitle : HeldText.addBookSheetTitle)).font(.headline)
            Form {
                if let book {
                    TextField(HeldText.bookTitle, text: book.title)
                        .accessibilityIdentifier("held.book.title")
                    TextField(HeldText.bookAuthors, text: book.authors, prompt: Text(HeldText.bookAuthorsHint))
                        .accessibilityIdentifier("held.book.authors")
                    TextField(HeldText.bookSeries, text: book.series)
                        .accessibilityIdentifier("held.book.series")
                    TextField(HeldText.bookSeriesNumber, text: book.seriesNumber)
                        .disabled(book.wrappedValue.series.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("held.book.number")
                }
                Picker(HeldText.place, selection: $kind) {
                    ForEach(ExternalKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("held.place")
                if kind == .other {
                    TextField(HeldText.placeName, text: $name)
                        .accessibilityIdentifier("held.name")
                }
                Picker(HeldText.form, selection: $form) {
                    ForEach([FileRole.audio, .ebook], id: \.self) { Text(HeldText.formTitle($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("held.form")
                Picker(HeldText.holding, selection: $holding) {
                    ForEach(Holding.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("held.holding")
                if holding == .borrowed {
                    Toggle(HeldText.ends, isOn: $ends)
                        .accessibilityIdentifier("held.ends")
                    if ends {
                        DatePicker(HeldText.ends, selection: $until, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityIdentifier("held.until")
                    }
                }
            }
            HStack {
                Text(note ?? (book == nil ? HeldText.help : HeldText.addBookNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let cancel {
                    Button(HeldText.cancel, action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("held.cancel")
                }
                Button(confirm) { done(copy) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        (kind == .other && name.trimmingCharacters(in: .whitespaces).isEmpty)
                            || book?.wrappedValue.canBeAdded == false)
                    .accessibilityIdentifier("held.add")
            }
        }
        .padding(16)
        .frame(width: book == nil && heading == nil ? 320 : 400)
        .onChange(of: kind) { _, new in
            form = new == .kindle ? .ebook : new.usualForm
            holding = new.usualHolding
            ends = new.lends
        }
    }
}

/// I1, I2: Revert and Save, pinned under whatever is being edited; for one book, Look
/// Up… too (V1).
struct InspectorActions: View {
    private static let lookUpTitle = "Look Up…"

    @Environment(AppModel.self) private var model
    var offersLookUp = false

    var body: some View {
        // Look Up… in words where the column is wide enough for all three; in a narrow
        // column, as a magnifying glass, so that none of them is cut short.
        ViewThatFits(in: .horizontal) {
            bar(lookUpInWords: true)
            bar(lookUpInWords: false)
        }
        .padding(.horizontal, InspectorMetrics.padding)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func bar(lookUpInWords: Bool) -> some View {
        HStack(spacing: 8) {
            if offersLookUp {
                Button {
                    model.beginLookup()
                } label: {
                    if lookUpInWords {
                        Text(Self.lookUpTitle)
                    } else {
                        Label(Self.lookUpTitle, systemImage: "magnifyingglass")
                            .labelStyle(.iconOnly)
                    }
                }
                .fixedSize()
                .disabled(!model.canLookUp)
                .help(model.lookUpHelp)
                .accessibilityLabel(Self.lookUpTitle)
                .accessibilityIdentifier("inspector.lookup")
            }

            if model.formHasPage {
                Spacer(minLength: 8)
                Button("Cancel") { model.cancelEditingBook() }
                    .fixedSize()
                    .help("Go back to the book without saving")
                    .accessibilityIdentifier("inspector.cancel")
            } else {
                Button("Revert") {
                    model.discardChanges()
                }
                .fixedSize()
                .disabled(!model.hasUnsavedChanges)
                .help("Put back the values as they were last saved")
                .accessibilityIdentifier("inspector.revert")

                Spacer(minLength: 8)
            }

            // ⌘S belongs to File ▸ Save, which works when the inspector is hidden too.
            Button("Save") {
                Task { await model.save() }
            }
            .buttonStyle(.borderedProminent)
            // The one thing left to do while the inspector says "not saved".
            .tint(model.inspectorEditedText == nil ? nil : EditedMark.tint)
            .fixedSize()
            .disabled(!model.canSave)
            .accessibilityIdentifier("inspector.save")
        }
    }
}

/// The chapters of an audiobook: a line that opens to list each with where it starts.
private struct ChapterList: View {
    let chapters: [ChapterLine]
    @State private var isOpen = false

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(chapters) { chapter in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(chapter.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(chapter.title)
                        Spacer(minLength: 4)
                        Text(chapter.startText)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("inspector.chapter.\(chapter.id)")
                }
            }
            .padding(.top, 4)
        } label: {
            Text("Chapters")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("inspector.chapters")
    }
}
