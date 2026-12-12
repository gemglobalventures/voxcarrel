import Foundation
import VoxCarrelCore

// Books owned on Audible (plan 6, Tasks 3 and 4). R7, R8; N1–N8.
//
// Marking a book changes only the catalogue: no file is opened, moved or written, and it
// is not an operation Undo reverses. Taking the mark away again is the way back. Adding
// an Audible book writes its stored cover and nothing else, and is not undone either:
// removing the book is the way back.

extension AppModel {
    // MARK: R8 Marking

    /// R8: marks these books as owned on Audible, or takes the mark away. Applied at
    /// once, with no Save, and unsaved edits are kept (as for read status).
    ///
    /// Marking gives each book that is not on Audible yet an Audible copy, as an
    /// audiobook, in the store of the settings, with the book's ASIN when it has one. A
    /// book that is marked already is left exactly as it is.
    ///
    /// Unmarking a book that has no files would leave an empty entry: it stays marked,
    /// and `alert` names it and says to remove it instead.
    public func setOnAudible(_ on: Bool, for ids: Set<Int64>) async {
        // SV7: a book the library does not have is added, not marked.
        guard !holdsMissing(ids) else { return }
        let ids = ordered(ids)
        guard !ids.isEmpty else { return }
        let store = audibleStore
        var refused: [Int64] = []
        await perform("Updating…") { worker in
            refused = try await worker.setOnAudible(on, for: ids, store: store)
        }
        guard !refused.isEmpty else { return }
        if refused.count == 1 {
            let title = rows.first { $0.id == refused[0] }?.book.title.trimmedOrNil
            let book = title.map { "“\($0)”" } ?? "This book"
            alert = "\(book) has no files, so it would vanish from the library. Remove it instead."
        } else {
            alert = "\(refused.count) books have no files, so they would vanish from the library. "
                + "Remove them instead."
        }
    }

    /// R8: whether the selected books can be marked or unmarked now: a library is open,
    /// there is a selection, and nothing is running.
    public var canMarkOnAudible: Bool {
        canMarkOnAudible(for: selection)
    }

    /// The same for these books: for a context menu.
    public func canMarkOnAudible(for ids: Set<Int64>) -> Bool {
        // SV7
        isLibraryOpen && busyLabel == nil && !ids.isEmpty && !holdsMissing(ids) && layoutPreview == nil
    }

    /// R8: what the menu item says: "Unmark as on Audible" when every selected book is
    /// on Audible already, "Mark as on Audible" otherwise.
    public var markOnAudibleTitle: String {
        markOnAudibleTitle(for: selection)
    }

    /// The same for these books: for a context menu.
    public func markOnAudibleTitle(for ids: Set<Int64>) -> String {
        areAllOnAudible(ids) ? "Unmark as on Audible" : "Mark as on Audible"
    }

    /// R8: does what `markOnAudibleTitle` says, for the selection.
    public func toggleOnAudible() async {
        await toggleOnAudible(for: selection)
    }

    /// The same for these books: for a context menu.
    public func toggleOnAudible(for ids: Set<Int64>) async {
        await setOnAudible(!areAllOnAudible(ids), for: ids)
    }

    /// True when there are books and every one of them is shown and on Audible.
    private func areAllOnAudible(_ ids: Set<Int64>) -> Bool {
        let chosen = rows.filter { ids.contains($0.id) }
        return !ids.isEmpty && chosen.count == ids.count && chosen.allSatisfy(\.isOnAudible)
    }

    // MARK: R7 The inspector

    /// R7: where the one inspected book is owned other than as files:
    /// "On Audible (United Kingdom) · not on this Mac". Nil when it is not on Audible,
    /// and when one book is not what is inspected.
    public var inspectorOwnershipText: String? {
        guard case .one(let detail, _) = inspecting else { return nil }
        return detail.ownershipText
    }

    /// R7: whether the inspector's "On Audible" switch is on: the one inspected book is
    /// marked. Changed with `setOnAudible`.
    public var inspectorIsOnAudible: Bool {
        guard case .one(let detail, _) = inspecting else { return false }
        return detail.row.isOnAudible
    }
}

extension AppModel {
    // MARK: Plan 6, V3–V5 What the screens say

    /// V4: what the Listen menu item says for these books: "Open on Audible" when there
    /// is one book and listening to it opens its page on the Audible website, "Listen"
    /// otherwise.
    public func listenTitle(for ids: Set<Int64>) -> String {
        let one = ids.count == 1 ? rows.first { ids.contains($0.id) } : nil
        return (one?.opensOnAudible ?? false) ? "Open on Audible" : "Listen"
    }

    /// What the Read menu item says for these books: "Open on Kindle" when there is
    /// one book and reading it opens it in Kindle on the web, "Read" otherwise.
    public func readTitle(for ids: Set<Int64>) -> String {
        let one = ids.count == 1 ? rows.first { ids.contains($0.id) } : nil
        return one?.readTitle ?? "Read"
    }

    /// Whether the sidebar shows On Kindle: some book is owned there.
    public var showsOnKindle: Bool {
        sidebar.kindleCount > 0
    }

    /// Whether the sidebar shows Not Downloaded, under On Audible.
    public var showsNotDownloaded: Bool { sidebar.showsNotDownloaded && isInSidebar(.notDownloaded) }

    /// How many books owned on Audible have no audio file here.
    public var notDownloadedCount: Int { sidebar.notDownloadedCount }

    /// What is said above the books of On Audible and of Not Downloaded once some of
    /// them have their audio here: "212 of 340 Audible books have their audio on this
    /// Mac." Nil on any other list, while none has been brought over, and when the
    /// owner has turned Not Downloaded off: what is not here is then not counted.
    public var audibleProgressText: String? {
        guard sidebarSelection == .onAudible || sidebarSelection == .notDownloaded else { return nil }
        guard isInSidebar(.notDownloaded) else { return nil }
        let owned = sidebar.counts[.onAudible] ?? 0
        let here = owned - sidebar.notDownloadedCount
        guard owned > 0, here > 0 else { return nil }
        if here == owned {
            return owned == 1
                ? "Your 1 Audible book has its audio on this Mac."
                : "All \(owned) of your Audible books have their audio on this Mac."
        }
        return "\(here) of \(owned) Audible books have their audio on this Mac."
    }

    /// Whether the sidebar shows Comics: the library has one.
    public var showsComics: Bool {
        sidebar.comicCount > 0
    }

    /// How many books are comics.
    public var comicCount: Int {
        sidebar.comicCount
    }

    /// How many books are owned on Kindle.
    public var onKindleCount: Int {
        sidebar.kindleCount
    }

    /// V5: what the window's progress sheet says: what is being done, or nil when
    /// nothing is. Nil, too, while an Audible book is being added: the add sheet shows
    /// that itself and stays up until the book is in the library, so the progress sheet
    /// must not take its place.
    public var progressSheetLabel: String? {
        addAudibleLookup?.phase == .applying ? nil : busyLabel
    }
}

extension BookDetail {
    /// Plan 6, V3: what the inspector's Files section says of a book that has no files;
    /// nil for a book that has some.
    public var noFilesText: String? {
        row.hasFiles ? nil : "This book has no files on this Mac."
    }

    /// R7: "On Audible (United Kingdom)", with " · not on this Mac" for a book that has
    /// no files. The store is the one the book's Audible copy names; when it names none
    /// (or one this version does not know) no country is given. A Kindle book is "On
    /// Kindle", and a book on both "On Audible (United Kingdom) and Kindle". Nil for a
    /// book that is owned nowhere else.
    public var ownershipText: String? {
        let places = row.ownedKinds.compactMap { kind -> String? in
            guard let copy = row.book.externalCopies.first(where: { $0.kind == kind }) else { return nil }
            guard let store = copy.store.flatMap(AudibleStore.init(rawValue:)) else { return copy.placeTitle }
            return "\(kind.title) (\(store.title))"
        }
        guard !places.isEmpty else { return nil }
        let text = "On " + places.joined(separator: " and ")
        return row.hasFiles ? text : text + " · not on this Mac"
    }
}

extension AppModel {
    // MARK: N1 Beginning to add an Audible book

    /// N1: whether an Audible book can be added now: a library is open, nothing is
    /// running, and no question, sheet or unsaved edit is in the way. No selection is
    /// needed. (Unsaved edits are in the way because the added book becomes the selection.)
    /// A8b: nor while Audible is off as a lookup source (`addAudibleBookDisabledReason`).
    public var canAddAudibleBook: Bool {
        isQuietForLookup && lookupSources.contains(.audible) && review == nil && result == nil
            && libraryCheck == nil && seriesChoice == nil && !hasUnsavedChanges
    }

    /// N1: opens the lookup sheet for adding an Audible book: nothing to search for yet,
    /// and nothing is asked until the user searches. Only Audible is ever asked. Does
    /// nothing unless `canAddAudibleBook`.
    public func beginAddAudibleBook() {
        guard canAddAudibleBook else { return }
        open(LookupSession(target: .newAudibleBook, current: BookMetadata(), hasCover: false, hasAudio: true))
    }

    /// The lookup when it is for adding an Audible book: its sheet belongs to the window.
    public var addAudibleLookup: LookupSession? {
        lookup?.isAddMode == true ? lookup : nil
    }

    // MARK: N3 Adding

    static let addedWithoutCover = "The book was added, but its cover could not be downloaded."

    /// N3: the sheet's Add button. Adds the selected result to the library as a book that
    /// is on Audible and has no files here: with the result's details and cover, and an
    /// Audible copy with the result's ASIN, in the store that ASIN belongs to (A9: the
    /// stores searched each have their own). The sheet
    /// closes, and the book is selected; when it is not among the books shown, the
    /// sidebar moves to On Audible (and a search that still hides it is cleared).
    ///
    /// N4: when the library has the book already, that book is marked as also on Audible
    /// and selected, nothing else about it changes, and `alert` says so.
    ///
    /// A cover that cannot be downloaded does not stop the book being added; `alert`
    /// says it has none. Does nothing unless `lookup.canAdd`. While the book is being
    /// added `lookup.phase` is `.applying`; if the sheet closes meanwhile nothing is
    /// added, the cover's download is cancelled, and nothing is busy from that moment.
    public func addLookupSelection() async {
        guard let session = lookup, session.canAdd, let candidate = session.selected else { return }
        await addAudibleBook(candidate.metadata, coverOf: candidate, store: candidate.audibleStore ?? audibleStore)
    }

    /// N5: adds an Audible book from what is typed in the search boxes, with no result
    /// chosen: that title and author, the Audible ID when a well-formed one is typed
    /// (it is the book's ASIN and its copy's item ID), and no cover. Otherwise as
    /// `addLookupSelection`. Does nothing unless `lookup.canAddByHand`.
    public func addAudibleBookByHand() async {
        guard let session = lookup, session.canAddByHand else { return }
        var metadata = BookMetadata(
            title: session.query.title.trimmed, authors: session.query.author.trimmedOrNil.map { [$0] } ?? [])
        // An Audible ID typed in its box goes with the book when it is a well-formed one.
        metadata.asin = session.typedAudibleID
        await addAudibleBook(metadata, coverOf: nil, store: audibleStore)
    }

    private func addAudibleBook(
        _ metadata: BookMetadata, coverOf candidate: LookupCandidate?, store: AudibleStore
    ) async {
        guard busyLabel == nil, var session = lookup else { return }
        // N7: from here on nothing in the sheet can be changed, and Add does nothing.
        lookupSearch?.cancel()
        session.beginAdding()
        guard session.phase == .applying else { return }
        lookup = session
        let generation = lookupGeneration
        guard let worker = await begin("Adding book…") else {
            closeLookup()
            return
        }

        var cover: CoverImage?
        let hasCover = candidate?.coverURL != nil
        if let candidate, hasCover {
            // The row's picture, when it is the cover itself, has been fetched already.
            if let url = candidate.coverURL, let data = lookupThumbnails[url] {
                cover = Self.coverImage(data)
            } else {
                // N7: fetched in a task of its own, which closing the sheet cancels.
                let fetch = Task { try? await worker.lookupCover(for: candidate) }
                addCoverFetch = fetch
                cover = await fetch.value
                // N7: the sheet closed meanwhile, whatever is open or running now:
                // nothing is added, and closing it has already ended the operation.
                guard lookupGeneration == generation, lookup != nil, addCoverFetch == fetch else { return }
                addCoverFetch = nil
                // The cover could not be had: the smaller picture of it is better than none.
                if cover == nil, let data = cachedLookupThumbnail(for: candidate) { cover = Self.coverImage(data) }
            }
        }

        let asin = metadata.asin?.trimmedOrNil
        let copy = ExternalCopy(kind: .audible, form: .audio, store: store.rawValue, itemId: asin)
        var outcome: ExternalBookOutcome?
        do {
            outcome = try await worker.addExternalBook(metadata: metadata, cover: cover, copy: copy)
        } catch {
            show(error)
        }
        closeLookup()
        await reloadAll()
        if let outcome {
            let wasThere = await showAdded(outcome, with: worker)
            if !wasThere, hasCover, cover == nil { alert = Self.addedWithoutCover }
        }
        busyLabel = nil
    }

    /// An Audible book has been added, or found to be in the library already, and
    /// everything has been read again: the book becomes the selection, and when it was
    /// there already `alert` says so (N4). Returns whether it was there already.
    @discardableResult
    func showAdded(_ outcome: ExternalBookOutcome, with worker: LibraryWorker, place: String = "Audible") async -> Bool {
        let id: Int64
        var said: String?
        switch outcome {
        case .added(let bookId): id = bookId
        case .markedExisting(let bookId): (id, said) = (bookId, "was already in your library. It is now marked as also on \(place).")
        case .alreadyMarked(let bookId): (id, said) = (bookId, "is already in your library and marked as on \(place).")
        }
        // The book becomes the selection, unless that would take the inspector away
        // from unsaved edits.
        if !hasUnsavedChanges {
            await show(book: id, elseIn: place == "Audible" ? .onAudible : .allBooks)
        }
        guard let said else { return false }
        // N4
        let title = try? await worker.detail(bookId: id)?.row.book.title.trimmedOrNil
        alert = "\(title.map { "“\($0)”" } ?? "That book") \(said)"
        return true
    }

    /// Takes a link that names a book: the book is shown and selected. A book that is not
    /// in the open library, or is hidden while hidden books are not being shown, leaves the
    /// sidebar and the selection as they are, and `alert` says so. A link never takes the
    /// inspector away from unsaved edits: the unsaved-changes question is put first, as
    /// for a click on another book, and while a question is waiting the link does nothing.
    /// Returns false for a link that is not a book's, so that it can go to whatever else
    /// takes links.
    public func openBookLink(_ url: URL) async -> Bool {
        guard let id = BookLink.bookId(from: url) else { return false }
        // A link that starts the app comes before the library has been looked for: it
        // waits, and the latest one is the one that is opened.
        guard hasTriedLibrary else {
            heldBookLink = url
            return true
        }
        await openLinkedBook(id)
        return true
    }

    /// Shows and selects the book a link names, once the library has been looked for.
    private func openLinkedBook(_ id: Int64) async {
        guard isLibraryOpen else {
            alert = "Open a library to see that book."
            return
        }
        let book = (try? await worker?.detail(bookId: id))??.row.book
        guard let book, !book.isHidden || showsHiddenBooks else {
            alert = "That book is not in this library."
            return
        }
        // The book being edited is already there to be seen, and over a question that
        // is waiting nothing more is asked.
        if hasUnsavedChanges, selection == [id] || storedPrompt != nil { return }
        await show(book: id, elseIn: Self.listShowing(book, withoutFiles: showsBooksWithoutFiles))
    }

    /// The list of the sidebar a book is surely in: Hidden for a hidden book; for a book
    /// read and not owned, or wished for, its own list unless All Books shows such books;
    /// else All Books.
    static func listShowing(_ book: Book, withoutFiles: Bool) -> SidebarItem {
        if book.isHidden { return .hidden }
        switch withoutFiles ? nil : book.notOwned {
        case .readNotOwned?: return .readNotOwned
        case .wished?: return .wishList
        case nil: return .allBooks
        }
    }

    /// Takes up the held book link, now that the library's books can be shown. It is
    /// taken up once: a second call finds nothing held.
    func openHeldBookLink() {
        guard let url = heldBookLink else { return }
        heldBookLink = nil
        guard let id = BookLink.bookId(from: url) else { return }
        spawn { await self.openLinkedBook(id) }
    }

    /// Selects the book, first making sure it is among the books shown: when it is not,
    /// the sidebar moves to `list`, and a search that still hides it is cleared. With
    /// unsaved edits the selection is asked for, as a click asks for it, and the edits
    /// stay until the question is answered.
    func show(book id: Int64, elseIn list: SidebarItem = .onAudible) async {
        if !rows.contains(where: { $0.id == id }) {
            sidebarSelection = list
            await latestReload?.value
            // Moving the sidebar would have taken the edited book away, and that is
            // being asked about: the search is left as it is.
            if hasUnsavedChanges, storedPrompt != nil { return }
        }
        if !rows.contains(where: { $0.id == id }), !searchText.isEmpty {
            searchText = ""
            await latestReload?.value
        }
        guard rows.contains(where: { $0.id == id }) else { return }
        if hasUnsavedChanges {
            requestSelection([id], anchor: id)
            return
        }
        applySelection([id], anchor: id)
        await latestInspectorRefresh?.value
    }
}

// MARK: Held elsewhere, by hand

/// One place a book is held, as the details pane says it.
public struct HeldLine: Equatable, Identifiable, Sendable {
    /// The copy's identity: its place and form.
    public var id: String
    public var kind: ExternalKind
    /// "Libby · audiobook"
    public var place: String
    /// "Borrowed, 12 days left"
    public var status: String
    /// "Since 3 Dec 2026 · as known 3 Dec 2026", or nil when neither is known.
    public var dates: String?
    /// True for a loan that has ended.
    public var hasEnded: Bool
}

/// Every sentence of holding a book somewhere by hand.
public enum HeldText {
    public static let heading = "Held elsewhere"
    public static let add = "Also Held On…"
    public static let sheetTitle = "Where else do you have this book?"
    public static let place = "Place"
    public static let placeName = "Its name"
    public static let form = "As"
    public static let holding = "How"
    public static let ends = "Ends on"
    public static let since = "Since"
    public static let confirm = "Add"
    public static let remove = "No longer held here"
    public static let help = "Changes nothing in the book’s files."

    public static func formTitle(_ form: FileRole) -> String {
        form == .audio ? "Audiobook" : "Ebook"
    }

    static func wouldVanish(_ title: String?) -> String {
        let book = title.map { "“\($0)”" } ?? "This book"
        return "\(book) has no files and is held nowhere else, so it would vanish from the library. Remove it instead."
    }
}

extension ExternalKind {
    /// What a book there most likely is, to begin the form with.
    public var usualForm: FileRole {
        switch self {
        case .audible, .libroFm, .chirp, .spotify: .audio
        default: .ebook
        }
    }

    /// How a book there is most likely held, to begin the form with.
    public var usualHolding: Holding {
        switch self {
        case .everand, .spotify: .included
        default: lends ? .borrowed : .purchased
        }
    }
}

extension BookDetail {
    /// Where the book is held other than as files, a line each, in the order recorded.
    public func heldLines(now: Date = Date()) -> [HeldLine] {
        row.book.externalCopies.map { copy in
            func day(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).year()) }
            var dates: [String] = []
            if let since = copy.since { dates.append("Since \(day(since))") }
            // When it was last known matters for what can change by itself: a loan.
            if copy.holding == .borrowed, let asOf = copy.asOf { dates.append("as known \(day(asOf))") }
            return HeldLine(
                id: copy.identity, kind: copy.kind,
                place: "\(copy.placeTitle) · \(HeldText.formTitle(copy.form).lowercased())",
                status: copy.status(now: now), dates: dates.isEmpty ? nil : dates.joined(separator: " · "),
                hasEnded: copy.hasEnded(by: now))
        }
    }
}

extension AppModel {
    /// Where the one inspected book is held other than as files; empty when one book
    /// is not what is inspected.
    public var inspectorHeldLines: [HeldLine] {
        guard case .one(let detail, _) = inspecting else { return [] }
        return detail.heldLines()
    }

    /// Says that these books are held in a place. Applied at once, with no Save, and
    /// unsaved edits are kept (as for read status).
    public func hold(_ copy: ExternalCopy, for ids: Set<Int64>) async {
        guard canMarkOnAudible(for: ids) else { return }
        let ids = ordered(ids)
        await perform("Updating…") { worker in
            try await worker.hold(copy, for: ids)
        }
    }

    /// Says that a book is no longer held in the place of one of its lines.
    public func release(_ line: HeldLine, ofBook id: Int64) async {
        guard canMarkOnAudible(for: [id]) else { return }
        var released = true
        await perform("Updating…") { worker in
            released = try await worker.release(copyWithIdentity: line.id, ofBook: id)
        }
        if !released { alert = HeldText.wouldVanish(rows.first { $0.id == id }?.book.title.trimmedOrNil) }
    }
}

// MARK: A list of books held somewhere, from a file

/// A list read from a file, with what bringing it in would do.
public struct HeldListOffer: Equatable, Sendable {
    public var kind: ExternalKind
    /// The place's name, when it is one of the owner's own.
    public var placeName: String?
    public var form: FileRole
    public var holding: Holding?
    public var items: [HeldListItem]

    /// The place as it is said: its own name, or the owner's name for it.
    var place: String { kind == .other ? placeName ?? kind.title : kind.title }
    public var report: HeldListReport

    /// "Bring in 42 books from Libro.fm?"
    public var title: String {
        let count = report.added.count + report.marked.count
        return "Bring in \(count == 1 ? "1 book" : "\(count) books") from \(place)?"
    }

    /// What will happen, a sentence for each kind of book.
    public var message: String {
        func books(_ count: Int) -> String { count == 1 ? "1 book" : "\(count) books" }
        var said: [String] = []
        if !report.marked.isEmpty {
            said.append("\(books(report.marked.count)) you already have will be marked as on \(place).")
        }
        if !report.added.isEmpty {
            said.append("\(books(report.added.count)) will be added as held there, with no files on this Mac.")
        }
        if report.alreadyThere > 0 { said.append("\(books(report.alreadyThere)) in the file \(report.alreadyThere == 1 ? "is" : "are") marked already.") }
        said.append("No file is changed.")
        return said.joined(separator: " ")
    }
}

extension HeldText {
    public static let libroFmMenuTitle = "Books from a Libro.fm File…"
    public static let listMenuTitle = "Books from a List File…"
    public static let listQuestion = "Where do you have the books in this list?"
    public static let listNote = "For the rows that do not say for themselves. You are shown what would change first."
    public static let listPanelMessage =
        "Choose a list saved as comma-separated text (CSV), with a column headed Title. Columns headed Author, Series, "
        + "Number, ISBN, Format, Place and How are read too, and so is an export from Goodreads. It is only read."
    public static let next = "Continue"
    public static let confirmList = "Bring In"
    static let notAList = "That file is not a list of books: it has no column of titles. "
        + "On Libro.fm, the file is saved from your Library page."
    static let notAnyList = "That file is not a list of books: it needs a first row of headings, one of them Title."
    static func nothingNew(_ count: Int, _ place: String) -> String {
        count == 0 ? "That file lists no books." : "Every book in that file is already marked as on \(place)."
    }
}

extension AppModel {
    /// Whether a list of books held somewhere can be brought in now.
    public var canBringInHeldList: Bool {
        isLibraryOpen && busyLabel == nil && storedPrompt == nil && heldListOffer == nil && review == nil
            && layoutPreview == nil && heldListFile == nil && !isAddingHeldBook && readingHistory == nil
    }

    /// A list file has been chosen whose place is not known from the file: asks where
    /// its books are held. Nothing is read until that is answered. An export of
    /// Goodreads or StoryGraph is known by its headings: it goes to the reading history
    /// instead, and no place is asked.
    public func askWhereListIsHeld(_ file: URL) {
        guard canBringInHeldList else { return }
        if let data = try? Data(contentsOf: file), ReadingHistoryFile.source(of: data) != nil {
            if let session = openReadingHistory(file) { spawn { await session.start() } }
            return
        }
        heldListFile = file
    }

    public func cancelListQuestion() {
        heldListFile = nil
    }

    /// The answer: the list is read as one of books held as `copy` says, and what
    /// bringing it in would do is asked about (`beginHeldList`).
    public func answerListQuestion(_ copy: ExternalCopy) async {
        guard let file = heldListFile else { return }
        heldListFile = nil
        await beginHeldList(fromFile: file, on: copy.kind, placeName: copy.placeName, form: copy.form, holding: copy.holding)
    }

    /// Reads a list of books held in a place from a file and asks before anything is
    /// changed: the question says what would happen. A file that is no list, or that
    /// holds nothing new, is said and nothing is asked.
    public func beginHeldList(
        fromFile file: URL, on kind: ExternalKind = .libroFm, placeName: String? = nil, form: FileRole? = nil,
        holding: Holding? = nil
    ) async {
        guard canBringInHeldList else { return }
        let form = form ?? kind.usualForm, holding = holding ?? kind.usualHolding
        var offer: HeldListOffer?
        var problem: String?
        await perform("Reading the list…") { worker in
            do {
                let items = try await worker.heldList(inFile: file)
                let report = try await worker.bringInHeldList(
                    items, on: kind, placeName: placeName, form: form, holding: holding, apply: false)
                let made = HeldListOffer(
                    kind: kind, placeName: placeName, form: form, holding: holding, items: items, report: report)
                if report.changesNothing {
                    problem = HeldText.nothingNew(items.count, made.place)
                } else {
                    offer = made
                }
            } catch HeldListFile.Problem.notAList {
                problem = kind == .libroFm ? HeldText.notAList : HeldText.notAnyList
            }
        }
        if let problem { alert = problem }
        heldListOffer = offer
    }

    /// Brings in the list that is waiting.
    public func confirmHeldList() async {
        guard let offer = heldListOffer else { return }
        heldListOffer = nil
        await perform("Bringing in the list…") { worker in
            _ = try await worker.bringInHeldList(
                offer.items, on: offer.kind, placeName: offer.placeName, form: offer.form, holding: offer.holding, apply: true)
        }
    }

    public func cancelHeldList() {
        heldListOffer = nil
    }
}
