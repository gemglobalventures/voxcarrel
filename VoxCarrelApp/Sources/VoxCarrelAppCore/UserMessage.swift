import Foundation
import VoxCarrelCore

/// What an operation did, worded for the person using the app.
public struct ResultSummary: Equatable, Sendable {
    /// For example "11 books imported, 1 needs attention".
    public var headline: String
    /// One per failed book or file.
    public var problems: [Line]
    /// Nothing the user needs to read.
    public var isClean: Bool

    public struct Line: Equatable, Sendable {
        public var title: String
        public var detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    public init(headline: String, problems: [Line], isClean: Bool) {
        self.headline = headline
        self.problems = problems
        self.isClean = isClean
    }
}

/// Every sentence the app shows about something that went wrong, or about how an
/// operation went. Written for someone who is not technical: no type names, no codes.
public enum UserMessage {
    // MARK: Errors

    public static func text(for error: Error) -> String {
        switch error {
        case let error as LibraryError: text(for: error)
        case let error as CollectionError: text(for: error)
        case let error as MetadataIOError: text(for: error)
        case let error as OrganiserError: text(for: error)
        case let error as LookupError: text(for: error, source: nil)
        case let error as WatchFolderError: text(for: error)
        case let error as SeriesListError: text(for: error)
        case let error as SendError: text(for: error)
        case let error as LibraryService.GenreChangeError: text(for: error)
        case let error as AudibleAccountError: audibleLibraryProblem(error)
        // GP7: said whole, as the library words it. It is no fault of the database's.
        case let error as LibraryStoreError: error.errorDescription ?? error.localizedDescription
        default:
            // The database's own errors are written for programmers.
            LibraryStore.databaseProblem(error).map(text(for:)) ?? error.localizedDescription
        }
    }

    /// The database's own trouble, said by its kind: only a database that is damaged is
    /// said to be.
    public static func text(for problem: DatabaseProblem) -> String {
        switch problem {
        case .inUse:
            "The library is being used by another copy of VoxCarrel, or by another app, just now. "
                + "Close it there, then try again."
        case .notReached:
            "The library's database could not be opened or written. Check that its drive is connected and "
                + "has room, and that its folder can be written to."
        case .damaged:
            "The library's database could not be read. It may be damaged, or not a VoxCarrel library."
        case .refused:
            "That could not be done: the library would not accept the change. This does not mean the library "
                + "is damaged. If it happens again, choose Help ▸ Report a Problem."
        }
    }

    /// Why the list of genres could not be changed. Nothing was changed.
    private static func text(for error: LibraryService.GenreChangeError) -> String {
        switch error {
        case .invalidName:
            "A genre's name cannot be empty, and cannot have a comma, a semicolon or a slash in it."
        case .nameInUse(let name): "There is already a genre called \"\(name)\"."
        case .builtIn: "A built-in genre cannot be deleted. It can be renamed, or merged into another genre."
        case .unknownGenre: "That genre is no longer on the list."
        case .leftOutByShelf(let shelf):
            "The smart shelf \"\(shelf)\" leaves this genre out, so deleting it would let its books onto that shelf. Change the shelf first, or merge the genre into another: the shelf then leaves that one out."
        }
    }

    /// G30: said by Fill in Genres when the network could not be reached.
    public static let genreFillNotReachable =
        "Genres could not be looked up because the lookup service could not be reached. Check your internet "
        + "connection. Nothing was changed."

    // MARK: An Audible account

    /// Said when what the owner copied is not the address Amazon sent the browser to.
    public static let audibleNotTheAddress =
        "What is on the clipboard is not the address of the page Amazon sent you to. Copy it from the "
        + "browser's address bar and try again."

    /// Said when the keys of a device that was registered could not be kept.
    public static let audibleKeysNotKept =
        "The device's keys could not be kept on this Mac, so the account was not linked."

    /// Said when Amazon did not confirm that it removed the device.
    public static let audibleUnlinkNotConfirmed =
        "The link was removed from this Mac. Amazon did not confirm removing the device: remove it in your "
        + "Amazon account under Content & Devices."

    /// Why an Audible account could not be linked.
    public static func audibleLinkProblem(_ error: Error) -> String {
        switch error as? AudibleAccountError {
        case .notRegistered: "Amazon did not register the device. Start again from Open Amazon Sign-In."
        case .notReachable: "Amazon could not be reached. Check your internet connection."
        default: "The account could not be linked."
        }
    }

    /// Why the linked account's library could not be read. Nothing was changed.
    public static func audibleLibraryProblem(_ error: Error) -> String {
        switch error as? AudibleAccountError {
        case .refused: "Audible no longer accepts this link. Unlink the account in Settings and link it again."
        case .notReachable: "Audible could not be reached. Check your internet connection."
        case .busy: AccountHealthText.busy("Audible")
        case .unreadable: AccountHealthText.notUnderstood("Audible")
        default: "Your Audible library could not be read."
        }
    }

    /// Why the account's Kindle library could not be read. Nothing was changed.
    public static func kindleLibraryProblem(_ error: Error) -> String {
        switch error as? AudibleAccountError {
        case .refused:
            "Amazon no longer accepts this link. Unlink the Audible account in Settings and link it again."
        case .notReachable: "Amazon could not be reached. Check your internet connection."
        case .busy: AccountHealthText.busy("Amazon")
        case .unreadable: AccountHealthText.notUnderstood("Amazon")
        default: "Your Kindle library could not be read."
        }
    }

    /// Why the file to send to the phone could not be made. Nothing was changed.
    private static func text(for error: SendError) -> String {
        switch error {
        case .nothingToSend:
            "There is nothing to send for this book."
        case .folderInsideLibrary:
            "The copy to send could not be made, because its temporary folder is inside the library folder."
        case .badPackageName:
            "The book's title cannot be used as a file name. Change the title, then send the book again."
        case .nameClash(let name):
            "Two of the book's files are named \"\(name)\", so they cannot be sent together."
        case .notARegularFile(let name):
            "\"\(name)\" is not an ordinary file, so the book was not sent."
        case .packageExists(let name):
            "The copy to send could not be made, because \"\(name)\" is already there. Try again."
        }
    }

    /// Why Audible's list of a series could not be stored or changed.
    private static func text(for error: SeriesListError) -> String {
        switch error {
        case .emptyList: "Audible has no books listed for that series, so nothing was changed."
        case .noBooks: "No book in your library is in that series any more."
        case .entryNotFound: "That book is no longer on the list. Check the series again."
        }
    }

    private static func text(for error: WatchFolderError) -> String {
        switch error {
        case .notFound: "That watch folder is no longer in the list."
        }
    }

    private static func text(for error: LibraryError) -> String {
        switch error {
        case .bookNotFound:
            "That book is no longer in the library."
        case .fileNotFound:
            "That file is no longer in the library."
        case .invalidRole:
            "That kind of file cannot be used that way. An audio file is always part of the audiobook; "
                + "other files can be the ebook or an extra."
        case .invalidName:
            "It needs a name."
        case .nothingToUndo:
            "There is nothing to undo."
        case .undoBlocked(let reason):
            joined([
                "Undo could not put the files back, so nothing was changed.", sentence(reason),
                "Once that is sorted out, you can try Undo again.",
            ])
        case .undoUnfinished(let reason):
            joined([
                "Undo put some of the files back, but not all of them yet.", sentence(reason),
                "Once that is sorted out, you can try Undo again.",
            ])
        case .undoCutShort(let reason, let canTryAgain):
            joined([
                "Undo could not put all the files back, and some of them may be back already.", sentence(reason),
                canTryAgain ? "Once that is sorted out, you can try Undo again." : "",
            ])
        case .rollbackIncomplete(let cause, let stranded):
            listed(
                [
                    "The change could not be made, and some files could not be put back where they came from.",
                    sentence(cause),
                    stranded.isEmpty ? "" : "These files are still in the library folder, but no book uses them:",
                ], stranded)
        case .cannotLocate(let reason):
            joined([
                "That file could not be used in place of the missing one, so nothing was changed.", sentence(reason),
            ])
        case .wouldLeaveNothing:
            "That book has no files, so it must stay marked as owned somewhere. Remove it instead."
        case .invalidDetails(let reason):
            sentence(reason)
        case .booksNotReachable:
            "The drive this library's books are on is not connected, so nothing that touches the files can be "
                + "done for now. Connect it and try again."
        case .filesNotReachable(let name):
            "“\(name)” cannot be reached now, so the book was not removed. Its drive may not be connected. Connect it and "
                + "try again, or remove the book and keep its files."
        case .libraryInUse(let mac):
            "VoxCarrel on \(mac) is changing this library now, so nothing was changed here. Try again when it has finished."
        case .layoutChangeInterrupted:
            "A change of folder layout was interrupted and has not been put right yet, so nothing else can be "
                + "changed for now. Close the library and open it again: VoxCarrel will try once more to put "
                + "every folder back."
        case .mergeInterrupted:
            "A merge of books was interrupted and has not been put right yet, so nothing else can be changed "
                + "for now. Close the library and open it again: VoxCarrel will try once more to put every "
                + "file back."
        case .mendInterrupted:
            "Mending audio files was interrupted and has not been put right yet, so nothing else can be changed "
                + "for now. Close the library and open it again: VoxCarrel will try once more to put every "
                + "file back."
        case .partsOrderInterrupted:
            "Putting the parts of a book in order was interrupted and has not been put right yet, so nothing else can "
                + "be changed for now. Close the library and open it again: VoxCarrel will try once more to put every "
                + "file back."
        case .layoutChangeFailed(let book, let reason):
            joined([
                "The folder of \(book) could not be moved, so the folder layout was not changed.", sentence(reason),
                "Every folder is where it was.",
            ])
        case .mergeRefused(let blocker):
            joined([sentence(LibraryService.describe(blocker)), "Nothing was changed."])
        }
    }

    private static func text(for error: CollectionError) -> String {
        switch error {
        case .blankName: "A collection needs a name."
        case .notFound: "That collection no longer exists."
        }
    }

    private static func text(for error: MetadataIOError) -> String {
        switch error {
        case .unsupportedFormat(let type):
            "Files of type \"\(type)\" are not supported."
        case .unreadable(let file):
            "\(name(file)) could not be read. It may be damaged, or not the kind of file its name says."
        case .locked(let file):
            "\(name(file)) is locked, read-only or protected, so it could not be changed."
        case .notARegularFile(let file):
            "\(name(file)) is not an ordinary file, so it was left alone."
        case .verificationFailed(let reason):
            joined(["The changed file did not pass its checks, so the original was kept.", sentence(reason)])
        case .cleanupFailed(let path):
            "The file was left unchanged, but a working copy could not be removed. You can delete it yourself: \(path)"
        }
    }

    private static func text(for error: OrganiserError) -> String {
        switch error {
        case .destinationExists(let path):
            "There is already a file named \(name(path)) in that place, so nothing was replaced: \(path)"
        case .sourceMissing(let path):
            "The file \(name(path)) could not be found. It was expected here: \(path)"
        case .notARegularFile(let path):
            "\(name(path)) is not an ordinary file, so it was left alone."
        case .cannotBeChanged(let path):
            "\(name(path)) is locked, or its folder cannot be changed: \(path)"
        case .rollbackIncomplete(let cause, let outstanding):
            listed(
                [
                    "The files could not be moved, and some could not be put back where they came from.",
                    sentence(cause),
                    outstanding.isEmpty ? "" : "These files are not where they were:",
                ], outstanding.map { "\(name($0.from)) is now at \($0.to)" })
        }
    }

    /// Why a lookup source gave no answer: "Audible could not be reached."
    public static func text(for error: LookupError, source: LookupSource) -> String {
        text(for: error, source: Optional(source))
    }

    /// The same in a few words, to follow a source's name: "could not be reached".
    public static func shortText(for error: LookupError) -> String {
        switch error {
        case .notReachable: "could not be reached"
        case .refused: "answered with an error"
        case .unreadable: "sent an answer VoxCarrel could not read"
        }
    }

    private static func text(for error: LookupError, source: LookupSource?) -> String {
        let name = source?.title ?? "The lookup service"
        switch error {
        case .notReachable:
            return source == nil
                ? "\(name) could not be reached. Check your internet connection." : "\(name) could not be reached."
        case .refused: return "\(name) answered with an error."
        case .unreadable: return "\(name) sent an answer VoxCarrel could not read."
        }
    }

    // MARK: Summaries

    /// `titles` is parallel to the result's outcomes: one title per import item, in order.
    public static func summary(of result: ImportResult, titles: [String]) -> ResultSummary {
        var imported = 0
        var needAttention = 0
        var failed = 0
        var problems: [ResultSummary.Line] = []
        for (index, outcome) in result.outcomes.enumerated() {
            let title = shownTitle(index < titles.count ? titles[index] : nil)
            switch outcome {
            case .imported(_, let fileProblems):
                imported += 1
                problems += fileProblems.map { line(title, $0) }
            case .needsAttention:
                needAttention += 1
            case .failed(let reason):
                failed += 1
                problems.append(.init(title: title, detail: sentence(reason)))
            }
        }
        let headline = headline(
            [
                (imported, "imported", "imported"),
                (needAttention, "needs attention", "need attention"),
                (failed, "could not be imported", "could not be imported"),
            ], nothing: "Nothing was imported")
        // A book that needs attention has no line, but the user should still be told.
        return ResultSummary(headline: headline, problems: problems, isClean: problems.isEmpty && needAttention == 0)
    }

    /// `titles`: each book's title by its id.
    public static func summary(of outcomes: [SaveOutcome], titles: [Int64: String]) -> ResultSummary {
        var saved = 0
        var failed = 0
        var problems: [ResultSummary.Line] = []
        var files = 0
        for outcome in outcomes {
            switch outcome {
            // App-only fields are marked in the inspector; they are not a problem.
            case .saved(let bookId, _, _, let fileProblems):
                saved += 1
                files += fileProblems.filter { !$0.isNote }.count
                problems += fileProblems.map { line(shownTitle(titles[bookId]), $0) }
            case .failed(let bookId, let reason):
                failed += 1
                problems.append(.init(title: shownTitle(titles[bookId]), detail: sentence(reason)))
            }
        }
        var headline = headline(
            [(saved, "saved", "saved"), (failed, "could not be saved", "could not be saved")],
            nothing: "Nothing was saved")
        if files > 0 {
            headline += ", \(files) \(files == 1 ? "file" : "files") could not be updated"
        }
        return ResultSummary(headline: headline, problems: problems, isClean: problems.isEmpty)
    }

    /// What repairing length headers left undone. `titles`: each book's title by its id.
    public static func repairSummary(of outcomes: [SaveOutcome], titles: [Int64: String]) -> ResultSummary {
        var problems: [ResultSummary.Line] = []
        var files = 0
        var books = 0
        for outcome in outcomes {
            switch outcome {
            case .saved(let bookId, _, _, let fileProblems):
                files += fileProblems.filter { !$0.isNote }.count
                problems += fileProblems.map { line(shownTitle(titles[bookId]), $0) }
            case .failed(let bookId, let reason):
                books += 1
                problems.append(.init(title: shownTitle(titles[bookId]), detail: sentence(reason)))
            }
        }
        var parts: [String] = []
        if files > 0 { parts.append("\(files) \(files == 1 ? "file" : "files") could not be repaired") }
        if books > 0 { parts.append("\(books) \(books == 1 ? "book" : "books") could not be repaired") }
        return ResultSummary(
            headline: parts.isEmpty ? "Length headers repaired" : parts.joined(separator: ", "),
            problems: problems, isClean: problems.isEmpty)
    }

    /// What was left of a mend, and why; clean when nothing was.
    static func mendSummary(of done: MendDone) -> ResultSummary {
        let (mended, left) = (done.mended, done.refused.count)
        var headline = mended == 0 ? "Nothing was mended" : "\(mended) \(mended == 1 ? "file" : "files") mended"
        if done.stopped {
            headline = "Stopped. " + headline + (mended == 0 ? "" : "; the rest is as it was")
        } else if mended > 0, left > 0 {
            headline += ", but not everything"
        }
        var problems = done.refused
        if mended == 0, left == 0, !done.stopped {
            problems = [.init(title: "Nothing was left to mend", detail: MendText.noLongerFound)]
        }
        return ResultSummary(headline: headline, problems: problems, isClean: problems.isEmpty && !done.stopped)
    }

    /// Why a file was left as it was. `name` is nil for one that is no longer in the library.
    static func leftLine(_ name: String?, _ reason: String) -> ResultSummary.Line {
        .init(title: name ?? "A file that is no longer in the library", detail: sentence(reason))
    }

    /// What a re-encode left as it was and why, and the files from before it that are still
    /// in the library folder; clean when there are none of either.
    static func reencodeSummary(of done: ReencodeDone) -> ResultSummary {
        let (made, left) = (done.reencoded, done.left)
        var headline = made == 0 ? "Nothing was re-encoded" : "\(made) \(made == 1 ? "file was" : "files were") re-encoded"
        if made > 0, left > 0 { headline += ", \(left) \(left == 1 ? "was left as it was" : "were left as they were")" }
        var problems = done.refused + done.keptAt.map { url in
            ResultSummary.Line(
                title: url.lastPathComponent,
                detail: "This file from before the re-encode is still in the library folder, and not in the Trash: \(url.path). "
                    + "Listen to the book before you delete it yourself.")
        }
        if made == 0, problems.isEmpty {
            problems = [.init(title: "Nothing was left to re-encode", detail: MendText.noLongerFound)]
        }
        let isClean = problems.isEmpty
        if !isClean, done.trashed > 0 {
            problems.append(.init(title: made == 1 ? "The file as it was" : "The files as they were", detail: originals(of: done)))
        }
        return ResultSummary(headline: headline, problems: problems, isClean: isClean)
    }

    /// Where the originals of the files that were re-encoded are, as far as they are in the Trash.
    private static func originals(of done: ReencodeDone) -> String {
        if done.trashed < done.reencoded {
            return done.trashed == 1
                ? "1 original of the files that were re-encoded is in the Trash."
                : "\(done.trashed) originals of the files that were re-encoded are in the Trash."
        }
        return done.reencoded == 1
            ? "The original of the file that was re-encoded is in the Trash."
            : "The originals of the files that were re-encoded are in the Trash."
    }

    /// Said when every file that differed was re-encoded.
    static func reencoded(_ done: ReencodeDone) -> String {
        let made = done.reencoded == 1 ? "1 file was re-encoded." : "\(done.reencoded) files were re-encoded."
        guard done.trashed >= done.reencoded else { return done.trashed > 0 ? made + " " + originals(of: done) : made }
        return made + (done.reencoded == 1 ? " The file as it was is in the Trash." : " The files as they were are in the Trash.")
    }

    /// Said when Undo did not put every mended file back.
    static func leftMended(_ report: UndoReport) -> String {
        // A long list is cut short: the message has to fit on the screen.
        func named(_ names: [String]) -> String {
            names.prefix(6).map { "\"\($0)\"" }.joined(separator: ", ") + (names.count > 6 ? " and \(names.count - 6) more" : "")
        }
        let mended = report.leftMended.filter { !$0.isGone }.map(\.name), gone = report.leftMended.filter(\.isGone).map(\.name)
        var said: [String] = []
        if mended.count == 1 {
            said.append("\(named(mended)) is still mended. It has changed since, or could not be shown to come back "
                + "exactly as it was, so Undo left it as it is.")
        } else if !mended.isEmpty {
            said.append("These files are still mended: \(named(mended)). They have changed since, or could not be shown "
                + "to come back exactly as they were, so Undo left them as they are.")
        }
        if gone.count == 1 {
            said.append("\(named(gone)) is not there any more, so its mend could not be undone.")
        } else if !gone.isEmpty {
            said.append("These files are not there any more, so their mends could not be undone: \(named(gone)).")
        }
        if !report.undidNothing { said.append("Everything else was undone.") }
        return said.joined(separator: " ")
    }

    /// Said when Undo put the parts of a book back and its marks could not go with them.
    static func marksLeft(_ part: String) -> String {
        "The length of \"\(part)\" could not be read, so the bookmarks and marks made since the parts were put in order "
            + "were left at the times they have, and may now be at another spot. Everything else was undone."
    }

    // MARK: Field names

    public static func fieldName(_ field: MetadataField) -> String {
        switch field {
        case .title: "Title"
        case .subtitle: "Subtitle"
        case .authors: "Author"
        case .narrators: "Narrator"
        case .series: "Series"
        case .seriesNumber: "Series number"
        case .genre: "Genre"
        case .year: "Year"
        case .publisher: "Publisher"
        case .summary: "Summary"
        case .language: "Language"
        case .isbn: "ISBN"
        case .asin: "ASIN"
        case .cover: "Cover"
        }
    }

    // MARK: Wording

    /// "11 books imported, 1 needs attention": each count that is not zero, the first one
    /// saying what is being counted.
    private static func headline(_ counts: [(count: Int, one: String, many: String)], nothing: String) -> String {
        let parts = counts.filter { $0.count > 0 }
        guard !parts.isEmpty else { return nothing }
        return parts.enumerated().map { index, part in
            let noun = index == 0 ? (part.count == 1 ? " book" : " books") : ""
            return "\(part.count)\(noun) \(part.count == 1 ? part.one : part.many)"
        }.joined(separator: ", ")
    }

    private static func line(_ title: String, _ problem: FileProblem) -> ResultSummary.Line {
        .init(title: title, detail: "\(problem.file): \(sentence(problem.reason))")
    }

    private static func shownTitle(_ title: String?) -> String {
        title?.trimmedOrNil ?? "Untitled book"
    }

    /// The file's name in quotation marks, whether given a name or a whole path.
    private static func name(_ path: String) -> String {
        "\"\((path as NSString).lastPathComponent)\""
    }

    /// The engine's reasons are fragments ("the disk is full"): gives one a capital
    /// letter and a full stop.
    private static func sentence(_ text: String) -> String {
        let text = text.trimmed
        guard let first = text.first else { return "" }
        let capitalised = first.uppercased() + text.dropFirst()
        return ".!?".contains(text.last ?? ".") ? capitalised : capitalised + "."
    }

    private static func joined(_ sentences: [String]) -> String {
        sentences.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The sentences, then each item on a line of its own.
    private static func listed(_ sentences: [String], _ items: [String]) -> String {
        ([joined(sentences)] + items).joined(separator: "\n")
    }
}
