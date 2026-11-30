import Foundation
import VoxCarrelCore

// What the lookup screens show (plan 5, Task 6): the words and the small decisions that
// are not a view's to make.

extension LookupSession {
    /// V2: whether Search can be pressed, and whether Return in a search box searches:
    /// there is something to search for, nothing is being applied, and the results shown
    /// are not already every source's answer to it.
    public var canSearch: Bool {
        phase != .applying && !query.isEmpty && !isAnswered
    }

    /// Whether the sheet's boxes are a comic's: its series and number, which are what
    /// a comic is searched for by, in place of a title and an author.
    public var searchesAsComic: Bool {
        query.comic != nil
    }

    /// V2: whether the sheet has an ISBN box: the book had an ISBN when the lookup began.
    /// It stays while the box is emptied, so that a number can be typed again.
    public var showsISBNBox: Bool {
        current.isbn?.trimmedOrNil != nil
    }

    /// V2: the same for the Audible ID (the ASIN). When an Audible book is being added
    /// the box is always there: the book's ASIN can be pasted into it.
    public var showsAudibleIDBox: Bool {
        isAddMode || current.asin?.trimmedOrNil != nil
    }

    /// Plan 6, V5: what the sheet is headed when it is for adding an Audible book; nil
    /// for a lookup, which has no heading.
    public var headingText: String? {
        isAddMode ? "Add Audible Book" : nil
    }

    /// What the button that adds the book from what is typed says.
    public var addByHandTitle: String { "Add Without a Match" }

    /// What that button's tooltip says: what it would add, or, while it cannot be
    /// used, what is still needed.
    public var addByHandHelp: String {
        switch (query.title.trimmedOrNil, query.author.trimmedOrNil) {
        case (nil, nil): "Type the book’s title and author above to add it without a match."
        case (nil, _): "Type the book’s title above to add it without a match."
        case (_, nil): "Type the book’s author above to add it without a match."
        default:
            typedAudibleID == nil
                ? "Add a book with the title and author typed above, and nothing from Audible."
                : "Add a book with the title, author and Audible ID typed above, and nothing else from Audible."
        }
    }

    /// What stands in place of the results before anything has been searched for.
    public var idleText: String {
        isAddMode ? "Search the Audible catalogue for the book you own." : "Press Search to look for this book."
    }

    /// What stands beside the results while none of them is selected.
    public var noSelectionText: String {
        isAddMode ? "Select a match to see its details." : "Select a match to see what it offers."
    }

    /// V4: what the button that applies the ticked values says. For a book in the
    /// library applying saves too; an import entry is only filled in.
    public var applyTitle: String {
        switch target {
        case .book: "Apply and Save"
        case .importEntry, .newAudibleBook: "Apply"
        }
    }

    /// V4: what that button's tooltip says.
    public var applyHelp: String {
        switch target {
        case .book: "Save the ticked values into the book (⌘Return)"
        case .importEntry, .newAudibleBook: "Put the ticked values into the book (⌘Return)"
        }
    }

    /// V4: what applying does with the ticked values; for a book that is being added,
    /// what adding does.
    public var reminderText: String {
        switch target {
        case .book: "Ticked values are saved into the book. Edit ▸ Undo reverses it."
        case .importEntry: "Applied values are imported with the book."
        case .newAudibleBook: "The book is added to your library without files."
        }
    }
}

extension LookupSession.Offer {
    /// V2: what the book has now: "Now: Harbour Press", or "Now: —" when it has nothing.
    public var currentText: String {
        "Now: \(current.isEmpty ? "—" : current)"
    }
}

extension LookupSession.EditionOffer {
    /// What the book has now: "Now: Abridged", or "Now: —" when its edition is not known.
    public var currentText: String {
        "Now: \(current.isEmpty ? "—" : current)"
    }
}

extension LookupQuery {
    /// The ISBN box's text. An emptied box is no ISBN.
    public var isbnText: String {
        get { isbn ?? "" }
        set { isbn = newValue.trimmedOrNil == nil ? nil : newValue }
    }

    /// For a comic's lookup: the series it is searched for by. Typing another name
    /// lets go of the run the library had it under, which was that series'.
    public var comicSeriesText: String {
        get { comic?.series ?? "" }
        set {
            guard var asked = comic, asked.series != newValue else { return }
            asked.series = newValue
            asked.yearBegan = nil
            asked.volume = nil
            comic = asked
        }
    }

    /// For a comic's lookup: the number it is searched for by. An emptied box is none.
    public var comicNumberText: String {
        get { comic?.number ?? "" }
        set { comic?.number = newValue.trimmedOrNil == nil ? nil : newValue }
    }

    /// The Audible ID box's text. An emptied box is no ASIN.
    public var asinText: String {
        get { asin ?? "" }
        set { asin = newValue.trimmedOrNil == nil ? nil : newValue }
    }
}

extension LookupCandidate {
    /// V2: the title, or "Untitled" when it is blank.
    public var titleText: String {
        metadata.title.trimmedOrNil ?? "Untitled"
    }

    /// V2: the authors with commas between them, or "No author".
    public var authorsText: String {
        let authors = metadata.authors.compactMap(\.trimmedOrNil)
        return authors.isEmpty ? "No author" : authors.joined(separator: ", ")
    }
}

extension LookupCandidate {
    /// Where the picture for the candidate's row is: its thumbnail, or its cover when
    /// it has no smaller one.
    var thumbnailAddress: URL? {
        thumbnailURL ?? coverURL
    }
}

extension AppModel {
    // MARK: V1 The import sheet's button

    static let lookUpHelp = "Look this book up online and choose which details to take"
    static let lookUpJoinedHelp =
        "This book’s files will be added to a book already in the library, which keeps its own details. Switch off “Add to the existing book” to look it up."

    /// V1: what the import sheet's Look Up… button says when the pointer rests on it:
    /// what it does, or why it cannot be pressed for this entry.
    public func lookUpHelp(forEntry id: UUID) -> String {
        if let reason = lookUpDisabledReason { return reason }
        return review?.entry(id)?.isAddedToExisting == true ? Self.lookUpJoinedHelp : Self.lookUpHelp
    }

    /// V1: the same for the inspector's button. A8b: with every lookup source off, why
    /// it cannot be pressed.
    public var lookUpHelp: String { lookUpDisabledReason ?? Self.lookUpHelp }

    /// A8b: what Add Audible Book says when the pointer rests on it: what it does, or,
    /// with Audible off, why it cannot be used.
    public var addAudibleBookHelp: String {
        addAudibleBookDisabledReason ?? "Add a book you own on Audible, without its files"
    }

    // MARK: V6 Result covers

    /// A result's cover if it has been fetched since the lookup opened. Asks nothing of
    /// the network.
    public func cachedLookupThumbnail(for candidate: LookupCandidate) -> Data? {
        candidate.thumbnailAddress.flatMap { lookupThumbnails[$0] }
    }

    /// V6: a result's cover, for its row: the smaller picture its source has, fetched
    /// through the library's lookup service (so only from the hosts it allows), once
    /// however many rows ask, and kept while the lookup is open. Nil when the result has
    /// no cover, when it cannot be fetched or is no image (it is tried again when asked
    /// again), and when no lookup is open.
    ///
    /// Nothing about the lookup or the book changes, and a failure is not reported.
    public func lookupThumbnail(for candidate: LookupCandidate) async -> Data? {
        guard lookup != nil, let worker, let url = candidate.thumbnailAddress else { return nil }
        if let data = lookupThumbnails[url] { return data }
        let generation = lookupGeneration
        let load: Task<Data?, Never>
        if let running = lookupThumbnailLoads[url] {
            load = running
        } else {
            load = Task { try? await worker.lookupThumbnail(for: candidate).data }
            lookupThumbnailLoads[url] = load
        }
        let data = await load.value
        // The lookup it was for has closed: its covers went with it.
        guard lookupGeneration == generation else { return nil }
        if lookupThumbnailLoads[url] == load { lookupThumbnailLoads[url] = nil }
        if let data { lookupThumbnails[url] = data }
        return data
    }

    /// The covers of a lookup's results go when it closes or another opens.
    func forgetLookupThumbnails() {
        lookupThumbnailLoads.values.forEach { $0.cancel() }
        lookupThumbnailLoads = [:]
        lookupThumbnails = [:]
    }
}
