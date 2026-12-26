import Foundation

/// What bringing one book in from an Audiobookshelf server did.
public struct AudiobookshelfOutcome: Equatable, Sendable {
    /// The book of the library it is now; nil when nothing could be done with it.
    public var bookId: Int64?
    /// True when its files were brought in as a new book.
    public var imported = false
    /// True when the book's status or dates were changed to what the server says.
    public var statusChanged = false
    /// How many highlights are new: bookmarks, and the place, that were not stored before.
    public var bookmarks = 0
    /// Why nothing was brought in, in words to show.
    public var problem: String?

    public init(bookId: Int64? = nil) {
        self.bookId = bookId
    }
}

public enum AudiobookshelfText {
    /// What a bookmark with no title is called.
    public static let bookmark = "Bookmark from Audiobookshelf"
    /// Why a book is left on the server: nothing could be brought in without a place for it.
    public static let cannotBeFiled =
        "it lacks something this library names its folders by, an author for example. Add it on the server, then import it again"
    /// What marks where the listener had got to.
    public static let place = "Where you were in Audiobookshelf"
}

extension LibraryService {
    /// Which of a server's books the library already has, by the server's id of each:
    /// by Audible ID, or by the same title and first author.
    public func audiobookshelfMatches(_ listed: [AudiobookshelfListed]) throws -> [String: Int64] {
        var found: [String: Int64] = [:]
        let index = try matchIndex()
        for book in listed {
            var metadata = BookMetadata(title: book.title, authors: Self.names(in: book.author))
            metadata.asin = book.asin
            if let id = existingMatch(for: metadata, in: index)?.id { found[book.id] = id }
        }
        return found
    }

    /// The names in a line of them, as the server's list joins them.
    static func names(in line: String) -> [String] {
        line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Brings one book in: its files, already fetched to this Mac, as a new book with
    /// the server's details, tags and cover; or, for a book the library has, nothing of
    /// its files or details. Either way the listener's progress and bookmarks are
    /// kept: a status further on than the book's, with the server's dates, and each
    /// bookmark as a highlight at its moment. Run again, it stores nothing twice.
    ///
    /// - Parameters:
    ///   - files: The book's files on this Mac, which are moved into the library.
    ///     Empty when only what the listener did is wanted.
    ///   - existing: The library's book this is, when it has it already.
    public func bringInAudiobookshelf(
        _ book: AudiobookshelfBook, files: [URL], cover: Data?, existing: Int64?,
        progress: AudiobookshelfProgress?, bookmarks: [AudiobookshelfBookmark], now: Date = Date()
    ) throws -> AudiobookshelfOutcome {
        var outcome = AudiobookshelfOutcome(bookId: existing)
        if existing == nil {
            guard !files.isEmpty else { return outcome }
            let candidate = CandidateBook(
                files: files.map { CandidateFile(url: $0, role: FileFormat(url: $0)?.defaultRole ?? .extra) }, metadata: book.metadata)
            // Such a book is catalogued where its files are, and these are in a folder that
            // is about to go: it is left on the server.
            let sources = candidate.files.map { FilingSource(url: $0.url, role: $0.role) }
            guard filingPlan(for: sources, metadata: candidate.metadata, pattern: try folderPattern()) != nil else {
                outcome.problem = AudiobookshelfText.cannotBeFiled
                return outcome
            }
            let image = cover.flatMap { data in CoverImage.sniffedMIME(data).map { CoverImage(data: data, mime: $0) } }
            let result = try importItems(
                [ImportItem(candidate: candidate, cover: image.map(CoverChange.set) ?? .keep)], options: ImportOptions(mode: .move))
            switch result.outcomes.first {
            case .imported(let id, _), .needsAttention(let id): outcome.bookId = id
            case .failed(let reason): outcome.problem = reason
            case nil: outcome.problem = "Nothing was imported."
            }
            guard let id = outcome.bookId else { return outcome }
            outcome.imported = true
            if !book.tags.isEmpty, let stored = try store.book(id: id) {
                var edit = BookEdit(book: stored)
                edit.tags = stored.tags + book.tags.filter { tag in !stored.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
                _ = try save([edit])
            }
        }
        guard let id = outcome.bookId, var stored = try store.book(id: id) else { return outcome }

        if let progress {
            let said: ReadStatus = progress.isFinished ? .finished : (progress.seconds > 0 ? .inProgress : .unread)
            if let status = Self.movedOn(stored.readStatus, to: said) {
                stored.readStatus = status
                stored.dateStarted = stored.dateStarted ?? progress.startedAt ?? now
                if status == .finished { stored.dateFinished = stored.dateFinished ?? progress.finishedAt ?? now }
                try store.update(stored)
                outcome.statusChanged = true
            }
        }

        var marks = bookmarks.map { mark in
            Highlight(
                bookId: id, source: .own, sourceId: "audiobookshelf:\(book.id):\(mark.seconds)",
                text: mark.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AudiobookshelfText.bookmark : mark.title,
                location: mark.seconds, locationKind: .time, madeAt: mark.madeAt ?? now)
        }
        // Where the listener had got to, for a book that is begun and not finished. Kept
        // under one name for the book, so a later run moves it and does not add another.
        if let progress, !progress.isFinished, progress.seconds > 0 {
            marks.append(
                Highlight(
                    bookId: id, source: .own, sourceId: "audiobookshelf:\(book.id):place", text: AudiobookshelfText.place,
                    location: progress.seconds, locationKind: .time, madeAt: now))
        }
        if !marks.isEmpty {
            let had = Set(try store.highlights(forBook: id).map(\.sourceId))
            try store.apply(highlights: marks, removing: [])
            outcome.bookmarks = marks.filter { !had.contains($0.sourceId) }.count
        }
        return outcome
    }
}
