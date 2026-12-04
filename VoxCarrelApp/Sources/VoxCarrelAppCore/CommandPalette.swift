import Foundation
import Observation
import VoxCarrelCore

/// Every sentence of the command palette.
public enum PaletteText {
    public static let commandTitle = "Command Palette…"
    public static let prompt = "Type a command, a place or a book"
    public static let nothing = "Nothing matches."
    public static let command = "Command"
    public static let place = "Go to"
    public static let book = "Book"
}

/// One thing the palette can do.
public struct PaletteItem: Equatable, Identifiable, Sendable {
    public enum Kind: Int, Sendable { case command, place, book }

    /// What choosing it does.
    public enum Action: Equatable, Sendable {
        case open, listen, read, reveal, quickLook, passport, lookUp, merge, remove
        case mark(ReadStatus)
        case addAudibleBook, addHeldBook, importHighlights, checkLibrary, checkFiles
        case place(SidebarItem)
        case book(Int64)
    }

    public var id: String
    public var kind: Kind
    public var title: String
    /// What kind of thing it is, or who wrote it: "Go to · Series", "Ann Author".
    public var subtitle: String
    public var action: Action
}

/// The words of a search, made plain: no case, no accents.
enum PaletteMatch {
    static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
    }

    /// How well `item` answers the words typed: nil when a word is in neither its title
    /// nor its subtitle; lower is better.
    static func score(_ item: PaletteItem, words: [String], whole: String) -> Int? {
        let title = plain(item.title)
        let all = title + " " + plain(item.subtitle)
        guard words.allSatisfy({ all.contains($0) }) else { return nil }
        if title.hasPrefix(whole) { return 0 }
        let starts = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.allSatisfy({ word in starts.contains { $0.hasPrefix(word) } }) { return 1 }
        return words.allSatisfy({ title.contains($0) }) ? 2 : 3
    }
}

/// The command palette while it is up: what was typed, what answers it, and which line is marked.
@MainActor
@Observable
public final class PaletteSession {
    /// How many lines are shown at most.
    static let limit = 40

    @ObservationIgnored private let items: [PaletteItem]

    public var query = "" {
        didSet { if query != oldValue { marked = 0 } }
    }
    /// The line Return would choose, counted from the top.
    public private(set) var marked = 0

    init(items: [PaletteItem]) {
        self.items = items
    }

    /// What answers the words typed: commands first, then places, then books, the best of
    /// each first. With nothing typed, the commands and the fixed places.
    public var results: [PaletteItem] {
        let whole = PaletteMatch.plain(query.trimmingCharacters(in: .whitespaces))
        let words = whole.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return Array(items.filter { $0.kind != .book }.prefix(Self.limit)) }
        let scored = items.enumerated().compactMap { index, item in
            PaletteMatch.score(item, words: words, whole: whole).map { (item, $0, index) }
        }
        return scored.sorted { ($0.1, $0.0.kind.rawValue, $0.2) < ($1.1, $1.0.kind.rawValue, $1.2) }
            .prefix(Self.limit).map(\.0)
    }

    public var markedItem: PaletteItem? {
        let shown = results
        return shown.indices.contains(marked) ? shown[marked] : nil
    }

    /// Moves the mark down (1) or up (-1), stopping at either end.
    public func move(_ step: Int) {
        marked = max(0, min(results.count - 1, marked + step))
    }

    public func mark(_ item: PaletteItem) {
        if let index = results.firstIndex(of: item) { marked = index }
    }
}

extension AppModel {
    /// Whether the palette can be opened now: a library is open, nothing is running, no
    /// question is waiting, and no sheet is up.
    public var canShowPalette: Bool {
        isLibraryOpen && busyLabel == nil && storedPrompt == nil && windowSheet(progressDue: false) == nil
    }

    /// Opens the palette over everything that can be done, gone to or found now.
    public func beginPalette() async {
        guard canShowPalette, let worker else { return }
        let books = (try? await worker.paletteBooks()) ?? []
        guard canShowPalette else { return }
        palette = PaletteSession(items: paletteCommands() + palettePlaces() + books)
    }

    public func closePalette() {
        palette = nil
    }

    /// Chooses a line: the palette goes away, and the thing is done as its menu item would do it.
    public func choose(_ item: PaletteItem) async {
        closePalette()
        let books = selection
        switch item.action {
        case .open: openOne(of: books)
        case .listen: listenOne(of: books)
        case .read: readOne(of: books)
        case .reveal: reveal(books)
        case .quickLook: await toggleQuickLook(for: books)
        case .passport: await beginPassport(for: books)
        case .lookUp: beginLookup()
        case .merge: await beginMergeBooks(for: books)
        case .remove: requestRemove(books)
        case .mark(let status): await setReadStatus(status, for: books)
        case .addAudibleBook: beginAddAudibleBook()
        case .addHeldBook: beginAddHeldBook()
        case .importHighlights: beginHighlightsImport()
        case .checkLibrary: await checkLibraryNow()
        case .checkFiles: await checkFiles()
        case .place(let place):
            searchText = ""
            sidebarSelection = place
        case .book(let id):
            guard !hasUnsavedChanges else { return }
            await show(book: id, elseIn: .allBooks)
        }
    }

    /// The commands that apply now, as the menus would offer them.
    func paletteCommands() -> [PaletteItem] {
        let books = selection
        let applies = commands(for: books)
        var found: [(String, PaletteItem.Action, Bool)] = [
            ("Open", .open, applies.open),
            (listenTitle(for: books), .listen, applies.listen),
            (readTitle(for: books), .read, applies.read),
            ("Reveal in Finder", .reveal, applies.reveal),
            (QuickLookText.commandTitle, .quickLook, canQuickLook(books)),
            (PassportText.commandTitle, .passport, books.count == 1 && books.allSatisfy { $0 > 0 }),
            ("Look Up…", .lookUp, canLookUp),
        ]
        found += ReadStatus.allCases.map { ("Mark as \($0.title)", .mark($0), applies.mark) }
        found += [
            ("Merge Books…", .merge, canMergeBooks(books)),
            ("Remove…", .remove, applies.remove),
            ("Add Audible Book…", .addAudibleBook, canAddAudibleBook),
            (HeldText.addBookMenuTitle, .addHeldBook, canAddHeldBook),
            ("Import Highlights…", .importHighlights, canImportHighlights),
            (AppModel.checkNowTitle, .checkLibrary, canCheckLibraryNow),
            (FileCheckText.menuTitle, .checkFiles, canCheckFiles),
        ]
        return found.filter(\.2).enumerated().map { index, command in
            PaletteItem(id: "command.\(index)", kind: .command, title: command.0, subtitle: PaletteText.command, action: command.1)
        }
    }

    /// Everywhere the sidebar goes.
    func palettePlaces() -> [PaletteItem] {
        var places: [(SidebarItem, String)] = [(.allBooks, ""), (.upNext, "")]
        places += SidebarItem.fixed.dropFirst().map { ($0, "") }
        places += sidebar.shelves.compactMap { shelf in shelf.id.map { (.shelf($0), "Shelf") } }
        places += sidebar.collections.compactMap { collection in collection.id.map { (.collection($0), "Collection") } }
        places += sidebar.tidy.map { (.tidy($0.check), "Tidy") }
        for (field, word) in [(BrowseField.authors, "Author"), (.series, "Series"), (.narrators, "Narrator"), (.genre, "Genre")] {
            places += (sidebar.browse[field] ?? []).map { (.browse(field, $0), word) }
        }
        return places.enumerated().map { index, place in
            PaletteItem(
                id: "place.\(index)", kind: .place, title: title(of: place.0),
                subtitle: place.1.isEmpty ? PaletteText.place : "\(PaletteText.place) · \(place.1)", action: .place(place.0))
        }
    }
}
