import Foundation
import VoxCarrelCore

/// What is typed of a book added by hand: one with no files here, held somewhere else.
public struct NewHeldBook: Equatable, Sendable {
    public var title = ""
    /// One or more names, separated by semicolons.
    public var authors = ""
    public var series = ""
    public var seriesNumber = ""

    public init() {}

    /// A book needs a title; everything else can be filled in later.
    public var canBeAdded: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var metadata: BookMetadata {
        func tidy(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var metadata = BookMetadata(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            authors: authors.split(separator: ";").compactMap { tidy(String($0)) })
        metadata.series = tidy(series)
        // A number means nothing without the series it is a number in.
        metadata.seriesNumber = metadata.series == nil ? nil : tidy(seriesNumber)
        return metadata
    }
}

extension HeldText {
    public static let addBookMenuTitle = "Add Book Held Elsewhere…"
    public static let addBookSheetTitle = "Add a book you hold elsewhere"
    public static let addBookHelp =
        "Adds a book that has no files here: one you have on Apple Books, Kobo, Libby or anywhere else."
    public static let addBookNote = "The book is added with no files. Look it up afterwards for its cover and details."
    public static let bookTitle = "Title"
    public static let bookAuthors = "Authors"
    public static let bookAuthorsHint = "Separate with semicolons"
    public static let bookSeries = "Series"
    public static let bookSeriesNumber = "Number"
    public static let cancel = "Cancel"
}

extension AppModel {
    /// Whether a book held elsewhere can be added by hand now: a library is open,
    /// nothing is running, and no question, sheet or unsaved edit is in the way (the
    /// added book becomes the selection). Nothing is asked of anyone, so no lookup
    /// source need be on.
    public var canAddHeldBook: Bool {
        isQuietForLookup && review == nil && result == nil && libraryCheck == nil && seriesChoice == nil
            && heldListOffer == nil && !hasUnsavedChanges
    }

    /// Opens the sheet for adding a book held elsewhere. Does nothing unless `canAddHeldBook`.
    public func beginAddHeldBook() {
        guard canAddHeldBook else { return }
        isAddingHeldBook = true
    }

    public func cancelAddHeldBook() {
        isAddingHeldBook = false
    }

    /// Adds a book with no files, held in the place `copy` says, and selects it. When
    /// the library has the book already (the same title and first author), that book
    /// is marked as held there too, nothing else about it changes, and `alert` says so.
    ///
    /// Only the catalogue changes. Does nothing without a title, or for a place of the
    /// owner's own that has no name; the sheet closes only when the book has been added.
    public func addHeldBook(_ book: NewHeldBook, copy: ExternalCopy) async {
        guard isAddingHeldBook, book.canBeAdded, busyLabel == nil else { return }
        var copy = copy
        copy.placeName = copy.kind == .other ? copy.placeName?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        guard copy.kind != .other || !(copy.placeName ?? "").isEmpty else { return }
        copy.asOf = copy.asOf ?? Date()
        guard let worker = await begin("Adding book…") else { return }
        var outcome: ExternalBookOutcome?
        do {
            outcome = try await worker.addExternalBook(metadata: book.metadata, cover: nil, copy: copy)
        } catch {
            show(error)
        }
        if outcome != nil { isAddingHeldBook = false }
        await reloadAll()
        if let outcome { await showAdded(outcome, with: worker, place: copy.placeTitle) }
        busyLabel = nil
    }
}
