import Foundation
import GRDB

/// The library catalogue: a SQLite database inside the library folder.
public final class LibraryStore: Sendable {
    public static let databaseFileName = "VoxCarrel.sqlite"

    /// The library folder in canonical form (`LibraryLayout.canonicalFolder`): however the
    /// folder was named when the store was opened, every path the library builds or
    /// stores starts from this one spelling.
    public let libraryRoot: URL
    /// The folder the catalogue is in when it is kept apart from the books; nil when
    /// it is inside `libraryRoot`.
    public let catalogueHome: URL?
    let dbQueue: DatabaseQueue

    /// Opens (creating if needed) the catalogue inside `libraryRoot`.
    ///
    /// A catalogue an earlier version left, with books in it, is copied beside itself
    /// before its genres are converted (`copyBeforeGenresName`): an earlier version
    /// cannot read a converted one. When the copy cannot be made,
    /// `LibraryStoreError.copyBeforeGenresFailed` is thrown and the catalogue is as it was.
    public init(libraryRoot: URL) throws {
        let opened = try Self.open(libraryRoot, today: Date(), copyBeforeGenres: LibraryStore.copyWhole)
        self.libraryRoot = opened.root
        catalogueHome = nil
        dbQueue = opened.queue
    }

    /// Opens the catalogue of the library whose books are in `libraryRoot`, kept apart
    /// from them in `home`. The books' folder is not created and not written to: it
    /// may be on a drive that is not there now.
    public init(libraryRoot: URL, catalogueIn home: URL) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: home.appendingPathComponent(Self.databaseFileName).path, configuration: Self.writing)
        try Self.migrator.migrate(queue)
        try Self.keepStatusesOneZeroReads(queue)
        self.libraryRoot = LibraryLayout.canonicalFolder(libraryRoot)
        catalogueHome = home
        dbQueue = queue
    }

    /// Opens the library whose books are in `libraryRoot` wherever its catalogue is:
    /// inside that folder, or apart from it under `libraries` (`CatalogueHome`).
    public static func opening(_ libraryRoot: URL, libraries: URL = CatalogueHome.standardFolder) throws -> LibraryStore {
        if let home = CatalogueHome.find(forRoot: libraryRoot, in: libraries) {
            return try LibraryStore(libraryRoot: libraryRoot, catalogueIn: home)
        }
        return try LibraryStore(libraryRoot: libraryRoot)
    }

    /// Whether the folder the books are in can be reached now: false while the drive
    /// it is on is disconnected.
    public var booksAreReachable: Bool {
        // A drive that is mounted and does not answer is away, and is not waited for.
        guard DriveProbe.shared.answers(libraryRoot) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: libraryRoot.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// As `init(libraryRoot:)`. `today` dates the copy; `copyBeforeGenres` makes it, given
    /// the open catalogue and the path to copy it to. Both are test seams.
    init(
        libraryRoot: URL, today: Date = Date(),
        copyBeforeGenres: (Database, String) throws -> Void = LibraryStore.copyWhole
    ) throws {
        let opened = try Self.open(libraryRoot, today: today, copyBeforeGenres: copyBeforeGenres)
        self.libraryRoot = opened.root
        catalogueHome = nil
        dbQueue = opened.queue
    }

    /// Opens the catalogue inside `libraryRoot` for reading only: nothing is created,
    /// nothing is brought up to date, and nothing can be written through this store.
    /// For a program that looks at a library while the app that owns it may be running.
    ///
    /// - Throws: `LibraryStoreError.noCatalogue` when the folder holds none;
    ///   `LibraryStoreError.catalogueNeedsOpening` when the catalogue was left by an
    ///   earlier version and has not been opened by this one, so its tables are not
    ///   the ones this code reads.
    ///
    /// `libraries`: where catalogues kept apart from their books are looked for.
    public init(readingOnly libraryRoot: URL, libraries: URL = CatalogueHome.standardFolder) throws {
        let root = LibraryLayout.canonicalFolder(libraryRoot)
        let home = CatalogueHome.find(forRoot: libraryRoot, in: libraries)
        let file = (home ?? root).appendingPathComponent(Self.databaseFileName)
        guard FileManager.default.fileExists(atPath: file.path) else { throw LibraryStoreError.noCatalogue }
        let queue = try Self.openForReading(file)
        guard try queue.read({ db in try Self.migrator.hasCompletedMigrations(db) }) else {
            throw LibraryStoreError.catalogueNeedsOpening
        }
        self.libraryRoot = root
        catalogueHome = home
        dbQueue = queue
    }

    /// A catalogue opened and brought up to date, with the folder it is in.
    private struct Opened {
        var root: URL
        var queue: DatabaseQueue
    }

    private static func open(
        _ libraryRoot: URL, today: Date, copyBeforeGenres: (Database, String) throws -> Void
    ) throws -> Opened {
        // A folder on a drive that is not connected is not made: it would be a folder
        // on this Mac's own disk in the place where the drive is mounted.
        if let drive = Self.unmountedDrive(of: libraryRoot) { throw LibraryStoreError.driveNotConnected(drive) }
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let root = LibraryLayout.canonicalFolder(libraryRoot)
        let queue = try DatabaseQueue(path: root.appendingPathComponent(Self.databaseFileName).path, configuration: Self.writing)
        try keepCopyBeforeGenres(of: queue, in: root, today: today, copy: copyBeforeGenres)
        try migrator.migrate(queue)
        try keepStatusesOneZeroReads(queue)
        return Opened(root: root, queue: queue)
    }

    /// A book an earlier 1.1 build has written as "didNotFinish" since the library was
    /// last opened is put again in words 1.0 can read: on every opening, not once.
    static func keepStatusesOneZeroReads(_ queue: DatabaseQueue) throws {
        try queue.write { db in
            try db.execute(sql: "UPDATE book SET readStatus = 'inProgress', gaveUp = 1 WHERE readStatus = 'didNotFinish'")
        }
    }

    /// Opens a catalogue to be read and never written. Where the file can be written, it
    /// is opened as a writer is and refuses writes itself: a catalogue opened read-only
    /// holds its lock so that a writer in the same app cannot take its own, and fails as
    /// though the disk could not be written (a player's bookmark kept while the player
    /// asked for its list, 9 Dec). Elsewhere, on a disk that cannot be written, it is
    /// opened read-only.
    static func openForReading(_ file: URL) throws -> DatabaseQueue {
        var configuration = Configuration()
        // The app may be writing: wait a little for it instead of failing at once.
        configuration.busyMode = .timeout(5)
        configuration.prepareDatabase { db in
            db.add(function: SeriesName.sqlFunction)
            db.add(function: GenreName.sqlFunction)
        }
        if FileManager.default.isWritableFile(atPath: file.path) {
            var reading = configuration
            reading.prepareDatabase { db in db.add(transactionObserver: RefusesWrites(), extent: .databaseLifetime) }
            return try DatabaseQueue(path: file.path, configuration: reading)
        }
        configuration.readonly = true
        return try DatabaseQueue(path: file.path, configuration: configuration)
    }

    /// How the library's own store opens its catalogue. What serves the library to other
    /// devices reads it from another connection at the same time; a write begun while
    /// such a read is under way waits for it, rather than failing at once as though the
    /// library could not be written (a player's bookmark kept while the player asked for
    /// its list, 9 Dec).
    static var writing: Configuration {
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        configuration.prepareDatabase { db in
            db.add(function: SeriesName.sqlFunction)
            db.add(function: GenreName.sqlFunction)
        }
        return configuration
    }

    /// The name of the drive a folder is on, when the folder is under `/Volumes` and
    /// no drive of that name is mounted; nil otherwise.
    static func unmountedDrive(of folder: URL) -> String? {
        let parts = folder.standardizedFileURL.pathComponents
        guard parts.count >= 3, parts[0] == "/", parts[1] == "Volumes" else { return nil }
        var isDirectory: ObjCBool = false
        let mounted = FileManager.default.fileExists(atPath: "/Volumes/" + parts[2], isDirectory: &isDirectory) && isDirectory.boolValue
        return mounted ? nil : parts[2]
    }

    // MARK: The copy kept before genres are converted

    /// The migration that gives books several genres.
    static let genresMigration = "v12"

    /// Copies a catalogue that has books and has not had its genres converted, beside
    /// itself. A new catalogue, one with no books and one already converted get none.
    private static func keepCopyBeforeGenres(
        of queue: DatabaseQueue, in root: URL, today: Date, copy: (Database, String) throws -> Void
    ) throws {
        let isDue = try queue.read { db -> Bool in
            guard try db.tableExists("grdb_migrations"), try db.tableExists("book") else { return false }
            let applied = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
            guard !applied.contains(genresMigration) else { return false }
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book") ?? 0 > 0
        }
        guard isDue else { return }

        let target = freeCopyBeforeGenres(
            in: root, on: today, listing: try? FileManager.default.contentsOfDirectory(atPath: root.path))
        do {
            // Not in a transaction: the database will not copy itself inside one.
            try queue.writeWithoutTransaction { db in try copy(db, target.path) }
        } catch {
            // Whatever was begun is not a copy.
            try? FileManager.default.removeItem(at: target)
            throw LibraryStoreError.copyBeforeGenresFailed(target.lastPathComponent)
        }
    }

    /// Where the copy goes: a name in the library folder that no file has. The folder's
    /// `listing` says which names are taken; when it could not be had, or missed one,
    /// each name is looked for on disk, so that a copy that fails and is cleared away
    /// can never be an earlier copy.
    static func freeCopyBeforeGenres(in root: URL, on today: Date, listing: [String]?) -> URL {
        var taken = listing ?? []
        while true {
            let name = copyBeforeGenresName(on: today, taken: taken)
            let url = root.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return url }
            taken.append(name)
        }
    }

    /// The copy as the database itself makes it: one whole, consistent file, whatever
    /// the catalogue has waiting in files beside it. Nothing is ever replaced.
    static func copyWhole(_ db: Database, to path: String) throws {
        try db.execute(sql: "VACUUM INTO ?", arguments: [path])
    }

    /// The name of the copy made on `today`: "VoxCarrel before genres 2026-11-24.sqlite",
    /// or with " 2", " 3"… before the extension when `taken` (the names in the library
    /// folder) holds that name already, in any capitalisation.
    static func copyBeforeGenresName(on today: Date, taken: [String]) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        let stem = "VoxCarrel before genres \(format.string(from: today))"
        let used = Set(taken.map { $0.lowercased() })
        var name = "\(stem).sqlite"
        var number = 2
        while used.contains(name.lowercased()) {
            name = "\(stem) \(number).sqlite"
            number += 1
        }
        return name
    }

    /// Whether an error came from the database itself (it could not be opened, read or
    /// written), as against one of the library's own errors. Such an error's text is
    /// written for programmers and should not be shown as it is.
    public static func isDatabaseError(_ error: Error) -> Bool {
        error is DatabaseError
    }

    /// What kind of trouble an error of the database itself is, so that it can be said
    /// truthfully; nil for an error that is not the database's.
    public static func databaseProblem(_ error: Error) -> DatabaseProblem? {
        guard let error = error as? DatabaseError else { return nil }
        switch error.resultCode {
        case .SQLITE_BUSY, .SQLITE_LOCKED: return .inUse
        case .SQLITE_READONLY, .SQLITE_CANTOPEN, .SQLITE_IOERR, .SQLITE_FULL, .SQLITE_PERM, .SQLITE_AUTH:
            return .notReached
        case .SQLITE_CORRUPT, .SQLITE_NOTADB, .SQLITE_FORMAT: return .damaged
        default: return .refused
        }
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "book") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("subtitle", .text)
                t.column("authors", .text).notNull()
                t.column("narrators", .text).notNull()
                t.column("series", .text)
                t.column("seriesNumber", .text)
                t.column("genre", .text)
                t.column("year", .integer)
                t.column("publisher", .text)
                t.column("summary", .text)
                t.column("language", .text)
                t.column("isbn", .text)
                t.column("asin", .text)
                t.column("durationSeconds", .double)
                t.column("pageCount", .integer)
                t.column("tags", .text).notNull()
                t.column("rating", .integer).notNull()
                t.column("folderPath", .text)
                t.column("needsAttention", .boolean).notNull()
                t.column("dateAdded", .datetime).notNull()
                t.column("readStatus", .text).notNull()
                t.column("dateStarted", .datetime)
                t.column("dateFinished", .datetime)
            }
            try db.create(table: "bookFile") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bookId", .integer).notNull().indexed()
                    .references("book", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.column("format", .text).notNull()
                t.column("role", .text).notNull()
                t.column("position", .integer).notNull()
            }
            try db.create(table: "collection") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique()
            }
            try db.create(table: "collectionBook") { t in
                t.column("collectionId", .integer).notNull()
                    .references("collection", onDelete: .cascade)
                t.column("bookId", .integer).notNull()
                    .references("book", onDelete: .cascade)
                t.primaryKey(["collectionId", "bookId"])
            }
            try db.create(table: "operationBatch") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("label", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "operationMove") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("batchId", .integer).notNull().indexed()
                    .references("operationBatch", onDelete: .cascade)
                t.column("fromPath", .text).notNull()
                t.column("toPath", .text).notNull()
                t.column("wasCopy", .boolean).notNull()
            }
            try db.create(virtualTable: "bookSearch", using: FTS5()) { t in
                t.synchronize(withTable: "book")
                t.column("title")
                t.column("authors")
                t.column("narrators")
                t.column("series")
                t.column("tags")
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "book") { t in
                t.add(column: "appOnlyFields", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "bookFile") { t in
                t.add(column: "writeProblem", .text)
            }
            try db.alter(table: "operationBatch") { t in
                t.add(column: "snapshot", .blob)
            }
        }
        migrator.registerMigration("v3") { db in
            try db.alter(table: "bookFile") { t in
                t.add(column: "originalName", .text)
            }
        }
        migrator.registerMigration("v4") { db in
            try db.alter(table: "book") { t in
                t.add(column: "externalCopies", .text).notNull().defaults(to: "[]")
            }
        }
        migrator.registerMigration("v5") { db in
            try db.alter(table: "bookFile") { t in
                t.add(column: "lengthProblem", .text)
            }
        }
        migrator.registerMigration("v6") { db in
            try db.alter(table: "bookFile") { t in
                t.add(column: "lengthUnmeasured", .text)
            }
            // Facts about the library as a whole: what has been done to it once.
            try db.create(table: "libraryNote") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v7") { db in
            try db.alter(table: "book") { t in
                t.add(column: "editionKind", .text)
                t.add(column: "partsAppearMissing", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v8") { db in
            // Folders watched for books that arrive. Paths are this Mac's.
            try db.create(table: "watchFolder") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("path", .text).notNull().unique()
                t.column("mode", .text).notNull()
                t.column("isEnabled", .boolean).notNull()
                t.column("includesPDFs", .boolean).notNull()
                t.column("addedAt", .double).notNull()
            }
            // The ledger: files under a watch folder that are not to be offered.
            try db.create(table: "inboxEntry") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("folderId", .integer).notNull()
                    .references("watchFolder", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.column("size", .integer).notNull()
                t.column("modifiedAt", .double).notNull()
                t.column("state", .text).notNull()
                    .check { ["baseline", "dismissed", "imported"].contains($0) }
                t.uniqueKey(["folderId", "path"])
            }
        }
        migrator.registerMigration("v9") { db in
            // A series of the library, tied to the series Audible lists it as.
            try db.create(table: "seriesLink") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("seriesKey", .text).notNull().unique()
                t.column("seriesName", .text).notNull()
                t.column("audibleSeriesId", .text).notNull()
                t.column("audibleSeriesTitle", .text).notNull()
                t.column("store", .text).notNull()
                t.column("checkedAt", .double).notNull()
            }
            // Audible's list of that series: one row for each book of it, in series order.
            try db.create(table: "seriesEntry") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("linkId", .integer).notNull().indexed()
                    .references("seriesLink", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("number", .text)
                t.column("sort", .double).notNull()
                t.column("title", .text).notNull()
                t.column("asins", .text).notNull()
                t.column("titles", .text).notNull()
                t.column("authors", .text).notNull()
                t.column("narrators", .text).notNull()
                t.column("minutes", .integer)
                t.column("isAbridged", .boolean)
                t.column("releaseDate", .double)
                t.column("isHidden", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v10") { db in
            // What the owner has chosen for the library as a whole. A key that is absent
            // has its default.
            try db.create(table: "librarySetting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v11") { db in
            // Each sending of a book to the phone, with what was sent as JSON. A book
            // that is removed takes its rows with it.
            try db.create(table: "sentRecord") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bookId", .integer).notNull().indexed()
                    .references("book", onDelete: .cascade)
                t.column("sentAt", .double).notNull()
                t.column("method", .text).notNull()
                t.column("fingerprint", .text).notNull()
            }
        }
        migrator.registerMigration("v12") { db in
            try Self.giveBooksSeveralGenres(db)
        }
        migrator.registerMigration("v13") { db in
            try db.alter(table: "bookFile") { t in
                t.add(column: "arrivedPrint", .text)
            }
            try db.create(index: "bookFile_on_arrivedPrint", on: "bookFile", columns: ["arrivedPrint"])
        }
        migrator.registerMigration("v14") { db in
            try db.alter(table: "bookFile") { t in
                t.add(column: "contentPrint", .text)
            }
        }
        migrator.registerMigration("v15") { db in
            try db.create(table: "smartShelf") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                // The conditions and whether all must be met, as JSON.
                t.column("rule", .text).notNull()
                t.column("position", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "upNext") { t in
                t.column("bookId", .integer).primaryKey().references("book", onDelete: .cascade)
                t.column("position", .integer).notNull()
            }
            for (index, shelf) in SmartShelf.starters.enumerated() {
                try db.execute(
                    sql: "INSERT INTO smartShelf (name, rule, position) VALUES (?, ?, ?)",
                    arguments: [shelf.name, try Self.ruleText(of: shelf), index])
            }
        }
        migrator.registerMigration("v16") { db in
            try db.create(table: "highlight") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bookId", .integer).notNull().indexed().references("book", onDelete: .cascade)
                // Where it came from ("readwise", "audible", "own") and what it is called there.
                t.column("source", .text).notNull()
                t.column("sourceId", .text).notNull()
                t.column("text", .text).notNull()
                t.column("note", .text)
                // Where in the book: a number and what it counts.
                t.column("location", .double)
                t.column("endLocation", .double)
                t.column("locationKind", .text)
                t.column("madeAt", .datetime)
                t.column("colour", .text)
                t.column("link", .text)
                t.column("isFavourite", .boolean).notNull().defaults(to: false)
                t.column("tags", .text).notNull().defaults(to: "[]")
                t.uniqueKey(["source", "sourceId"])
            }
        }
        migrator.registerMigration("v17") { db in
            // The other places one highlight came from, besides the one it is kept under.
            try db.create(table: "highlightOrigin") { t in
                t.column("highlightId", .integer).notNull().indexed().references("highlight", onDelete: .cascade)
                t.column("source", .text).notNull()
                t.column("sourceId", .text).notNull()
                t.primaryKey(["source", "sourceId"])
            }
        }
        migrator.registerMigration("v18") { db in
            // Books the owner keeps out of sight.
            try db.alter(table: "book") { t in
                t.add(column: "isHidden", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v19") { db in
            // A file read through and found to state its length rightly, as it was then.
            try db.alter(table: "bookFile") { t in
                t.add(column: "lengthMeasured", .text)
            }
        }
        migrator.registerMigration("v20") { db in
            // The words in a book's ebook, once counted.
            try db.alter(table: "book") { t in
                t.add(column: "wordCount", .integer)
            }
        }
        migrator.registerMigration("v26") { db in
            // A book added where its files are, and kept there: outside the library
            // folder, never moved or written to, until it is brought in.
            try db.alter(table: "book") { t in
                t.add(column: "keptOutside", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v25") { db in
            // Books whose details were changed while the drive their files are on was
            // away: the catalogue has the change, and the files are still to be given it.
            try db.create(table: "heldEdit") { t in
                t.column("bookId", .integer).notNull().primaryKey()
                t.column("coverChanged", .boolean).notNull().defaults(to: false)
                t.column("since", .datetime).notNull()
            }
        }
        migrator.registerMigration("v24") { db in
            // Books the owner has said are fine as they are, for one check of the
            // library's tidiness: they are no longer listed under it.
            try db.create(table: "tidyIgnore") { t in
                t.column("checkId", .text).notNull()
                t.column("bookId", .integer).notNull()
                t.primaryKey(["checkId", "bookId"])
            }
        }
        migrator.registerMigration("v23") { db in
            // What is added to the title in an edition's folder name to tell it from
            // another edition of the same title: "German", "read by Scott Brick".
            try db.alter(table: "book") { t in
                t.add(column: "editionSuffix", .text)
            }
        }
        migrator.registerMigration("v22") { db in
            // Which work an entry is an edition of: entries with the same key are
            // editions of one book (another language, another reading of it).
            try db.alter(table: "book") { t in
                t.add(column: "workKey", .text)
            }
        }
        migrator.registerMigration("v21") { db in
            // Whose list of a series a link holds: Audible's until now.
            try db.alter(table: "seriesLink") { t in
                t.add(column: "source", .text).notNull().defaults(to: "audible")
            }
        }
        migrator.registerMigration("v27") { db in
            // A book's tie to the owner's Hardcover library: whether it is kept in step
            // there, which book and entry it is there, and how it stood on both sides
            // when the two were last put in step. It goes when the book goes.
            try db.create(table: "hardcoverLink") { t in
                t.column("bookId", .integer).primaryKey().references("book", onDelete: .cascade)
                t.column("tracked", .boolean).notNull().defaults(to: false)
                t.column("hardcoverBookId", .integer)
                t.column("userBookId", .integer)
                t.column("editionId", .integer)
                // A `ReadStatus` raw value, the stars here, Hardcover's number for the
                // status there, and the rating there: null until the two have been in step.
                t.column("hereStatus", .text)
                t.column("hereRating", .integer)
                t.column("thereStatus", .integer)
                t.column("thereRating", .double)
                t.column("syncedAt", .datetime)
            }
        }
        migrator.registerMigration("v28") { db in
            // The fields the owner defines for the books of this library: a name, a kind
            // (text, a number, a date and so on), the choices of a field that is one of a
            // list, where it stands among the others, and the label of the calibre column
            // it was brought from, if it was.
            try db.create(table: "customField") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("options", .text).notNull().defaults(to: "[]")
                t.column("position", .integer).notNull().defaults(to: 0)
                t.column("calibreLabel", .text)
            }
            // A book's values for those fields, as JSON: each under its field's number.
            // On the book itself, so that they are saved, undone, backed up and merged
            // with it. Empty for a book that has none.
            try db.alter(table: "book") { t in
                t.add(column: "customValues", .text)
            }
        }
        migrator.registerMigration("v29") { db in
            // What has happened to each book, kept for good: when it came, where it is
            // held, when it was started and finished, what was made of it. One row an
            // event. Not tied to the book by a reference, on purpose: the history of a
            // book stays when the book has gone, and a book put back by Undo finds its
            // own again (an id is never given twice). `batchId` is the operation the
            // event was part of, so that undoing the operation takes the event with it.
            try db.create(table: "bookEvent") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bookId", .integer).notNull().indexed()
                t.column("title", .text).notNull()
                t.column("authors", .text).notNull().defaults(to: "[]")
                t.column("kind", .text).notNull()
                t.column("at", .datetime).notNull().indexed()
                t.column("basis", .text).notNull().defaults(to: "seen")
                t.column("detail", .text)
                t.column("batchId", .integer)
            }
            // What the books already say of their past: when each was added, started and
            // finished. Marked as recovered, not seen.
            for (kind, column) in [("added", "dateAdded"), ("started", "dateStarted"), ("finished", "dateFinished")] {
                try db.execute(sql: """
                    INSERT INTO bookEvent (bookId, title, authors, kind, at, basis)
                    SELECT id, title, authors, '\(kind)', \(column), 'recovered' FROM book WHERE \(column) IS NOT NULL
                    """)
            }
        }
        migrator.registerMigration("v30") { db in
            // What reading a file through found wrong with it (a file that will not
            // open, an audiobook with no chapters, an EPUB put together wrongly), as
            // JSON, with the size and date the file had then: so that a file is read
            // through once and again only when it changes. Empty for a file not yet read.
            try db.alter(table: "bookFile") { t in
                t.add(column: "checked", .text)
            }
        }
        migrator.registerMigration("v31") { db in
            try addPeople(db)
        }
        migrator.registerMigration("v32") { db in
            try addSeriesOrigins(db)
            // People and series origins were each made as v31 on their own branch, and a
            // library opened by a test build of one has v31 done without the other's
            // tables: both are made here when they are missing.
            try addPeople(db)
        }
        migrator.registerMigration("v33") { db in
            // A book given up on is kept in words 1.0 can read: in progress, marked.
            try db.alter(table: "book") { t in t.add(column: "gaveUp", .boolean).notNull().defaults(to: false) }
            try db.execute(sql: "UPDATE book SET readStatus = 'inProgress', gaveUp = 1 WHERE readStatus = 'didNotFinish'")
            // 1.0 changes the status and knows nothing of the mark: a change of status
            // that leaves the mark as it was takes it away, so that a book begun again
            // in 1.0 is not given up on again here. 1.1 writes the two together.
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS bookStatusTakesTheMark AFTER UPDATE OF readStatus ON book
                WHEN NEW.readStatus <> OLD.readStatus AND NEW.gaveUp = OLD.gaveUp AND NEW.gaveUp = 1
                BEGIN UPDATE book SET gaveUp = 0 WHERE id = NEW.id; END
                """)
        }
        migrator.registerMigration("v34") { db in
            // The time spent with each book, and which book here a book of Readwise Books is.
            try addReadingSessions(db)
        }
        migrator.registerMigration("v35") { db in
            // What Readwise Books said when it was brought in: the same is not brought in again.
            try addReadwiseTaken(db)
        }
        migrator.registerMigration("v36") { db in
            // The content prints a file had before it was mended, as a JSON list of
            // texts, newest first. Added only when it is missing: a library opened by a
            // test build of this version has the column without the migration done.
            if try !db.columns(in: "bookFile").contains(where: { $0.name == "earlierPrints" }) {
                try db.alter(table: "bookFile") { t in
                    t.add(column: "earlierPrints", .text)
                }
            }
        }
        return migrator
    }

    /// The people who use the library, made when they are not there yet. The owner is the
    /// first row; the person on a reading is a key in the history line's detail, so no
    /// existing table changes.
    private static func addPeople(_ db: Database) throws {
        guard try !db.tableExists("patron") else { return }
        try db.create(table: "patron") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("isOwner", .boolean).notNull().defaults(to: false)
            t.column("isRemoved", .boolean).notNull().defaults(to: false)
            // Null: every book. Otherwise JSON, {"collections":[ids],"shelves":[ids]}.
            t.column("offer", .text)
        }
        try db.execute(sql: "INSERT INTO patron (name, isOwner) VALUES ('Me', 1)")
        // Another person's marks and bookmarks, kept apart from the owner's highlights.
        try db.create(table: "patronMark") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("patronId", .integer).notNull().indexed()
            t.column("bookId", .integer).notNull().indexed().references("book", onDelete: .cascade)
            t.column("source", .text).notNull()
            t.column("sourceId", .text).notNull()
            t.column("text", .text).notNull().defaults(to: "")
            t.column("note", .text)
            t.column("location", .double)
            t.column("endLocation", .double)
            t.column("locationKind", .text)
            t.column("madeAt", .datetime)
            t.column("tags", .text).notNull().defaults(to: "[]")
            t.uniqueKey(["patronId", "source", "sourceId"])
        }
    }

    /// Where each series' list came from, and the ISBNs a source gives for its entries,
    /// added when they are not there yet.
    private static func addSeriesOrigins(_ db: Database) throws {
        guard try !db.columns(in: "seriesLink").contains(where: { $0.name == "origin" }) else { return }
        // How a series' list came to be its list: from the first source that could be
        // asked, from one the owner chose, or from a later one when an earlier was
        // passed over, and then which was passed and why. A list that was not
        // Audible's was asked for by the owner, or stood in for Audible having none:
        // it stays with its source.
        try db.alter(table: "seriesLink") { t in
            t.add(column: "origin", .text).notNull().defaults(to: "first")
            t.add(column: "fellFrom", .text)
        }
        try db.execute(sql: "UPDATE seriesLink SET origin = 'chosen' WHERE source <> 'audible'")
        // The ISBNs a source gives for an entry's editions, as a JSON list.
        try db.alter(table: "seriesEntry") { t in
            t.add(column: "isbns", .text).notNull().defaults(to: "[]")
        }
    }

    /// The change to a book having several genres. Each book's one genre text becomes
    /// its source wording, and the mapping gives its genres; the text is also recorded
    /// as the tag its files hold, which it was. The library's list of genres is made:
    /// the built-in ones, and one of the owner's own in Other for each name the mapping
    /// did not know. No file is read or written.
    private static func giveBooksSeveralGenres(_ db: Database) throws {
        try db.create(table: "genre") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull().unique().collate(.nocase)
            // A `GenreGroup` raw value.
            t.column("genreGroup", .text).notNull()
            // The name the app ships the genre under; null for one of the owner's own.
            t.column("builtInName", .text)
            t.column("isHidden", .boolean).notNull().defaults(to: false)
            // For a built-in genre merged away: the id of the genre it was merged into.
            t.column("mergedInto", .integer)
        }
        for genre in BuiltInGenre.all {
            try db.execute(
                sql: "INSERT INTO genre (name, genreGroup, builtInName) VALUES (?, ?, ?)",
                arguments: [genre.name, genre.group.rawValue, genre.name])
        }

        // The search index follows the book table, and is made again below with the genres in it.
        try db.dropFTS5SynchronizationTriggers(forTable: "bookSearch")
        try db.drop(table: "bookSearch")
        try db.alter(table: "book") { t in
            t.rename(column: "genre", to: "genreSource")
            t.add(column: "genres", .text).notNull().defaults(to: "[]")
            t.add(column: "genreTag", .text)
        }
        // A text with nothing in it was no genre.
        try db.execute(sql: "UPDATE book SET genreSource = NULL WHERE trim(genreSource) = ''")
        try db.execute(sql: "UPDATE book SET genreTag = genreSource")
        let rows = try Row.fetchAll(
            db, sql: "SELECT id, genreSource FROM book WHERE genreSource IS NOT NULL ORDER BY id")
        for row in rows {
            let id: Int64 = row["id"]
            let text: String = row["genreSource"]
            let mapped = GenreMapping.map(.text(text)).names
            guard !mapped.isEmpty else { continue }
            try addOwnGenres(db, named: mapped)
            // A name two books spell differently is spelled as the list has it: as the
            // book with the lower id has it.
            let genres = GenreName.spelled(mapped, as: try String.fetchAll(db, sql: "SELECT name FROM genre"))
            let list = String(decoding: try JSONEncoder().encode(genres), as: UTF8.self)
            try db.execute(sql: "UPDATE book SET genres = ? WHERE id = ?", arguments: [list, id])
        }
        try db.create(virtualTable: "bookSearch", using: FTS5()) { t in
            t.synchronize(withTable: "book")
            t.column("title")
            t.column("authors")
            t.column("narrators")
            t.column("series")
            t.column("tags")
            t.column("genres")
        }
    }

    /// Adds to the library's list, as genres of the owner's own in Other, each of these
    /// names that it does not hold yet. A name the list has, shown or hidden, in any
    /// capitalisation, is left as it is.
    static func addOwnGenres(_ db: Database, named names: [String]) throws {
        guard !names.isEmpty else { return }
        var listed = try String.fetchAll(db, sql: "SELECT name FROM genre")
        for name in GenreName.distinct(names) where !listed.contains(where: { GenreName.same($0, name) }) {
            try db.execute(
                sql: "INSERT OR IGNORE INTO genre (name, genreGroup) VALUES (?, ?)",
                arguments: [name, GenreGroup.other.rawValue])
            listed.append(name)
        }
    }

    // MARK: Paths

    /// Absolute location of a stored file. Said to be a file, so that the disk is not
    /// asked whether it is a folder: over a network drive that takes about ten
    /// milliseconds for each file of a list.
    public func url(for file: BookFile) -> URL {
        file.path.hasPrefix("/")
            ? URL(fileURLWithPath: file.path, isDirectory: false)
            : libraryRoot.appendingPathComponent(file.path, isDirectory: false)
    }

    /// Where each file that belongs to a book and may be one of the files named is, with
    /// its book: each file with one of these names, and each that is a link, whatever
    /// its name, for a link is the file it points to. `names` are lowercased; a file's
    /// name is compared lowercased. Only the two columns are read, and only the files
    /// kept are given a location: quick however many files the library has.
    func bookFileLocations(named names: Set<String>) throws -> [(bookId: Int64, url: URL)] {
        guard !names.isEmpty else { return [] }
        let rootPath = libraryRoot.path
        return try dbQueue.read { db in
            var found: [(bookId: Int64, url: URL)] = []
            let rows = try Row.fetchCursor(db, sql: "SELECT bookId, path FROM bookFile WHERE bookId IS NOT NULL")
            while let row = try rows.next() {
                let path: String = row["path"]
                let full = path.hasPrefix("/") ? path : rootPath + "/" + path
                let name = path.split(separator: "/").last.map { $0.lowercased() } ?? ""
                if !names.contains(name) {
                    var info = stat()
                    guard lstat(full, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { continue }
                }
                found.append((row["bookId"], URL(fileURLWithPath: full, isDirectory: false)))
            }
            return found
        }
    }

    /// Absolute location of a book's stored folder path.
    public func url(forFolder folderPath: String) -> URL {
        folderPath.hasPrefix("/")
            ? URL(fileURLWithPath: folderPath, isDirectory: true)
            : libraryRoot.appendingPathComponent(folderPath, isDirectory: true)
    }

    /// The form a file URL is stored in: relative when inside the library, else absolute.
    /// Decided by path components in canonical form, so it does not matter how the URL is
    /// spelled (`/private/tmp` or `/tmp`, with or without `..`) or whether it exists yet.
    public func storedPath(for url: URL) -> String {
        if let relative = LibraryLayout(root: libraryRoot).relativeComponents(of: url) {
            return relative.joined(separator: "/")
        }
        return url.standardizedFileURL.path
    }

    // MARK: Books

    /// Inserts a book and its files; returns the book with its new id.
    @discardableResult
    public func insert(_ book: Book, files: [BookFile]) throws -> Book {
        try dbQueue.write { db in
            var book = book
            try book.insert(db)
            for var file in files {
                file.id = nil
                file.bookId = book.id
                try file.insert(db)
            }
            try Self.record(BookEvent.between(nil, book, formsAfter: BookEvent.forms(of: files), at: Date()), in: db)
            return book
        }
    }

    /// `insert(_:files:)` for many books in one write, as quick for thousands as for a
    /// few. Returns the books with their new ids, in their order.
    @discardableResult
    func insert(_ many: [(book: Book, files: [BookFile])]) throws -> [Book] {
        try dbQueue.write { db in
            let now = Date()
            return try many.map { entry in
                var book = entry.book
                try book.insert(db)
                for var file in entry.files {
                    file.id = nil
                    file.bookId = book.id
                    try file.insert(db)
                }
                try Self.record(BookEvent.between(nil, book, formsAfter: BookEvent.forms(of: entry.files), at: now), in: db)
                return book
            }
        }
    }

    public func update(_ book: Book) throws {
        try dbQueue.write { db in
            let before = try book.id.flatMap { try Book.fetchOne(db, key: $0) }
            try book.update(db)
            if let before { try Self.record(BookEvent.between(before, book, at: Date()), in: db) }
        }
    }

    public func deleteBook(id: Int64) throws {
        try dbQueue.write { db in
            let before = try Book.fetchOne(db, key: id)
            try Book.deleteOne(db, key: id)
            try Self.record(BookEvent.between(before, nil, at: Date()), in: db)
        }
    }

    public func book(id: Int64) throws -> Book? {
        try dbQueue.read { db in try Book.fetchOne(db, key: id) }
    }

    /// Changes one book in a single transaction: `change` is given the book as it is and
    /// how many files it has, and what it leaves is saved. If it throws, nothing is changed.
    /// - Throws: `LibraryError.bookNotFound` when no book has the id.
    @discardableResult
    func modifyBook(id: Int64, _ change: (inout Book, _ fileCount: Int) throws -> Void) throws -> Book {
        try dbQueue.write { db in
            guard var book = try Book.fetchOne(db, key: id) else { throw LibraryError.bookNotFound(id) }
            let fileCount = try BookFile.filter(Column("bookId") == id).fetchCount(db)
            let before = book
            try change(&book, fileCount)
            try book.update(db)
            try Self.record(BookEvent.between(before, book, at: Date()), in: db)
            return book
        }
    }

    /// Sets the read status of several books in one transaction, keeping each book's
    /// dates consistent (`Book.setReadStatus`). Ids that are not in the database are ignored.
    public func setReadStatus(_ status: ReadStatus, for bookIds: [Int64], on date: Date = Date()) throws {
        try dbQueue.write { db in
            for id in bookIds {
                guard var book = try Book.fetchOne(db, key: id) else { continue }
                let before = book
                book.setReadStatus(status, on: date)
                try book.update(db)
                try Self.record(BookEvent.between(before, book, at: date), in: db)
                // A book given up on leaves the queue; the rest keep their order.
                if status == .didNotFinish { try db.execute(sql: "DELETE FROM upNext WHERE bookId = ?", arguments: [id]) }
            }
        }
    }

    /// Sets and clears the needs-attention flag of the given books in one transaction.
    public func setNeedsAttention(flagging: [Int64], clearing: [Int64]) throws {
        try dbQueue.write { db in
            try Book.filter(keys: flagging).updateAll(db, Column("needsAttention").set(to: true))
            try Book.filter(keys: clearing).updateAll(db, Column("needsAttention").set(to: false))
        }
    }

    /// Records what measuring a book's audio files found: the book's length (nil leaves
    /// the recorded one), and for each file row named what is wrong with its length
    /// header (nil for nothing) and whether it could not be measured (nil for "it could",
    /// or "it did not need to be"). One transaction; no other column is touched, and the
    /// rows keep their ids.
    public func setMeasuredLength(
        bookId: Int64, durationSeconds: Double?, lengthProblems: [Int64: LengthProblem?],
        unmeasured: [Int64: UnmeasuredLength?] = [:], measured: [Int64: MeasuredLength?] = [:]
    ) throws {
        try dbQueue.write { db in
            if let durationSeconds {
                try Book.filter(key: bookId).updateAll(db, Column("durationSeconds").set(to: durationSeconds))
            }
            for fileId in Set(lengthProblems.keys).union(unmeasured.keys).union(measured.keys) {
                guard var file = try BookFile.fetchOne(db, key: fileId), file.bookId == bookId else { continue }
                if let problem = lengthProblems[fileId] { file.lengthProblem = problem }
                if let state = unmeasured[fileId] { file.lengthUnmeasured = state }
                if let state = measured[fileId] { file.lengthMeasured = state }
                try file.update(db)
            }
        }
    }

    /// A fact recorded about the library as a whole, or nil when it has not been.
    public func note(_ key: String) throws -> String? {
        try dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM libraryNote WHERE key = ?", arguments: [key])
        }
    }

    /// Records a fact about the library as a whole; nil forgets it.
    public func setNote(_ key: String, to value: String?) throws {
        try dbQueue.write { db in
            if let value {
                try db.execute(
                    sql: "INSERT INTO libraryNote (key, value) VALUES (?, ?) "
                        + "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM libraryNote WHERE key = ?", arguments: [key])
            }
        }
    }

    /// The setting that holds the library's folder pattern.
    static let folderPatternSetting = "folderPattern"

    /// The folder pattern as it is stored: its text, which may be one this code cannot
    /// read. Nil when none is stored, which means the standard pattern.
    public func folderPatternText() throws -> String? {
        try dbQueue.read { db in try Self.folderPatternText(db) }
    }

    static func folderPatternText(_ db: Database) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT value FROM librarySetting WHERE key = ?", arguments: [folderPatternSetting])
    }

    /// Stores the folder pattern's text; nil stores none. Nothing is moved: this is
    /// only the record of how the library files.
    func setFolderPatternText(_ text: String?) throws {
        try dbQueue.write { db in try Self.setFolderPatternText(db, text) }
    }

    static func setFolderPatternText(_ db: Database, _ text: String?) throws {
        if let text {
            try db.execute(
                sql: "INSERT INTO librarySetting (key, value) VALUES (?, ?) "
                    + "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                arguments: [folderPatternSetting, text])
        } else {
            try db.execute(sql: "DELETE FROM librarySetting WHERE key = ?", arguments: [folderPatternSetting])
        }
    }

    /// The stored folder of every book that has one, by book id.
/// The books that have an EPUB and no word count yet, lowest id first.
    func bookIdsAwaitingWordCount(notAmong passedOver: Set<Int64>, limit: Int) throws -> [Int64] {
        try dbQueue.read { db in
            let ids = try Int64.fetchAll(db, sql: """
                SELECT id FROM book WHERE wordCount IS NULL
                AND EXISTS (SELECT 1 FROM bookFile WHERE bookFile.bookId = book.id AND bookFile.format = 'epub')
                ORDER BY id
                """)
            return Array(ids.lazy.filter { !passedOver.contains($0) }.prefix(max(0, limit)))
        }
    }

    /// The books that have a file of a format this version does not know: a later
    /// version's. They are listed and otherwise left alone.
    public func booksOfUnknownFormat() throws -> Set<Int64> {
        let known = FileFormat.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")
        return try dbQueue.read { db in
            Set(try Int64.fetchAll(
                db, sql: "SELECT DISTINCT bookId FROM bookFile WHERE bookId IS NOT NULL AND format NOT IN (\(known))"))
        }
    }

    /// The books that are comics: with no audio, and with something to read of which
    /// every file is a comic's archive (`BookKind`).
    public func comicBookIds() throws -> Set<Int64> {
        try dbQueue.read { db in try Self.comicBookIds(db) }
    }

    static func comicBookIds(_ db: Database) throws -> Set<Int64> {
        Set(try Int64.fetchAll(db, sql: """
            SELECT bookId FROM bookFile WHERE bookId IS NOT NULL AND role != 'extra'
            GROUP BY bookId
            HAVING SUM(role = 'audio') = 0 AND SUM(role = 'ebook') > 0
               AND SUM(role = 'ebook' AND format NOT IN ('cbz', 'cbr', 'cb7')) = 0
            """))
    }

    func bookFolders() throws -> [Int64: String] {
        try dbQueue.read { db in
            var folders: [Int64: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, folderPath FROM book WHERE folderPath IS NOT NULL") {
                folders[row["id"]] = row["folderPath"]
            }
            return folders
        }
    }

    /// The copies stored with each `book` row, one row per copy, for use in a query.
    /// Text that is not JSON counts as no copies, as it does when a book is read.
    private static let storedCopies = """
        json_each(CASE WHEN json_valid(book.externalCopies) THEN book.externalCopies ELSE '[]' END)
        """

    /// One field of a stored copy; null for an entry that is not an object.
    private static func copyField(_ name: String) -> String {
        "CASE WHEN type = 'object' THEN json_extract(value, '$.\(name)') END"
    }

    /// The kinds this code can read, as an SQL list. Copies of any other kind are
    /// skipped when a book is read, so the lists must not count them either.
    private static let knownKinds = ExternalKind.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")

    /// All books sorted by title, optionally filtered.
    /// - Parameter role: Only books with at least one file of this role, or, for `.audio`
    ///   and `.ebook`, an external copy in that form: so `.audio` is the Audiobooks list
    ///   and `.ebook` the Ebooks list, each including books owned elsewhere.
    public func books(
        having role: FileRole? = nil, needsAttention: Bool? = nil, readStatus: ReadStatus? = nil
    ) throws -> [Book] {
        let visibleOnly = BookScope.visibleOnly
        let key = "books|\(role?.rawValue ?? "")|\(needsAttention.map(String.init) ?? "")|\(readStatus?.rawValue ?? "")|\(visibleOnly)"
        if let kept = BookScope.memo?.books[key] { return kept }
        WholeLibraryReads.counter?.add()
        let found = try dbQueue.read { db in
            try Self.request(having: role, needsAttention: needsAttention, readStatus: readStatus, visibleOnly: visibleOnly)
                .order(Column("title").collating(.nocase)).fetchAll(db)
        }
        BookScope.memo?.books[key] = found
        return found
    }

    /// The first book by title, of those `books()` gives, that names a series: read
    /// until it is found, not the whole library.
    public func firstBookInASeries() throws -> Book? {
        let visibleOnly = BookScope.visibleOnly
        return try dbQueue.read { db in
            let cursor = try Self.request(having: nil, needsAttention: nil, readStatus: nil, visibleOnly: visibleOnly)
                .filter(sql: "series IS NOT NULL AND series <> ''")
                .order(Column("title").collating(.nocase)).fetchCursor(db)
            while let book = try cursor.next() {
                if book.series?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { return book }
            }
            return nil
        }
    }

    /// How many books `books(having:needsAttention:readStatus:)` would give, without
    /// reading them.
    public func bookCount(
        having role: FileRole? = nil, needsAttention: Bool? = nil, readStatus: ReadStatus? = nil
    ) throws -> Int {
        let visibleOnly = BookScope.visibleOnly
        return try dbQueue.read { db in
            try Self.request(having: role, needsAttention: needsAttention, readStatus: readStatus, visibleOnly: visibleOnly)
                .fetchCount(db)
        }
    }

    /// The ids of the books `books(having:)` would give, without reading the books.
    public func bookIds(having role: FileRole) throws -> Set<Int64> {
        let visibleOnly = BookScope.visibleOnly
        return try dbQueue.read { db in
            Set(try Int64.fetchAll(
                db, Self.request(having: role, needsAttention: nil, readStatus: nil, visibleOnly: visibleOnly).select(Column("id"))))
        }
    }

    /// The books that pass these conditions, in no order.
    private static func request(
        having role: FileRole?, needsAttention: Bool?, readStatus: ReadStatus?, visibleOnly: Bool
    ) -> QueryInterfaceRequest<Book> {
        var request = Book.all()
        if let role {
            let hasFile = """
                EXISTS (SELECT 1 FROM bookFile
                        WHERE bookFile.bookId = book.id AND bookFile.role = ?)
                """
            if role == .extra {
                request = request.filter(sql: hasFile, arguments: [role.rawValue])
            } else {
                request = request.filter(
                    sql: """
                        (\(hasFile) OR EXISTS (
                            SELECT 1 FROM \(Self.storedCopies)
                            WHERE \(Self.copyField("form")) = ?
                              AND \(Self.copyField("kind")) IN (\(Self.knownKinds))))
                        """,
                    arguments: [role.rawValue, role.rawValue])
            }
        }
        if let needsAttention {
            request = request.filter(Column("needsAttention") == needsAttention)
        }
        if let readStatus {
            // As the book keeps it: given up on is in progress with its mark.
            switch readStatus {
            case .didNotFinish:
                request = request.filter(Column("readStatus") == ReadStatus.inProgress.rawValue && Column("gaveUp") == true)
            case .inProgress:
                request = request.filter(Column("readStatus") == ReadStatus.inProgress.rawValue && Column("gaveUp") == false)
            default:
                request = request.filter(Column("readStatus") == readStatus.rawValue)
            }
        }
        if visibleOnly { request = request.filter(Column("isHidden") == false) }
        return request
    }

    /// Every book with an external copy of this kind, with or without files, sorted by title.
    /// The books with these ids, hidden or not, by title: what a step that concerns a
    /// few books reads in place of the whole library.
    func books(ids: some Collection<Int64>) throws -> [Book] {
        guard !ids.isEmpty else { return [] }
        return try dbQueue.read { db in
            try Book.filter(keys: Array(ids)).order(Column("title").collating(.nocase)).fetchAll(db)
        }
    }

    /// Every edition of these works (`Book.workKey`), hidden or not, by title.
    func books(ofWorks keys: Set<String>) throws -> [Book] {
        guard !keys.isEmpty else { return [] }
        return try dbQueue.read { db in
            try Book.filter(keys.sorted().contains(Column("workKey"))).order(Column("title").collating(.nocase)).fetchAll(db)
        }
    }

    public func books(ownedOn kind: ExternalKind) throws -> [Book] {
        let visibleOnly = BookScope.visibleOnly
        return try dbQueue.read { db in
            try Book.fetchAll(db, sql: """
                SELECT book.* FROM book
                WHERE EXISTS (SELECT 1 FROM \(Self.storedCopies) WHERE \(Self.copyField("kind")) = ?)
                ORDER BY book.title COLLATE NOCASE
                """, arguments: [kind.rawValue])
            // The query finds candidates; what counts is what the book reads as.
            .filter { $0.isOwned(on: kind) && !(visibleOnly && $0.isHidden) }
        }
    }

    /// The books owned on Audible that have no audio file in the library: what is
    /// still to be brought over from there. A book with only an ebook here is one.
    public func booksOnAudibleNotDownloaded() throws -> [Book] {
        // Real files only: a book counts as an audiobook for being owned there, too.
        let withAudio = try dbQueue.read { db in
            Set(try Int64.fetchAll(
                db, sql: "SELECT DISTINCT bookId FROM bookFile WHERE bookId IS NOT NULL AND role = 'audio'"))
        }
        return try books(ownedOn: .audible).filter { !withAudio.contains($0.id ?? 0) }
    }

    /// Books whose title, authors, narrators, series, tags or genres contain words
    /// starting with every word of `text`. A word may also be found in a book's value
    /// for one of the owner's own fields that holds a line of text, names, one of a
    /// list or a series. Blank text returns all books; text
    /// with nothing searchable in it (only punctuation, say) returns none.
    public func search(_ text: String) throws -> [Book] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return try books()
        }
        if let found = try searchWithOwnFields(text) { return found }
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else {
            return []
        }
        let scope = BookScope.sql
        return try dbQueue.read { db in
            try Book.fetchAll(db, sql: """
                SELECT book.* FROM book
                JOIN bookSearch ON bookSearch.rowid = book.id
                WHERE bookSearch MATCH ?\(scope)
                ORDER BY book.title COLLATE NOCASE
                """, arguments: [pattern])
        }
    }

    // MARK: Files

    /// A book's files in position order.
    public func files(bookId: Int64) throws -> [BookFile] {
        try dbQueue.read { db in
            try BookFile.filter(Column("bookId") == bookId).order(Column("position")).fetchAll(db)
        }
    }

    /// One file of each book whose files are kept outside the library folder: its
    /// path, which is a whole one. Enough to ask whether the place they are in is there.
    public func oneOutsideFilePerBook() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT MIN(path) FROM bookFile WHERE path LIKE '/%' GROUP BY bookId")
        }
    }

    /// The path of every audio file of every book, hidden ones too, whatever `BookScope` says.
    public func audioFilePaths() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT path FROM bookFile WHERE role = ?", arguments: [FileRole.audio.rawValue])
        }
    }

    /// One file row by its id. Ids are replaced whenever a book's file list is rewritten,
    /// so fetch them afresh after each operation.
    public func file(id: Int64) throws -> BookFile? {
        try dbQueue.read { db in try BookFile.fetchOne(db, key: id) }
    }

    /// The file rows of one role, of every book, ordered as `allFiles()`.
    public func files(role: FileRole) throws -> [BookFile] {
        let scope = BookScope.ofBookIds
        return try dbQueue.read { db in
            try BookFile.fetchAll(
                db, sql: "SELECT * FROM bookFile WHERE role = ?\(scope) ORDER BY bookId, position", arguments: [role.rawValue])
        }
    }

    /// How many file rows of one role there are, the newest row's id and the sum of their
    /// ids: one row read, which changes whenever a file of that role is added, removed
    /// or written again.
    public func fileRowStamp(role: FileRole) throws -> [Int64] {
        try dbQueue.read { db in
            let row = try Row.fetchOne(
                db, sql: "SELECT COUNT(*), COALESCE(MAX(id), 0), COALESCE(SUM(id), 0) FROM bookFile WHERE role = ?",
                arguments: [role.rawValue])
            return [row?[0] ?? 0, row?[1] ?? 0, row?[2] ?? 0]
        }
    }

    /// Every file row of every book, ordered by book and then position.
    public func allFiles() throws -> [BookFile] {
        let visibleOnly = BookScope.visibleOnly
        if let kept = BookScope.memo?.files[visibleOnly] { return kept }
        WholeLibraryReads.counter?.add()
        let found = try readAllFiles(visibleOnly: visibleOnly)
        BookScope.memo?.files[visibleOnly] = found
        return found
    }

    private func readAllFiles(visibleOnly: Bool) throws -> [BookFile] {
        try dbQueue.read { db in
            guard visibleOnly else { return try BookFile.order(Column("bookId"), Column("position")).fetchAll(db) }
            return try BookFile.fetchAll(db, sql: """
                SELECT * FROM bookFile WHERE bookId IN (SELECT id FROM book WHERE isHidden = 0)
                ORDER BY bookId, position
                """)
        }
    }

    public func replaceFiles(bookId: Int64, files: [BookFile]) throws {
        try dbQueue.write { db in
            let book = try Book.fetchOne(db, key: bookId)
            let formsBefore = try Self.forms(ofBook: bookId, in: db)
            try BookFile.filter(Column("bookId") == bookId).deleteAll(db)
            for var file in files {
                file.id = nil
                file.bookId = bookId
                try file.insert(db)
            }
            if let book {
                try Self.record(
                    BookEvent.between(book, book, formsBefore: formsBefore, formsAfter: BookEvent.forms(of: files), at: Date()),
                    in: db)
            }
        }
    }

    // MARK: Browsing

    /// Every distinct value of a browse field, sorted.
    public func distinctValues(_ field: BrowseField) throws -> [String] {
        let column = field.column
        let scope = BookScope.sql
        if field == .series {
            // One entry for each series, by the spelling most of its books have.
            let rows = try dbQueue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT series, COUNT(*) AS n FROM book
                    WHERE series IS NOT NULL AND series <> ''\(scope) GROUP BY series
                    """)
            }
            var spellings: [String: [String: Int]] = [:]
            for row in rows {
                let name: String = row["series"]
                if let key = SeriesName.key(name) { spellings[key, default: [:]][name, default: 0] += row["n"] }
            }
            return spellings.values.compactMap(SeriesName.shown)
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        let sql = field.isList
            ? """
              SELECT DISTINCT j.value FROM book, json_each(book.\(column)) AS j
              WHERE j.value <> ''\(scope)
              ORDER BY j.value COLLATE NOCASE
              """
            : """
              SELECT DISTINCT \(column) FROM book
              WHERE \(column) IS NOT NULL AND \(column) <> ''\(scope)
              ORDER BY \(column) COLLATE NOCASE
              """
        return try dbQueue.read { db in try String.fetchAll(db, sql: sql) }
    }

    /// Every distinct title that is not empty, in no particular order.
    public func distinctTitles() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT title FROM book WHERE title <> ''")
        }
    }

    /// Books having exactly `value` for a browse field, sorted by title.
    /// A genre is the same genre however it is capitalised (`GenreName.key`), and a series
    /// the same series however it is spelled (`SeriesName.key`): the rule is asked once
    /// for each spelling the library has, never for each book.
    public func books(where field: BrowseField, equals value: String) throws -> [Book] {
        let column = field.column
        let scope = BookScope.sql
        return try dbQueue.read { db in
            let values: [String] = switch field {
            case .genre: try Self.genreSpellings(db, keys: [GenreName.key(value)])
            case .series: try Self.seriesSpellings(db, of: value)
            default: [value]
            }
            guard !values.isEmpty else { return [] }
            let within = "IN (\(Self.marks(values.count)))"
            let condition = field.isList
                ? "EXISTS (SELECT 1 FROM json_each(book.\(column)) WHERE value \(within))"
                : "book.\(column) \(within)"
            return try Book.fetchAll(
                db,
                sql: "SELECT * FROM book WHERE \(condition)\(scope) ORDER BY title COLLATE NOCASE",
                arguments: StatementArguments(values))
        }
    }

    // MARK: Collections

    @discardableResult
    public func createCollection(name: String) throws -> BookCollection {
        try dbQueue.write { db in
            var collection = BookCollection(name: name)
            try collection.insert(db)
            return collection
        }
    }

    public func collections() throws -> [BookCollection] {
        try dbQueue.read { db in
            try BookCollection.order(Column("name").collating(.nocase)).fetchAll(db)
        }
    }

    /// Gives a collection a new name, without the spaces around it.
    ///
    /// - Throws: `CollectionError.blankName` when nothing is left of the name, and
    ///   `CollectionError.notFound` when no collection has that id; a database error when
    ///   another collection already has the name. Nothing is changed then.
    public func renameCollection(id: Int64, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CollectionError.blankName }
        try dbQueue.write { db in
            guard var collection = try BookCollection.fetchOne(db, key: id) else {
                throw CollectionError.notFound(id)
            }
            collection.name = trimmed
            try collection.update(db)
        }
    }

    /// Removes the collection and its memberships. The books themselves are untouched.
    /// An id no collection has does nothing.
    public func deleteCollection(id: Int64) throws {
        // Memberships go with their collection by cascade.
        _ = try dbQueue.write { db in try BookCollection.deleteOne(db, key: id) }
    }

    public func add(bookId: Int64, toCollection collectionId: Int64) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO collectionBook (collectionId, bookId) VALUES (?, ?)",
                arguments: [collectionId, bookId])
        }
    }

    public func remove(bookId: Int64, fromCollection collectionId: Int64) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM collectionBook WHERE collectionId = ? AND bookId = ?",
                arguments: [collectionId, bookId])
        }
    }

    /// The collections a book is in, by id, in id order.
    func collectionIds(bookId: Int64) throws -> [Int64] {
        try dbQueue.read { db in
            try Int64.fetchAll(
                db, sql: "SELECT collectionId FROM collectionBook WHERE bookId = ? ORDER BY collectionId",
                arguments: [bookId])
        }
    }

    /// The collections a book is in, by id. In `BookScope.visible`, none for a hidden book.
    public func collectionIds(ofBook bookId: Int64) throws -> Set<Int64> {
        let scope = BookScope.ofBookIds
        return try dbQueue.read { db in
            Set(try Int64.fetchAll(
                db, sql: "SELECT collectionId FROM collectionBook WHERE bookId = ?\(scope)", arguments: [bookId]))
        }
    }

    public func books(inCollection collectionId: Int64) throws -> [Book] {
        let scope = BookScope.sql
        return try dbQueue.read { db in
            try Book.fetchAll(db, sql: """
                SELECT book.* FROM book
                JOIN collectionBook ON collectionBook.bookId = book.id
                WHERE collectionBook.collectionId = ?\(scope)
                ORDER BY book.title COLLATE NOCASE
                """, arguments: [collectionId])
        }
    }
}

/// Why a catalogue could not be opened, where the reason is the library's own and can
/// be said as it is.
public enum LibraryStoreError: Error, Equatable, LocalizedError {
    /// The copy kept before the genres are converted could not be made, under this
    /// name in the library folder. Nothing was changed.
    case copyBeforeGenresFailed(String)
    /// The folder holds no catalogue: it is not a library.
    case noCatalogue
    /// The catalogue was left by an earlier version, and must be opened once in the
    /// app, which brings it up to date, before it can be read here.
    case catalogueNeedsOpening
    /// The folder is on a drive that is not connected: a library is never made in the
    /// place where a drive would be.
    case driveNotConnected(String)

    public var errorDescription: String? {
        switch self {
        case .driveNotConnected(let name):
            return "The drive \"\(name)\" is not connected."
        case .noCatalogue:
            return "That folder is not a VoxCarrel library."
        case .catalogueNeedsOpening:
            return "The library was last used by an earlier version of VoxCarrel. Open it in VoxCarrel once, then try again."
        case .copyBeforeGenresFailed(let name):
            return "Before this version changes how the library keeps genres it makes a copy of the catalogue, "
                + "\"\(name)\", in the library folder. The copy could not be made, so nothing was changed. "
                + "Check that the library folder can be written to and has room, then open it again."
        }
    }
}

/// Why a collection could not be changed.
public enum CollectionError: Error, Equatable {
    /// A collection's name must have something in it besides spaces.
    case blankName
    /// No collection has this id.
    case notFound(Int64)
}

/// One undoable batch of file transfers.
public struct OperationBatch: Equatable, Sendable {
    public var id: Int64
    public var label: String
    public var moves: [MoveRecord]
    /// The undo data recorded with the batch, exactly as it was given; nil when there is none.
    public var snapshot: Data?
}

extension LibraryStore {
    /// How many operations the journal keeps, and so how many Undo can go back.
    public static let journalLimit = 20

    /// Saves a batch of completed transfers as the journal's newest. Returns its id.
    @discardableResult
    public func recordBatch(label: String, moves: [MoveRecord]) throws -> Int64 {
        try dbQueue.write { db in
            try Self.replaceJournal(db, label: label, moves: moves, snapshot: nil)
        }
    }

    /// Empties the journal. Moves go with their batch by cascade.
    static func clearJournal(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM operationBatch")
    }

    /// Takes the newest batch out of the journal. Its moves go with it by cascade.
    static func popJournal(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM operationBatch WHERE id = (SELECT MAX(id) FROM operationBatch)")
    }

    /// Adds a batch to the journal as its newest, and lets go of all but the newest
    /// `journalLimit`; returns its id. With `keepingEarlier` false the journal is
    /// emptied first, and holds this batch alone.
    static func replaceJournal(
        _ db: Database, label: String, moves: [MoveRecord], snapshot: Data?, keepingEarlier: Bool = true
    ) throws -> Int64 {
        if !keepingEarlier { try clearJournal(db) }
        defer {
            try? db.execute(sql: """
                DELETE FROM operationBatch
                WHERE id NOT IN (SELECT id FROM operationBatch ORDER BY id DESC LIMIT \(journalLimit))
                """)
        }
        try db.execute(
            sql: "INSERT INTO operationBatch (label, createdAt, snapshot) VALUES (?, ?, ?)",
            arguments: [label, Date(), snapshot])
        let batchId = db.lastInsertedRowID
        for move in moves {
            try db.execute(
                sql: """
                    INSERT INTO operationMove (batchId, fromPath, toPath, wasCopy)
                    VALUES (?, ?, ?, ?)
                    """,
                arguments: [batchId, move.from, move.to, move.wasCopy])
        }
        return batchId
    }

    /// The newest batch, by id and when it was made, without its moves; nil when the
    /// journal is empty.
    public func newestBatchStamp() throws -> BatchStamp? {
        try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT id, createdAt FROM operationBatch ORDER BY id DESC LIMIT 1")
                .map { BatchStamp(id: $0["id"], createdAt: $0["createdAt"]) }
        }
    }

    /// Every batch of the journal, newest first, by id and when it was made.
    public func batchStamps() throws -> [BatchStamp] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, createdAt FROM operationBatch ORDER BY id DESC")
                .map { BatchStamp(id: $0["id"], createdAt: $0["createdAt"]) }
        }
    }

    /// The recorded batch, or nil when the journal is empty.
    public func lastBatch() throws -> OperationBatch? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT id, label, snapshot FROM operationBatch ORDER BY id DESC LIMIT 1")
            else { return nil }
            let id: Int64 = row["id"]
            let moves = try Row.fetchAll(
                db,
                sql: "SELECT fromPath, toPath, wasCopy FROM operationMove WHERE batchId = ? ORDER BY id",
                arguments: [id]
            ).map { MoveRecord(from: $0["fromPath"], to: $0["toPath"], wasCopy: $0["wasCopy"]) }
            return OperationBatch(id: id, label: row["label"], moves: moves, snapshot: row["snapshot"])
        }
    }

    /// Takes a batch out of the journal, and every batch before it.
    public func cutJournal(through id: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM operationBatch WHERE id <= ?", arguments: [id])
        }
    }

    /// Every recorded batch, the newest first.
    public func batches() throws -> [OperationBatch] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, label, snapshot FROM operationBatch ORDER BY id DESC").map { row in
                let id: Int64 = row["id"]
                let moves = try Row.fetchAll(
                    db, sql: "SELECT fromPath, toPath, wasCopy FROM operationMove WHERE batchId = ? ORDER BY id",
                    arguments: [id]
                ).map { MoveRecord(from: $0["fromPath"], to: $0["toPath"], wasCopy: $0["wasCopy"]) }
                return OperationBatch(id: id, label: row["label"], moves: moves, snapshot: row["snapshot"])
            }
        }
    }

    /// The undo data of the oldest batch that mended audio files and of every batch since,
    /// the oldest first; nothing when no batch did. No moves are read.
    func snapshotsSinceFirstMend() throws -> [Data] {
        try dbQueue.read { db in
            try Data.fetchAll(
                db, sql: """
                    SELECT snapshot FROM operationBatch
                    WHERE snapshot IS NOT NULL AND id >= (
                        SELECT MIN(id) FROM operationBatch
                        WHERE CASE WHEN json_valid(CAST(snapshot AS TEXT))
                            THEN json_extract(CAST(snapshot AS TEXT), '$.version') >= 6 ELSE 0 END)
                    ORDER BY id
                    """)
        }
    }

    public func deleteBatch(id: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM operationBatch WHERE id = ?", arguments: [id])
        }
    }
}

// MARK: Watch folders and the inbox ledger

extension LibraryStore {
    /// Every watch folder, oldest first.
    func watchFolders() throws -> [WatchFolder] {
        try dbQueue.read { db in try Self.watchFolders(db) }
    }

    static func watchFolders(_ db: Database) throws -> [WatchFolder] {
        try WatchFolderRecord.order(Column("addedAt"), Column("id")).fetchAll(db).compactMap(\.folder)
    }

    /// Stores a new watch folder and its baseline in one transaction. `check` is given
    /// the folders already stored, inside that transaction; if it throws, nothing is stored.
    func insertWatchFolder(
        path: String, addedAt: Date, baseline: [ListedFile], check: ([WatchFolder]) throws -> Void
    ) throws -> WatchFolder {
        try dbQueue.write { db in
            try check(try Self.watchFolders(db))
            var record = WatchFolderRecord(
                id: nil, path: path, mode: .move, isEnabled: true, includesPDFs: false, addedAt: addedAt)
            try record.insert(db)
            guard let folder = record.folder else { throw WatchFolderError.notFound(0) }
            try Self.insertInboxEntries(db, baseline, state: .baseline, folderId: folder.id)
            return folder
        }
    }

    /// Changes a watch folder's mode, whether it is enabled and whether PDFs count, and
    /// in the same transaction adds `baseline` to its ledger. A file of `baseline` that
    /// has an entry already keeps it.
    /// - Throws: `WatchFolderError.notFound` when no folder has the id.
    func updateWatchFolderSettings(_ folder: WatchFolder, baseline: [ListedFile] = []) throws {
        try dbQueue.write { db in
            guard var record = try WatchFolderRecord.fetchOne(db, key: folder.id) else {
                throw WatchFolderError.notFound(folder.id)
            }
            record.mode = folder.mode
            record.isEnabled = folder.isEnabled
            record.includesPDFs = folder.includesPDFs
            try record.update(db)
            for file in baseline {
                var entry = InboxEntryRecord(
                    id: nil, folderId: folder.id, path: file.url.path, size: file.size,
                    modifiedAt: file.modifiedAt, state: .baseline)
                try entry.insert(db, onConflict: .ignore)
            }
        }
    }

    /// Deletes a watch folder; its ledger entries go with it by cascade.
    func deleteWatchFolder(id: Int64) throws {
        _ = try dbQueue.write { db in try WatchFolderRecord.deleteOne(db, key: id) }
    }

    /// A watch folder's ledger entries, in the order they were recorded.
    func inboxEntries(folderId: Int64) throws -> [InboxEntryRecord] {
        try dbQueue.read { db in
            try InboxEntryRecord.filter(Column("folderId") == folderId).order(Column("id")).fetchAll(db)
        }
    }

    /// Records files of a watch folder in the ledger, as they are now.
    func recordInboxEntries(_ files: [ListedFile], state: InboxEntryState, folderId: Int64) throws {
        try dbQueue.write { db in try Self.insertInboxEntries(db, files, state: state, folderId: folderId) }
    }

    static func insertInboxEntries(
        _ db: Database, _ files: [ListedFile], state: InboxEntryState, folderId: Int64
    ) throws {
        for file in files {
            var entry = InboxEntryRecord(
                id: nil, folderId: folderId, path: file.url.path, size: file.size,
                modifiedAt: file.modifiedAt, state: state)
            try entry.insert(db)
        }
    }

    /// Records files in the ledger as they are now, each under its own watch folder
    /// and in place of any entry the file had. One transaction.
    func replaceInboxEntries(_ files: [(file: ListedFile, folderId: Int64)], state: InboxEntryState) throws {
        guard !files.isEmpty else { return }
        try dbQueue.write { db in
            for (file, folderId) in files {
                try InboxEntryRecord
                    .filter(Column("folderId") == folderId && Column("path") == file.url.path)
                    .deleteAll(db)
                try Self.insertInboxEntries(db, [file], state: state, folderId: folderId)
            }
        }
    }

    /// Deletes the ledger entries with these ids.
    func deleteInboxEntries(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try dbQueue.write { db in _ = try InboxEntryRecord.deleteAll(db, keys: ids) }
    }

    /// Deletes a watch folder's ledger entries of one state.
    func deleteInboxEntries(folderId: Int64, state: InboxEntryState) throws {
        try dbQueue.write { db in
            _ = try InboxEntryRecord
                .filter(Column("folderId") == folderId && Column("state") == state.rawValue)
                .deleteAll(db)
        }
    }
}

// MARK: Series lists

extension LibraryStore {
    /// The link stored for a series and its entries in series order; nil when the
    /// series has none.
    func seriesList(key: String) throws -> (link: SeriesLinkRecord, entries: [SeriesEntryRecord])? {
        try dbQueue.read { db in
            guard let link = try Self.seriesLink(key, in: db), let id = link.id
            else { return nil }
            let entries = try SeriesEntryRecord
                .filter(Column("linkId") == id).order(Column("position"), Column("id")).fetchAll(db)
            return (link, entries)
        }
    }

    /// The series that have a list stored, by what says which series each is, in the
    /// order of their names.
    func seriesListKeys() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT seriesKey FROM seriesLink ORDER BY seriesKey COLLATE NOCASE, id")
        }
    }

    /// Stores a series' link and entries in place of any it had, in one transaction.
    /// An entry is stored hidden when `staysHidden` says so of it and an entry that was
    /// hidden before, given the link that entry was stored under. Links no book uses
    /// any more are deleted on the way.
    func replaceSeriesList(
        link: SeriesLinkRecord, entries: [SeriesEntryRecord],
        staysHidden: (_ was: SeriesLinkRecord, _ before: SeriesEntryRecord, _ now: SeriesEntryRecord) -> Bool
    ) throws {
        try dbQueue.write { db in
            var hidden: [SeriesEntryRecord] = []
            let old = try Self.seriesLink(link.seriesKey, in: db)
            if let id = old?.id {
                hidden = try SeriesEntryRecord
                    .filter(Column("linkId") == id && Column("isHidden") == true).fetchAll(db)
            }
            // A series has one list: what was stored under any spelling of it goes.
            _ = try SeriesLinkRecord.deleteAll(db, keys: try Self.spellings(of: link.seriesKey, in: db).compactMap(\.id))
            var link = link
            link.id = nil
            try link.insert(db)
            guard let linkId = link.id else { return }
            for (position, entry) in entries.enumerated() {
                var entry = entry
                entry.id = nil
                entry.linkId = linkId
                entry.position = position
                entry.isHidden = old.map { was in hidden.contains { staysHidden(was, $0, entry) } } ?? false
                try entry.insert(db)
            }
            try Self.deleteUnusedSeriesLinks(db)
        }
    }

    /// Deletes a series' link; its entries go with it by cascade. Links no book uses
    /// any more are deleted on the way.
    func deleteSeriesList(key: String) throws {
        try dbQueue.write { db in
            _ = try SeriesLinkRecord.deleteAll(db, keys: try Self.spellings(of: key, in: db).compactMap(\.id))
            try Self.deleteUnusedSeriesLinks(db)
        }
    }

    /// The link stored for a series, by `SeriesName`: the one stored under this very
    /// name when there is one, else the newest stored under another spelling of it.
    ///
    /// Links keep the name they were stored under, as earlier versions of the app find
    /// them, so a library can still be opened by one of those.
    private static func seriesLink(_ name: String, in db: Database) throws -> SeriesLinkRecord? {
        if let exact = try SeriesLinkRecord.filter(Column("seriesKey") == name).fetchOne(db) { return exact }
        return try spellings(of: name, in: db).first
    }

    /// Every link stored under a spelling of this series, the newest first.
    private static func spellings(of name: String, in db: Database) throws -> [SeriesLinkRecord] {
        guard let wanted = SeriesName.key(name) else { return [] }
        let ids = try Row.fetchAll(db, sql: "SELECT id, seriesKey FROM seriesLink ORDER BY id DESC").compactMap { row -> Int64? in
            SeriesName.key(row["seriesKey"]) == wanted ? row["id"] : nil
        }
        return try SeriesLinkRecord.fetchAll(db, keys: ids).sorted { ($0.id ?? 0) > ($1.id ?? 0) }
    }

    /// Deletes every link whose series no book is in, as `books(where:equals:)` decides
    /// which books are in a series.
    ///
    /// The series of the books are read once, by their distinct names, and not once for
    /// each link: a library has thousands of books and hundreds of links.
    private static func deleteUnusedSeriesLinks(_ db: Database) throws {
        let column = BrowseField.series.column
        let used = Set(try String.fetchAll(db, sql: "SELECT DISTINCT \(column) FROM book WHERE \(column) IS NOT NULL")
            .compactMap(SeriesName.key))
        let links = try Row.fetchAll(db, sql: "SELECT id, seriesKey FROM seriesLink")
        let unused: [Int64] = links.compactMap { row in
            SeriesName.key(row["seriesKey"]).map(used.contains) == true ? nil : row["id"]
        }
        guard !unused.isEmpty else { return }
        _ = try SeriesLinkRecord.deleteAll(db, keys: unused)
    }

    /// Sets whether an entry is hidden, and nothing else.
    /// - Returns: False when no entry has the id.
    func setSeriesEntry(id: Int64, hidden: Bool) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE seriesEntry SET isHidden = ? WHERE id = ?", arguments: [hidden, id])
            return db.changesCount > 0
        }
    }
}

// MARK: - Sends to the phone

extension LibraryStore {
    func insertSentRecord(_ record: SentRecord) throws {
        let fingerprint = String(decoding: try JSONEncoder().encode(record.fingerprint), as: UTF8.self)
        try dbQueue.write { db in
            var row = SentRecordRow(
                id: nil, bookId: record.bookId, sentAt: record.sentAt, method: record.method.rawValue,
                fingerprint: fingerprint)
            try row.insert(db)
        }
    }

    /// The row ids of a book's sent records, readable by this code or not, oldest first.
    func sentRecordIds(bookId: Int64) throws -> [Int64] {
        try dbQueue.read { db in
            try Int64.fetchAll(db, sql: "SELECT id FROM sentRecord WHERE bookId = ? ORDER BY id", arguments: [bookId])
        }
    }

    /// A book's sends, newest first; of two at one moment, the one recorded last first.
    /// A row this code cannot read (a way of sending added by a newer version, say) is
    /// left out.
    func sentRecords(bookId: Int64) throws -> [SentRecord] {
        try dbQueue.read { db in
            try SentRecordRow.filter(Column("bookId") == bookId)
                .order(Column("sentAt").desc, Column("id").desc).fetchAll(db)
        }.compactMap(\.record)
    }
}

/// Refuses every change to the catalogue it watches: each is undone as it would be kept.
/// A transaction that only reads is let through.
private final class RefusesWrites: TransactionObserver {
    struct Refused: Error {}
    private var changed = false
    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) { changed = true }
    func databaseWillCommit() throws { if changed { throw Refused() } }
    func databaseDidCommit(_ db: Database) { changed = false }
    func databaseDidRollback(_ db: Database) { changed = false }
}

/// Which batch of the journal is meant: its id, and when it was made.
public struct BatchStamp: Equatable, Sendable {
    public var id: Int64
    public var createdAt: Date
}
