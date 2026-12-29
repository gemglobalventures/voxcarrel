import Foundation

public struct ImportOptions: Sendable {
    public var mode: TransferMode = .move
    /// The books are catalogued where their files are: nothing is moved, copied or
    /// written. Each is kept outside the library until it is brought in
    /// (`bringIntoLibrary`). `mode` is not used then.
    public var leavesInPlace = false

    public init(mode: TransferMode = .move, leavesInPlace: Bool = false) {
        self.mode = mode
        self.leavesInPlace = leavesInPlace
    }
}

public enum ImportTarget: Equatable, Sendable {
    case newBook
    /// Add the candidate's files to a book already in the library.
    case existing(bookId: Int64)
    /// A new book that is another edition of one already in the library: the same
    /// book in another language, read by someone else, or as a dramatisation. It is
    /// an entry of its own, tied to that book as one work, and where the two share a
    /// title each is filed in a folder that says what sets it apart.
    case edition(of: Int64)
    /// A better copy of a book already in the library: the candidate's audio takes
    /// the place of the audio that book has. The book keeps its entry, and with it
    /// its highlights, series, tags and read status; its other files are untouched.
    /// The audio it had goes to the Trash once the new audio is safely in.
    case replacingAudio(of: Int64)
    /// The same for the book's ebook: the candidate's ebook takes the place of the
    /// ebook files that book has (an EPUB where there was a MOBI, or a better copy of
    /// the same kind). Its audio and its other files are untouched.
    case replacingEbook(of: Int64)
    /// Both at once, for a copy that brings better audio and a better ebook.
    case replacingAudioAndEbook(of: Int64)

    /// The book whose files the candidate replaces and which kinds of them; nil for a
    /// target that replaces nothing.
    var replacement: (bookId: Int64, roles: [FileRole])? {
        switch self {
        case .replacingAudio(let id): (id, [.audio])
        case .replacingEbook(let id): (id, [.ebook])
        case .replacingAudioAndEbook(let id): (id, [.audio, .ebook])
        case .newBook, .existing, .edition: nil
        }
    }
}

/// One reviewed candidate, ready to import.
public struct ImportItem: Sendable {
    public var candidate: CandidateBook
    public var target: ImportTarget
    /// `.keep` uses the cover found in the files; `.set` overrides it.
    public var cover: CoverChange

    public init(candidate: CandidateBook, target: ImportTarget = .newBook, cover: CoverChange = .keep) {
        self.candidate = candidate
        self.target = target
        self.cover = cover
    }
}

public struct FileProblem: Equatable, Sendable {
    /// File name only.
    public var file: String
    public var reason: String
    /// True when the file was written as asked, and this is only something to know about it.
    public var isNote: Bool

    public init(file: String, reason: String, isNote: Bool = false) {
        self.file = file
        self.reason = reason
        self.isNote = isNote
    }
}

public enum ImportOutcome: Equatable, Sendable {
    /// Filed in the library.
    case imported(bookId: Int64, fileProblems: [FileProblem])
    /// Catalogued but left where it was, because it has no usable title or author.
    case needsAttention(bookId: Int64)
    /// Nothing changed for this item.
    case failed(reason: String)
}

public struct ImportResult: Equatable, Sendable {
    /// One per item, in order.
    public var outcomes: [ImportOutcome]

    public init(outcomes: [ImportOutcome]) {
        self.outcomes = outcomes
    }
}

/// A full replacement of a book's editable values.
public struct BookEdit: Sendable {
    public var bookId: Int64
    /// `durationSeconds` and `pageCount` are ignored: they describe the files.
    public var metadata: BookMetadata
    public var cover: CoverChange
    public var tags: [String]
    public var rating: Int
    /// Whether the audiobook is unabridged, abridged or a dramatisation; nil for not
    /// known. Saved in the catalogue only: it is never written into a file.
    public var editionKind: EditionKindNote?
    /// What the book's folder says after its title to tell it from another edition
    /// (`Book.editionSuffix`). Changing it re-files the book; no file's tags change.
    public var editionSuffix: String?
    /// The book's values for the owner's own fields, each under its field's number.
    /// Saved in the catalogue only: none is ever written into a file.
    public var customValues: [String: JSONValue]
    /// The book's audio files by their rows' ids, each once, in the order they are to have
    /// as its parts. The files are numbered and named in it. Nil leaves the order as it is.
    public var audioOrder: [Int64]?

    /// Starts from the book's current values, so a caller changes only what it means to.
    public init(book: Book, cover: CoverChange = .keep) {
        // A book that was never saved has no id; 0 is never one, so such an edit fails.
        self.bookId = book.id ?? 0
        self.metadata = book.metadata
        self.cover = cover
        self.tags = book.tags
        self.rating = book.rating
        self.editionKind = book.editionKind
        self.editionSuffix = book.editionSuffix
        self.customValues = book.customValues
    }
}

/// What lookups found for one book, for working out what kind of edition it is.
public struct EditionCheck: Sendable {
    public var bookId: Int64
    /// What a lookup for the book found, best first; empty when nothing was looked up.
    public var results: [LookupCandidate]

    public init(bookId: Int64, results: [LookupCandidate]) {
        self.bookId = bookId
        self.results = results
    }
}

/// What a check of one book's edition came to.
public struct EditionCheckOutcome: Equatable, Sendable {
    public var bookId: Int64
    /// What the book has now, changed or not.
    public var kind: EditionKindNote?
    /// Whether the check changed it.
    public var changed: Bool
    /// Said when the check reached no verdict of its own and there is a reason worth giving.
    public var remark: String?

    public init(bookId: Int64, kind: EditionKindNote?, changed: Bool, remark: String? = nil) {
        self.bookId = bookId
        self.kind = kind
        self.changed = changed
        self.remark = remark
    }
}

/// What a book's own files say that bears on which edition it is.
public struct EditionEvidence: Equatable, Sendable {
    /// The measured length of the audio files; nil when the book has none, or when the
    /// length of any of them could not be measured and so cannot be relied on.
    public var audioSeconds: Double?
    /// Whether the audio files' names are numbered with gaps.
    public var partsAppearMissing: Bool
    /// What the files' tags and names say; nil when they say nothing.
    public var stated: EditionKindNote?

    public init(audioSeconds: Double? = nil, partsAppearMissing: Bool = false, stated: EditionKindNote? = nil) {
        self.audioSeconds = audioSeconds
        self.partsAppearMissing = partsAppearMissing
        self.stated = stated
    }
}

public enum SaveOutcome: Equatable, Sendable {
    case saved(bookId: Int64, refiled: Bool, appOnlyFields: Set<MetadataField>, fileProblems: [FileProblem])
    /// Nothing changed for this book.
    case failed(bookId: Int64, reason: String)
}

/// A book folder left in the library's hidden folder by an interrupted change of
/// folder layout.
public struct StrandedFolder: Equatable, Sendable {
    /// Where the folder is now.
    public var url: URL
    /// Where it was before the change, relative to the library; nil when that is not known.
    public var belongsAt: String?
    /// Where the change was moving it, relative to the library; nil when not known.
    public var wasMovingTo: String?

    public init(url: URL, belongsAt: String? = nil, wasMovingTo: String? = nil) {
        self.url = url
        self.belongsAt = belongsAt
        self.wasMovingTo = wasMovingTo
    }
}

/// What the launch-time check found.
public struct ReconcileReport: Equatable, Sendable {
    /// Books with at least one file missing, now flagged needs-attention.
    public var booksWithMissingFiles: [Int64]
    /// Books that were flagged only because files were missing, and are whole again.
    public var booksRecovered: [Int64]
    /// Supported book files inside the library that no book refers to.
    public var untrackedFiles: [URL]
    /// Hidden working copies left by an interrupted tag write, now deleted.
    public var removedWorkingCopies: Int
    /// Files left under a temporary name by an interrupted move. Never deleted.
    public var strandedFiles: [URL]
    /// Hidden working copies left by a mend or a re-encode of an audio file, that may hold
    /// what no file beside them does. Never deleted.
    public var mendCopies: [URL] = []
    /// Those that are not needed: every audio file of their type that the catalogue has in
    /// their folder is at its name. Never deleted either.
    public var mendCopiesNotNeeded: [URL] = []
    /// How many working copies of an interrupted mend were moved to the Trash. Those on a
    /// volume that has none were deleted, and are among `removedWorkingCopies`.
    public var mendCopiesTrashed = 0
    /// Files as they were before they were re-encoded, left beside the new ones under a name
    /// with `.before-bookmend.` in it: the Trash would not take one, the re-encode was cut
    /// short, or the book's own file was changed meanwhile. They are no part of any book, and never deleted or taken in.
    public var reencodeOriginals: [URL] = []
    /// How many files whose re-encode was cut short were recorded now, as they are after it.
    public var reencodesRecorded = 0
    /// Book folders left set aside by a change of folder layout that was interrupted.
    /// Never deleted, and no book in the catalogue points at them.
    public var strandedFolders: [StrandedFolder] = []
    /// True when a change of folder layout had been cut short and this check put every
    /// folder back where it was before the change. Said once: the library is in order.
    public var recoveredLayoutChange = false
    /// Set when a change of folder layout had been cut short and the library could not
    /// be put right: why, as a sentence. The folders in the way are among
    /// `strandedFolders`. Nothing was moved or deleted; every operation that changes
    /// the library is refused until a later check succeeds.
    public var layoutChangeProblem: String?
    /// True when a merge of entries had been cut short and this check put every file
    /// back where and as it was before the merge. Said once: the library is in order.
    public var recoveredMerge = false
    /// Set when a merge of entries had been cut short and the library could not be put
    /// right: why, as a sentence. The files in the way are `mergeFilesOutOfPlace`.
    /// Nothing was deleted; every operation that changes the library is refused until
    /// a later check succeeds.
    public var mergeProblem: String?
    /// The files that stopped an interrupted merge being put right. Never deleted.
    public var mergeFilesOutOfPlace: [URL] = []
    /// True when a mend of audio files had been cut short and this check put the files
    /// back as they were. Said once.
    public var recoveredMend = false
    /// The files of such a mend that can never be put back as they were (one has changed
    /// since, or what would undo its mend is unusable). Each was left as it is.
    public var mendFilesLeft: [URL] = []
    /// Set when a mend of audio files had been cut short and a file of it could not be put
    /// back yet: why, as a sentence. The files are `mendFilesOutOfReach`. Every operation
    /// that changes the library is refused until a later check succeeds.
    public var mendProblem: String?
    /// The files that stopped an interrupted mend being put right.
    public var mendFilesOutOfReach: [URL] = []
    /// The title of a book whose parts were being put in order when that was cut short, and
    /// whose files are now all as they were before: the order was not changed. Said once.
    public var partsOrderPutBack: String?
    /// Set when the files of such a book could not be put back: why, as a sentence. The files
    /// are `partsOrderFiles`. Every operation that changes the library is refused until a
    /// later check succeeds.
    public var partsOrderProblem: String?
    /// The files that stopped it being put right, each where it is now. None was moved.
    public var partsOrderFiles: [URL] = []
    /// How many books had files moved by a save (or a change of a file's role) that was cut
    /// short, and have them back where the catalogue has them. Said once.
    public var savePutBack = 0
    /// The titles of books whose files such a save moved and that could not be put back yet. It is
    /// tried again before the next change and at the next check.
    public var saveWaiting: [String] = []
    /// The titles of books whose files took each other's names in such a save, where it can no
    /// longer be told which is which. Said once.
    public var saveUnsure: [String] = []
    /// The label of an operation whose Undo had been cut short, and is now finished. Said once.
    public var undoFinished: String?
    /// Why such an Undo could not be finished yet, as a sentence.
    public var undoProblem: String?
    /// Whether choosing Undo may then finish it.
    public var undoCanTryAgain = false
    /// The name of another Mac that is changing this library now. Nothing was checked, put
    /// right or deleted then.
    public var inUseBy: String?
    /// Books whose recorded length was wrong because an MP3 of theirs states the wrong
    /// length, now corrected to the measured one.
    public var correctedLengths: Int
    /// MP3 files found, by this check, to state a length they do not have: they were not
    /// recorded as such before.
    public var filesWithWrongLength: Int
    /// Books whose audio was not looked at because a file of it is kept elsewhere (in
    /// iCloud, say) and not on this Mac. They are not missing, and nothing was fetched.
    public var booksKeptElsewhere = 0
    /// Books whose description was only a shop's mark ("… Purchased from Libro.fm."),
    /// taken from their files by an earlier version: the description has been cleared
    /// and the book marked as bought there.
    public var shopNotesCleared = 0

    public init(
        booksWithMissingFiles: [Int64] = [], booksRecovered: [Int64] = [], untrackedFiles: [URL] = [],
        removedWorkingCopies: Int = 0, strandedFiles: [URL] = [], correctedLengths: Int = 0,
        filesWithWrongLength: Int = 0
    ) {
        self.correctedLengths = correctedLengths
        self.filesWithWrongLength = filesWithWrongLength
        self.booksWithMissingFiles = booksWithMissingFiles
        self.booksRecovered = booksRecovered
        self.untrackedFiles = untrackedFiles
        self.removedWorkingCopies = removedWorkingCopies
        self.strandedFiles = strandedFiles
    }
}

/// What became of a book added as owned elsewhere (`LibraryService.addExternalBook`).
public enum ExternalBookOutcome: Equatable, Sendable {
    case added(bookId: Int64)
    /// The library already had this book; it now carries the copy too.
    case markedExisting(bookId: Int64)
    /// The library already had this book, and it was already marked as owned there in
    /// that form. Only what its copy lacked (an item ID, a store) was filled in.
    case alreadyMarked(bookId: Int64)
}

public enum LibraryError: Error, Equatable {
    case bookNotFound(Int64)
    case fileNotFound(Int64)
    /// The file's format cannot have that role.
    case invalidRole
    /// A name was needed and none was given.
    case invalidName
    case nothingToUndo
    /// Undo could not put files back. Nothing was changed: not the files, not the tags
    /// inside them, not the database. Safe to retry once the obstacle is gone.
    case undoBlocked(String)
    /// Undo put some of the files a mend changed back as they were, and could not put the
    /// rest back yet: why. The operation is kept, and the call can simply be made again
    /// once the obstacle is gone.
    case undoUnfinished(String)
    /// Undo moved some of the files back and not all, now or at an earlier attempt: why. The
    /// operation is kept. With `canTryAgain` the call can be made again once the obstacle is
    /// gone; without, it would come to the same, and the reason says what can be done.
    case undoCutShort(String, canTryAgain: Bool)
    /// An operation could not be committed (`cause`), and when its file moves were
    /// reversed some files could not be put back. `stranded` names each file still in the
    /// library and where it came from, as "<where it is> (from <where it was>)". Nothing
    /// in the database refers to them.
    case rollbackIncomplete(cause: String, stranded: [String])
    /// A missing file could not be replaced by the chosen one. The text says why.
    /// Nothing was changed.
    case cannotLocate(String)
    /// A book with no files must be owned somewhere: the change would leave an empty entry.
    /// Nothing was changed.
    case wouldLeaveNothing
    /// The details given for a book cannot be used. The text says why, in plain words.
    /// Nothing was changed.
    case invalidDetails(String)
    /// The folder layout could not be changed because one book's folder could not be
    /// moved: `book` names it (its title in quotation marks, or "a book") and `reason`
    /// says why. Every folder already moved was put back; nothing was changed.
    case layoutChangeFailed(book: String, reason: String)
    /// A change of folder layout was cut short (by a crash or a loss of power) and the
    /// library has not been put right yet: folders may not be where the catalogue
    /// says. Nothing was changed. `recoverInterruptedLayoutChange`, which the launch
    /// check calls, puts it right or says why it cannot.
    case layoutChangeInterrupted
    /// The folder the books are in cannot be reached: the drive it is on is not
    /// connected. Nothing was changed.
    case booksNotReachable
    /// This file of a book cannot be reached now, though its library may be: the drive it is
    /// on is not connected. Nothing was changed.
    case filesNotReachable(String)
    /// VoxCarrel on another Mac, which this names, is changing the library now. Nothing was
    /// changed.
    case libraryInUse(String)
    /// Entries could not be merged as asked: why. Nothing was changed.
    case mergeRefused(MergeBlocker)
    /// A merge of entries was cut short (by a crash or a loss of power) and the library
    /// has not been put right yet: files may not be where the catalogue says. Nothing
    /// was changed. `recoverInterruptedMerge`, which the launch check calls, puts it
    /// right or says why it cannot.
    case mergeInterrupted
    /// A mend of audio files was cut short (by a crash or a loss of power) and the library
    /// has not been put right yet: files may be mended that the catalogue does not know
    /// of. Nothing was changed. `recoverInterruptedMend`, which the launch check calls,
    /// puts it right or says why it cannot.
    case mendInterrupted
    /// Putting the parts of a book in order was cut short (by a crash, a loss of power or a
    /// drive that went) and has not been put right yet: files may be at each other's names.
    /// Nothing was changed. `recoverInterruptedPartsOrder`, which the launch check calls,
    /// puts it right or says why it cannot.
    case partsOrderInterrupted
}
