import Foundation
import VoxCarrelCore

/// What the inspector's page says of a book. What is not known is not there: the page
/// has no empty lines.
public struct BookPage: Equatable, Sendable {
    public struct Fact: Equatable, Identifiable, Sendable {
        public var name: String
        public var value: String
        public var id: String { name }
    }

    public var title: String
    public var subtitle: String?
    public var authors: [String]
    /// "Read by Ann Lee and Bo Marsh"
    public var readBy: String?
    public var seriesName: String?
    /// "Tidewater Chronicles, book 1"
    public var seriesText: String?
    /// As plain text, with its paragraphs: many files hold it as HTML.
    public var description: String?
    public var genres: [String]
    public var facts: [Fact]

    public init(_ detail: BookDetail) {
        let book = detail.row.book
        func known(_ text: String?) -> String? {
            let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        title = known(book.title) ?? "Untitled"
        subtitle = known(book.subtitle)
        authors = book.authors.compactMap(known)
        let readers = book.narrators.compactMap(known)
        readBy = readers.isEmpty ? nil : "Read by " + readers.formatted(.list(type: .and).locale(Locale(identifier: "en")))
        seriesName = known(book.series)
        seriesText = seriesName.map { name in known(book.seriesNumber).map { "\(name), book \($0)" } ?? name }
        description = known(book.summary.map(LookupText.plainText(fromHTML:)))
        genres = book.genres.compactMap(known)

        var facts: [Fact] = []
        func fact(_ name: String, _ value: String?) {
            if let value = known(value) { facts.append(Fact(name: name, value: value)) }
        }
        fact("Length", detail.audioSummaryText)
        fact("Pages", detail.extentText())
        fact("Published", [book.year.map(String.init), known(book.publisher)].compactMap { $0 }.joined(separator: ", "))
        fact("Tags", book.tags.compactMap(known).joined(separator: ", "))
        self.facts = facts
    }
}

extension BookDetail {
    /// Whether something is said of one of the files beyond its name: the page then opens
    /// their list, which is where it is said and mended.
    public var filesNeedALook: Bool {
        files.contains {
            $0.missingText != nil || $0.file.writeProblem != nil || $0.lengthProblemText != nil
                || !$0.checkFindingTexts.isEmpty || $0.filledWithSilenceText != nil
        }
    }
}

extension AppModel {
    static let opensReadyToEditKey = "opensBooksReadyToEdit"

    /// Whether the inspector shows the one inspected book as a page, not as the form.
    /// Edits not yet saved are always shown in the form they are saved from.
    public var showsBookPage: Bool {
        guard case .one(let detail, let draft) = inspecting else { return false }
        return !opensBooksReadyToEdit && !draft.isDirty && editingBook != detail.row.id
    }

    /// Whether there is a page for the form to go back to.
    public var formHasPage: Bool {
        if case .one = inspecting { !opensBooksReadyToEdit } else { false }
    }

    /// From the page to the form.
    public func beginEditingBook() {
        guard case .one(let detail, _) = inspecting else { return }
        editingBook = detail.row.id
    }

    /// Back to the page; what was typed and not saved is let go.
    public func cancelEditingBook() {
        editingBook = nil
        if hasUnsavedChanges { discardChanges() }
    }

    /// Whether what the page changes at once (the stars) can be changed now.
    public var canEditFromPage: Bool { filesCanChange && busyLabel == nil }

    /// A click on a star of the page: saved at once, as one change Undo takes back.
    public func rateInspectedBook(_ star: Int) async {
        guard filesCanChange, case .one(let detail, let current) = inspecting, !current.isDirty else { return }
        var draft = BookDraft(book: detail.row.book)
        draft.clickStar(star)
        guard draft.isDirty, let edit = draft.makeEdit(), let worker = await begin("Saving…") else { return }
        _ = await write([edit], with: worker)
        await finish()
    }

    /// The author's books, as the sidebar lists them. Nothing when it has no such author.
    public func showBooks(byAuthor name: String) {
        let target = SidebarItem.browse(.authors, name)
        guard sidebarSelection != target, sidebar.contains(target) else { return }
        searchText = ""
        sidebarSelection = target
    }
}
