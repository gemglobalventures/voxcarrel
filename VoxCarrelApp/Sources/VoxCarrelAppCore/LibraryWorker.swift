import CryptoKit
import Foundation
import os
import VoxCarrelCore

/// Where the first files of a book that has none would be filed: the folder, or why
/// the import would refuse them. Both nil when the book cannot be filed at all.
public struct PlannedFirstFiling: Equatable, Sendable {
    public var folder: String?
    public var refusal: String?
}

/// Owns the library engine and runs it off the main thread, one call at a time.
///
/// `LibraryService` blocks while it moves and re-tags files and must never be called by
/// two threads at once; an actor gives both. Everything that crosses into or out of the
/// worker is a plain value.
///
/// The worker runs on a queue of its own, and not on the threads Swift's concurrency shares:
/// there is one of those for each core, and a re-encode blocks the one it is on while it waits
/// for work that needs another. It must not suspend while it uses the library either, as
/// another call would be let in then.
public actor LibraryWorker {
    private nonisolated let queue = DispatchSerialQueue(label: "VoxCarrel.LibraryWorker")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public nonisolated let libraryRoot: URL

    private let service: LibraryService
    private var store: LibraryStore { service.store }
    /// What books are looked up with. Not part of the library, and not behind the
    /// actor: a lookup waits on the network and must not keep the library waiting.
    private nonisolated let lookup: OSAllocatedUnfairLock<LookupService>
    /// The ids the worker was asked about that are no book's: zero or less. A row that
    /// stands for a book the library does not have has such an id, and nothing should
    /// ever ask the library about it; whatever does is passed over and noted here.
    public nonisolated let strayIds = OSAllocatedUnfairLock<[Int64]>(initialState: [])
    /// Asks the disk about one file: its size in bytes, or nil when it cannot be reached.
    /// On a network drive each such question takes about ten milliseconds.
    public nonisolated let askFile: @Sendable (URL) -> Int64?

    /// `askFile` as the app does it. A drive that does not answer is not asked: it is away.
    public static let sizeOnDisk: @Sendable (URL) -> Int64? = { url in
        guard DriveProbe.shared.answers(url) else { return nil }
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Int64(info.st_size)
    }

    /// The size on disk as last asked, by where the file is: an edit files a book's rows
    /// anew, and what is known of its files is not lost meanwhile.
    private var keptSizes: [String: Int64] = [:]
    /// The files whose size was asked, and where each was then. Any other is asked about.
    private var askedFiles: [Int64: String] = [:]
    /// Where the files are that could not be reached when last asked about.
    private var awayPaths: Set<String> = []
    /// What mending a file would do as last worked out, by its place, with its size and date then.
    private var keptMendPlans: [String: (stamp: FileChecked, plan: MendPlan)] = [:]
    /// How many of those have been worked out, and how often the files of a book were compared
    /// for a re-encode. For tests.
    private(set) var mendPlansRead = 0
    private(set) var reencodePlansRead = 0

    /// Opens (creating if new) the library at `libraryRoot`.
    ///
    /// - Parameters:
    ///   - trashItem: How a removed book's file is sent to the Trash; nil for the
    ///     system's Trash. Tests give a folder of their own.
    ///   - lookup: What books are looked up with; nil for Open Library and the Audible
    ///     store of the Mac's region, over the network. Tests give fakes.
    ///   - askFile: How the disk is asked about one file. Tests give a slow drive.
    public init(
        libraryRoot: URL, trashItem: (@Sendable (URL) throws -> Void)? = nil, lookup: LookupService? = nil,
        askFile: @escaping @Sendable (URL) -> Int64? = LibraryWorker.sizeOnDisk
    ) throws {
        self.libraryRoot = libraryRoot
        self.askFile = askFile
        // Wherever its catalogue is: inside the folder, or on this Mac apart from the books.
        let store = try LibraryStore.opening(libraryRoot)
        self.service = trashItem.map { LibraryService(store: store, trashItem: $0) } ?? LibraryService(store: store)
        self.lookup = OSAllocatedUnfairLock(
            initialState: lookup ?? .standard(
                LookupConfiguration(
                    sources: [.openLibrary, .audible],
                    audibleStores: [.forRegion(Locale.current.region?.identifier)])))
    }

    /// Whether the folder the books are in can be reached now.
    public func booksAreReachable() -> Bool {
        service.store.booksAreReachable
    }

    /// Whether each place that books are kept outside the library can be reached now.
    public func outsidePlacesReached() throws -> [String: Bool] {
        try service.outsidePlacesReached()
    }

    /// How many books have changes waiting for their files.
    public func heldEditCount() throws -> Int {
        try service.heldEditCount()
    }

    /// Gives the files the changes that were made while their drive was away.
    public func applyHeldEdits() throws -> HeldEditsResult {
        try service.applyHeldEdits()
    }

    /// Whether the catalogue is kept on this Mac, apart from the books.
    public func catalogueIsOnMac() -> Bool {
        service.store.catalogueHome != nil
    }

    // MARK: For extensions

    /// For extensions: hands `body` the library engine, for work the worker has no
    /// method for. The closure runs on the worker, so the library still does one thing
    /// at a time; what it returns must be a plain value, like everything else that
    /// leaves the worker.
    public func withService<T: Sendable>(_ body: @Sendable (LibraryService) throws -> T) rethrows -> T {
        try body(service)
    }

    // MARK: Looking up online

    // None of these touches the library, and none runs on the actor: the library goes
    // on answering while a source is slow.

    /// Replaces what books are looked up with: for when the lookup settings change (the
    /// sources that are on, the Audible stores).
    public nonisolated func setLookupService(_ service: LookupService) {
        lookup.withLock { $0 = service }
    }

    /// Never throws; a search whose task is cancelled comes back looking like no matches.
    /// `sources`: the only sources to ask; nil for all of them. `book`: the book the
    /// search is for, so that results are judged and ranked against it; nil for none.
    public nonisolated func lookUp(
        _ query: LookupQuery, preferAudio: Bool, language: String?, sources: Set<LookupSource>? = nil,
        book: LookupBookContext? = nil
    ) async -> LookupResults {
        await lookup.withLock { $0 }.search(
            query, preferAudio: preferAudio, language: language, sources: sources, book: book)
    }

    public nonisolated func lookupDetails(for candidate: LookupCandidate) async throws -> LookupCandidate {
        try await lookup.withLock { $0 }.details(for: candidate)
    }

    public nonisolated func lookupCover(for candidate: LookupCandidate) async throws -> CoverImage {
        try await lookup.withLock { $0 }.cover(for: candidate)
    }

    /// The smaller picture of the candidate's cover, for its row in the results.
    public nonisolated func lookupThumbnail(for candidate: LookupCandidate) async throws -> CoverImage {
        try await lookup.withLock { $0 }.thumbnail(for: candidate)
    }

    /// The Audible series a book is in. Empty, and nothing is sent, when Audible is off
    /// as a lookup source (`LookupService.audibleSeries`).
    public nonisolated func audibleSeries(
        ofBookWithASIN asin: String?, title: String, author: String?
    ) async throws -> [AudibleSeriesRef] {
        try await lookup.withLock { $0 }.audibleSeries(ofBookWithASIN: asin, title: title, author: author)
    }

    /// The series Wikidata has by a name, or as the series of one of its books.
    public nonisolated func wikidataSeries(named name: String, bookTitle: String?, author: String?) async throws -> [WikidataSeries] {
        try await lookup.withLock { $0 }.wikidataSeries(named: name, bookTitle: bookTitle, author: author)
    }

    /// Every book of an Audible series, asked of the series' own store.
    public nonisolated func audibleSeriesList(_ series: AudibleSeriesRef) async throws -> AudibleSeriesList {
        try await lookup.withLock { $0 }.audibleSeriesList(series)
    }

    // MARK: Ids that are no book's

    /// Whether `id` could be a book's. One that could not is noted in `strayIds`.
    private func isBookId(_ id: Int64) -> Bool {
        if id > 0 { return true }
        strayIds.withLock { $0.append(id) }
        return false
    }

    /// The ids that could be books', in the order given; the others are noted and left out.
    private func bookIds(_ ids: [Int64]) -> [Int64] {
        ids.filter(isBookId)
    }

    // MARK: Reading

    /// The item's books in the store's order (by title), narrowed to those that match
    /// `search` when it is not blank.
    ///
    /// Hidden books are in the Hidden list and in no other.
    public func rows(for item: SidebarItem, search: String) throws -> [BookRow] {
        try seeing(item) { try readRows(for: item, search: search) }
    }

    /// Runs a reading of what an item shows: the Hidden list sees every book, so that
    /// its own are found with their files and highlights; any other list sees only the
    /// books that are not hidden.
    private func seeing<T>(_ item: SidebarItem, _ read: () throws -> T) rethrows -> T {
        try BookScope.readingOnce { try item == .hidden ? read() : BookScope.visible(read) }
    }

    /// The books the Statistics page's figure opened, for `.statisticsBooks` to list.
    private var statisticsBookIds: [Int64] = []

    public func setStatisticsBookIds(_ ids: [Int64]) {
        statisticsBookIds = ids
    }

    /// Everything the Statistics page works its figures out of, read in one go. Readings
    /// and books are those of the books that are not hidden. The figures themselves leave out what they do not count.
    public func statisticsRead() throws -> StatisticsRead {
        try BookScope.readingOnce {
            try BookScope.visible {
                var read = StatisticsRead()
                read.readings = try store.allReadings()
                read.sessions = try store.readingSessions()
                for book in try store.books() { if let id = book.id { read.books[id] = book } }
                // As the sidebar counts its lists of audiobooks, ebooks and comics.
                read.audioBookIds = try store.bookIds(having: .audio)
                read.ebookBookIds = try store.bookIds(having: .ebook)
                read.comicBookIds = try store.comicBookIds()
                for file in try store.allFiles() {
                    guard let id = file.bookId else { continue }
                    if file.role != .extra { read.formats[id, default: []].insert(file.format.rawValue) }
                    read.bytes[id, default: 0] += size(of: file)
                }
                read.patrons = try store.patrons()
                try addBadgeSettings(to: &read)
                return read
            }
        }
    }

    /// The goals and the dates of the marks of the owner and of each person.
    private func addBadgeSettings(to read: inout StatisticsRead) throws {
        for who in [ReadingsOf.owner] + read.patrons.filter { !$0.isOwner }.map(\.readingsOf) {
            read.goals[who] = try store.readingGoal(for: who)
            read.markDates[who] = try store.markDates(for: who)
        }
    }

    /// What the badges of everyone are worked out from, without the files Statistics
    /// also reads: light enough to read after every change.
    public func badgeRead() throws -> (read: StatisticsRead, announced: [ReadingsOf: Set<Badge>]) {
        try BookScope.readingOnce {
            try BookScope.visible {
                var read = StatisticsRead()
                read.readings = try store.allReadings()
                for book in try store.books() { if let id = book.id { read.books[id] = book } }
                read.audioBookIds = try store.bookIds(having: .audio)
                read.patrons = try store.patrons()
                try addBadgeSettings(to: &read)
                var announced: [ReadingsOf: Set<Badge>] = [:]
                for who in read.markDates.keys {
                    if let got = try store.announcedBadges(for: who) { announced[who] = got }
                }
                return (read, announced)
            }
        }
    }

    public func setAnnouncedBadges(_ badges: Set<Badge>, for who: ReadingsOf) throws {
        try store.setAnnouncedBadges(badges, for: who)
    }

    public func setReadingGoal(_ goal: ReadingGoal?, for who: ReadingsOf) throws {
        try store.setReadingGoal(goal, for: who)
    }

    public func patrons(includingRemoved: Bool) throws -> [Patron] {
        try store.patrons(includingRemoved: includingRemoved)
    }

    public func addPatron(named name: String) throws {
        try store.addPatron(named: name)
    }

    public func renamePatron(id: Int64, to name: String) throws {
        try store.renamePatron(id: id, to: name)
    }

    public func removePatron(id: Int64) throws {
        try store.removePatron(id: id)
    }

    public func removedPatron(named name: String) throws -> Patron? {
        try store.removedPatron(named: name)
    }

    public func restorePatron(id: Int64) throws {
        try store.restorePatron(id: id)
    }

    /// The stored covers of these books, as the bytes of their pictures. A book with no
    /// stored cover is not in it.
    public func coverData(for ids: [Int64]) -> [Int64: Data] {
        var found: [Int64: Data] = [:]
        for id in ids { if let cover = service.covers.image(for: id) { found[id] = cover.data } }
        return found
    }

    /// Marks readings as having no known date, or puts their dates back.
    public func setDateUnknown(_ unknown: Bool, forReadings ids: [Int64], restoring dates: [Int64: Date]) throws {
        try store.setDateUnknown(unknown, forReadings: ids, restoring: dates)
    }

    /// The most rows a list has for its books to be asked about one by one.
    static let shortList = 200

    /// Whether a search also finds books by the words of their highlights. The owner's
    /// to turn on: in a library with many highlights they crowd out titles and names.
    private var searchesHighlights = false

    public func setSearchesHighlights(_ on: Bool) {
        searchesHighlights = on
    }

    /// The checks shown only where acted on that something now offers to act on: the
    /// only ones of that kind looked for and listed. None, until the model says.
    private var tidyChecksActedOn: Set<TidyCheck> = []

    public func setTidyChecksActedOn(_ checks: Set<TidyCheck>) {
        tidyChecksActedOn = checks
    }

    private func readRows(for item: SidebarItem, search: String) throws -> [BookRow] {
        if item == .upNext { return try upNextRows(search: search).rows }
        if item == .missingFromSeries { return try missingFromSeriesRows(search: search).rows }
        let isSearching = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var books: [Book]
        if isSearching, item == .allBooks {
            // Among every book, what the search finds is the list: the whole library is
            // not read through to be narrowed down to it.
            books = try store.search(search)
            let found = Set(books.compactMap(\.id))
            let byHighlight = searchesHighlights
                ? try store.bookIds(withHighlightsMatching: search).subtracting(found) : []
            if !byHighlight.isEmpty {
                books += try byHighlight.compactMap { try store.book(id: $0) }
                books.sort { $0.title.compare($1.title, options: .caseInsensitive) == .orderedAscending }
            }
        } else {
            books = try self.books(for: item)
            if isSearching {
                // W2: text with nothing searchable in it matches nothing.
                let matching = try booksMatching(search)
                books = books.filter { $0.id.map(matching.contains) ?? false }
            }
        }
        // W3: one read of every file row and one of the covers folder, however many
        // books there are. For a short list in a large library that is the long way
        // round: its few books are asked about one by one.
        let isShort = books.count <= Self.shortList
        var files: [Int64?: [BookFile]] = [:]
        if isShort {
            for id in books.compactMap(\.id) { files[id] = try store.files(bookId: id) }
        } else {
            files = Dictionary(grouping: try store.allFiles(), by: \.bookId)
        }
        // The highlights are counted once for all the rows.
        let highlights = try store.highlightCounts()
        let covers = isShort ? nil : service.covers.all()
        return books.compactMap { book in
            book.id.map { row(for: book, id: $0, files: files[$0] ?? [], highlights: highlights[$0] ?? 0, covers: covers) }
        }
    }

    /// The books a search finds: by their own details, or, unless that is turned off,
    /// by the words of a highlight.
    private func booksMatching(_ search: String) throws -> Set<Int64> {
        let found = Set(try store.search(search).compactMap(\.id))
        return searchesHighlights ? found.union(try store.bookIds(withHighlightsMatching: search)) : found
    }

    /// The item's books and, when the item is one series, what the catalogue holds
    /// about that series (plan 9, SV5, SV13): read in one turn, so that the books and
    /// the list are of the same moment. Asks nothing of the network.
    public func shownBooks(for item: SidebarItem, search: String) throws -> ShownBooks {
        try seeing(item) { try readShownBooks(for: item, search: search) }
    }

    private func readShownBooks(for item: SidebarItem, search: String) throws -> ShownBooks {
        if item == .upNext {
            let upNext = try upNextRows(search: search)
            var shown = ShownBooks(rows: upNext.rows, series: nil, missingLinks: upNext.links)
            shown.highlightCounts = try store.highlightCounts()
            return shown
        }
        if item == .missingFromSeries {
            let missing = try missingFromSeriesRows(search: search)
            return ShownBooks(rows: missing.rows, series: nil, missingLinks: missing.links)
        }
        let rows = try readRows(for: item, search: search)
        var shown = ShownBooks(rows: rows, series: nil)
        // In the Hidden list, the counts of its own books and of no others.
        shown.highlightCounts = item == .hidden
            ? Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.highlightCount) }).filter { $0.value > 0 }
            : try store.highlightCounts()
        guard case .browse(.series, let name) = item else { return shown }
        let books = try service.librarySeriesBooks(named: name)
        shown.series = ShownSeries(
            name: name, completeness: try service.seriesCompleteness(forSeries: name),
            bookIds: Set(books.map(\.id)))
        return shown
    }

    /// The books the checked series lack, each as a missing row with the series it is
    /// missing from, narrowed to those whose title, author or series contains `search`
    /// when it is not blank.
    private func missingFromSeriesRows(search: String) throws -> (rows: [BookRow], links: [Int64: SeriesLink]) {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [BookRow] = []
        var links: [Int64: SeriesLink] = [:]
        for (entry, link) in try service.missingFromSeries() {
            let row = SeriesRows.row(for: entry, link: link)
            let words = [row.book.title, link.seriesName] + row.book.authors
            guard text.isEmpty || words.contains(where: { $0.localizedCaseInsensitiveContains(text) }) else { continue }
            rows.append(row)
            links[row.id] = link
        }
        return (rows, links)
    }

    /// The lines of Up Next in the list's own order, narrowed to those that match
    /// `search` when it is not blank: a book of the library as its ordinary row, a book
    /// the library does not have as a missing row, with the series it is missing from.
    /// A missing row matches when its title or an author contains the search text.
    private func upNextRows(search: String) throws -> (rows: [BookRow], links: [Int64: SeriesLink]) {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = text.isEmpty ? nil : try booksMatching(search)
        let files = Dictionary(grouping: try store.allFiles(), by: \.bookId)
        let highlights = try store.highlightCounts()
        var rows: [BookRow] = []
        var links: [Int64: SeriesLink] = [:]
        for item in try service.upNext().items {
            switch item {
            case .book(let book):
                guard let id = book.id, matching?.contains(id) ?? true else { continue }
                rows.append(row(for: book, id: id, files: files[id] ?? [], highlights: highlights[id] ?? 0))
            case .missing(let entry, let link):
                let row = SeriesRows.row(for: entry, link: link)
                let words = [row.book.title] + row.book.authors
                guard text.isEmpty || words.contains(where: { $0.localizedCaseInsensitiveContains(text) })
                else { continue }
                rows.append(row)
                links[row.id] = link
            }
        }
        return (rows, links)
    }

    ///
    /// Everything in it is of the books that are not hidden, but for the number of
    /// hidden books itself.
    public func sidebar() throws -> SidebarData {
        var data = try BookScope.visible { try BookScope.readingOnce { try readSidebar() } }
        data.hiddenCount = try store.hiddenBookCount()
        return data
    }

    private func readSidebar() throws -> SidebarData {
        var counts: [SidebarItem: Int] = [:]
        // Counted by the catalogue where it can count: a large library is not read
        // through once for every line of the sidebar.
        for item in SidebarItem.fixed {
            counts[item] = switch item {
            case .allBooks: try store.bookCount()
            case .audiobooks: try store.bookCount(having: .audio)
            case .ebooks: try store.bookIds(having: .ebook).subtracting(try store.comicBookIds()).count
            case .unread: try store.bookCount(readStatus: .unread)
            case .inProgress: try store.bookCount(readStatus: .inProgress)
            case .finished: try store.bookCount(readStatus: .finished)
            case .needsAttention: try store.bookCount(needsAttention: true)
            // A book has highlights when it is counted among those that do.
            case .highlights: try store.highlightCounts().count
            default: try books(for: item).count
            }
        }
        var browse: [BrowseField: [String]] = [:]
        for field in BrowseField.allCases where field != .genre {
            browse[field] = try store.distinctValues(field)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        // G34: the genres that have books, as the list orders them.
        let genres = try service.genreList()
        browse[.genre] = genres.filter { !$0.isHidden && $0.bookCount > 0 }.map(\.name)
        var groupCounts: [GenreGroup: Int] = [:]
        for group in GenreGroup.allCases {
            groupCounts[group] = try service.books(inGroup: group).count
        }
        var data = SidebarData(
            counts: counts, browse: browse, collections: try store.collections(), genres: genres,
            genreGroupCounts: groupCounts, noGenreCount: try service.booksWithNoGenre().count,
            // G13: read from the catalogue alone; no file is opened.
            genreFilesToUpdate: try service.genreFileDifferences().count)
        // What is untidy, a line for each check that finds something.
        let tidy = try service.tidyReport(including: tidyChecksActedOn)
        data.tidy = TidyCheck.allCases.compactMap { check in
            let count = tidy.found[check]?.count ?? 0
            let letOff = tidy.letOff[check]?.count ?? 0
            return count + letOff > 0 ? TidyLine(check: check, count: count, letOff: letOff) : nil
        }
        data.shelves = try service.smartShelves()
        data.shelfCounts = try service.bookCounts(on: data.shelves)
        data.upNextCount = try service.upNext().items.count
        data.missingFromSeriesCount = try service.missingFromSeries().count
        data.upNextQueued = Set(try store.upNextIds())
        data.tags = Set(try store.allTags().compactMap(\.trimmedOrNil))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        data.audioSeconds = try store.totalAudioSeconds()
        data.kindleCount = try store.books(ownedOn: .kindle).count
        data.notDownloadedCount = try store.booksOnAudibleNotDownloaded().count
        data.fields = try store.customFields()
        data.comicCount = try store.bookIds(having: .ebook).intersection(try store.comicBookIds()).count
        data.highlightedCount = try store.highlightCounts().count
        data.diskBytes = knownBytes(of: try store.allFiles())
        return data
    }

    /// The size on disk of these files together, of those whose size is known. Nothing
    /// is asked of the disk here: `filesToLookAt` says what is still to be asked.
    private func knownBytes(of files: [BookFile]) -> Int64 {
        files.reduce(0) { $0 + (keptSizes[$1.path] ?? 0) }
    }

    private func wasAsked(_ file: BookFile) -> Bool {
        file.id.flatMap { askedFiles[$0] } == file.path
    }

    private func keep(size: Int64, ofFile id: Int64, at path: String) {
        askedFiles[id] = path
        keptSizes[path] = size
        awayPaths.remove(path)
    }

    // MARK: Looking at the files behind the list

    /// A file the disk is to be asked about.
    public struct FileToLookAt: Sendable {
        var id: Int64
        var path: String
        var url: URL
    }

    /// What the disk said of one: nil when it cannot be reached.
    public struct FileLook: Sendable {
        var id: Int64
        var path: String
        var size: Int64?
    }

    /// What is known of the library's files on disk.
    public struct FilesOnDisk: Equatable, Sendable {
        /// The size together of the files of the books that are not hidden.
        public var bytes: Int64 = 0
        /// The books with a file outside the library that cannot be reached.
        public var outOfReach: Set<Int64> = []
    }

    /// The files whose size is not known and, with `outsideAgain`, all those outside the
    /// library's folder, as their drives come and go. They are asked about elsewhere
    /// (`AppModel.lookAtFilesBehind`): over a network drive that takes seconds, and the
    /// library must not wait behind it.
    func filesToLookAt(outsideAgain: Bool) throws -> [FileToLookAt] {
        let files = try store.allFiles()
        let ids = Set(files.compactMap(\.id)), paths = Set(files.map(\.path))
        askedFiles = askedFiles.filter { ids.contains($0.key) }
        keptSizes = keptSizes.filter { paths.contains($0.key) }
        awayPaths.formIntersection(paths)
        return files.compactMap { file in
            guard let id = file.id, !wasAsked(file) || (outsideAgain && file.path.hasPrefix("/"))
            else { return nil }
            return FileToLookAt(id: id, path: file.path, url: store.url(for: file))
        }
    }

    /// Keeps what the disk said, and gives what is known now. A file that went away
    /// keeps the size it had.
    func note(_ looks: [FileLook]) throws -> FilesOnDisk {
        for look in looks {
            if let size = look.size {
                keep(size: size, ofFile: look.id, at: look.path)
            } else {
                awayPaths.insert(look.path)
            }
        }
        let bytes = try BookScope.visible { knownBytes(of: try store.allFiles()) }
        let away = awayPaths.isEmpty ? [] : try store.allFiles().filter { $0.path.hasPrefix("/") && isKnownAway($0) }
        return FilesOnDisk(bytes: bytes, outOfReach: Set(away.compactMap(\.bookId)))
    }

    private func isKnownAway(_ file: BookFile) -> Bool {
        awayPaths.contains(file.path)
    }

    /// One file's size on disk, asked once and kept for as long as the file is at the
    /// same place. A file that only changed inside (its tags rewritten) keeps the size it had.
    private func size(of file: BookFile) -> Int64 {
        if wasAsked(file), let known = keptSizes[file.path] { return known }
        // A file not there to ask (a drive away) counts as nothing now, and is asked again.
        guard let found = askFile(store.url(for: file)) else { return 0 }
        if let id = file.id { keep(size: found, ofFile: id, at: file.path) }
        return found
    }

    // MARK: Genres

    /// The library's list of genres, each with its number of books.
    public func genreList() throws -> [GenreEntry] {
        try BookScope.visible { try service.genreList() }
    }

    /// G22: adds a genre of the owner's own to a group, and returns its name as listed
    /// (`LibraryService.addGenre`).
    public func addGenre(_ name: String, group: GenreGroup) throws -> String {
        try service.addGenre(name, group: group)
    }

    /// G23–G27: one change to the list of genres, as one operation that Undo reverses.
    public func changeGenreList(_ change: GenreListChange) throws {
        switch change {
        case .rename(let name, let new): try service.renameGenre(name, to: new)
        case .merge(let name, let other): try service.mergeGenre(name, into: other)
        case .move(let name, let group): try service.moveGenre(name, to: group)
        case .delete(let name): try service.deleteGenre(name)
        case .reset: try service.resetBuiltInGenreNames()
        }
    }

    /// G13, G14: the books whose files hold another genre tag than would be written.
    /// Reads the catalogue only. Hidden books are not listed, and so are not written.
    public func genreFileDifferences() throws -> [LibraryService.GenreFileDifference] {
        try BookScope.visible { try service.genreFileDifferences() }
    }

    /// G14: writes the books' genres into their files, as one operation that Undo reverses.
    public func updateGenreFiles(_ bookIds: [Int64]) throws -> [SaveOutcome] {
        let ids = self.bookIds(bookIds)
        guard !ids.isEmpty else { return [] }
        return try service.updateGenreFiles(ids)
    }

    /// G29: the books Fill in Genres covers. Hidden books are not among them.
    public func genreFillCandidates(includingGeneral: Bool) throws -> [GenreFillBook] {
        try BookScope.visible { try service.genreFillCandidates(includingGeneral: includingGeneral) }
    }

    /// G30: what looks genres up, with the library's list as it is now. It does not run
    /// on the actor: the library goes on answering while a source is slow.
    public func genreFill() throws -> GenreFill {
        GenreFill(lookup: lookup.withLock { $0 }, listing: try service.genreListing())
    }

    /// G33: gives the chosen books their genres, as one operation that Undo reverses.
    public func applyGenres(_ chosen: [GenreChoice]) throws -> [SaveOutcome] {
        let chosen = chosen.filter { isBookId($0.bookId) }
        guard !chosen.isEmpty else { return [] }
        return try service.applyGenres(chosen)
    }

    // MARK: An Audible account's library

    /// Brings an Audible account's library in, or with `apply` false only says what
    /// doing so would do.
    public func audibleLibraryReport(
        _ books: [AudibleOwnedBook], store: AudibleStore, apply: Bool
    ) throws -> AudibleLibraryReport {
        try service.bringInAudibleLibrary(books, store: store, apply: apply)
    }

    /// The books owned on Audible that have no cover stored, each with its Audible ID.
    public func audibleBooksWithoutCover() throws -> [(bookId: Int64, asin: String)] {
        try service.audibleBooksWithoutCover()
    }

    // MARK: An Amazon account's Kindle library

    /// Brings an account's Kindle library in, or with `apply` false only says what
    /// doing so would do.
    public func kindleLibraryReport(_ books: [KindleOwnedBook], apply: Bool) throws -> KindleLibraryReport {
        try service.bringInKindleLibrary(books, apply: apply)
    }

    /// The books owned on Kindle that have no cover stored, each with its Kindle IDs,
    /// in capitals. An ID a book has anywhere else is left out: it is not a Kindle ID.
    public func kindleBooksWithoutCover() throws -> [(bookId: Int64, itemIds: [String])] {
        try Set(service.booksOwnedElsewhereWithoutCover()).sorted().compactMap { id in
            guard let book = try store.book(id: id) else { return nil }
            let ids = book.externalCopies.filter { $0.kind == .kindle }.compactMap { $0.itemId?.trimmedOrNil?.uppercased() }
            return ids.isEmpty ? nil : (id, ids)
        }
    }

    // MARK: Command palette

    /// Every book the library shows, as a line of the palette: its title, and who wrote it.
    public func paletteBooks() throws -> [PaletteItem] {
        try service.store.books().compactMap { book in
            guard let id = book.id else { return nil }
            return PaletteItem(
                id: "book.\(id)", kind: .book, title: book.title.trimmedOrNil ?? "Untitled book",
                subtitle: book.authors.isEmpty ? PaletteText.book : book.authors.joined(separator: ", "), action: .book(id))
        }
    }

    // MARK: Passport

    /// What a book's passport is made of: the editions of its work that the library
    /// shows, each with its files, and the history of them all.
    public func passportParts(forBook bookId: Int64) throws -> (editions: [PassportEdition], events: [BookEvent])? {
        guard isBookId(bookId), let book = try service.store.book(id: bookId) else { return nil }
        var books = [book]
        if let key = book.workKey {
            books += try service.store.books().filter { $0.workKey == key && $0.id != bookId }
        }
        var editions: [PassportEdition] = []
        var events: [BookEvent] = []
        var seen: Set<Int64> = []
        for book in books {
            guard let id = book.id else { continue }
            editions.append(PassportEdition(book: book, files: try service.store.files(bookId: id)))
            // An entry merged into two editions is told once.
            for event in try service.store.events(forBook: id) where event.id.map({ seen.insert($0).inserted }) ?? true {
                events.append(event)
            }
        }
        return (editions, events)
    }

    // MARK: Highlights

    /// A book's highlights, in the order of the book.
    public func highlights(forBook bookId: Int64) throws -> [Highlight] {
        guard isBookId(bookId) else { return [] }
        return try service.highlights(forBook: bookId)
    }

    /// The marks other people made of a book on their devices, by person and then in the order of the book.
    public func marksOfOthers(ofBook bookId: Int64) throws -> [PatronMark] {
        guard isBookId(bookId) else { return [] }
        return try service.marksOfOthers(ofBook: bookId)
    }

    /// Adds a highlight of the owner's own to a book: a passage, a note, or both.
    public func addHighlight(text: String, note: String?, toBook bookId: Int64) throws {
        guard isBookId(bookId) else { throw LibraryError.bookNotFound(bookId) }
        try service.addHighlight(text: text, note: note, toBook: bookId)
    }

    /// Changes the note on a highlight; a blank one takes it away.
    public func setNote(_ note: String?, onHighlight id: Int64) throws {
        try service.setNote(note, onHighlight: id)
    }

    public func deleteHighlight(id: Int64) throws {
        try service.deleteHighlight(id: id)
    }

    /// Brings books' highlights in, or with `apply` false only says what doing so would do.
    public func highlightsReport(_ books: [HighlightedBook], apply: Bool) throws -> HighlightsReport {
        try service.bringInHighlights(books, apply: apply)
    }

    /// The books owned on Audible that have an Audible ID, by title: those whose marks
    /// can be asked for.
    public func audibleBooksForMarks() throws -> [AudibleMarkedBook] {
        try store.books(ownedOn: .audible).compactMap { book in
            let ids = book.externalCopies.filter { $0.kind == .audible }.map(\.itemId) + [book.asin]
            guard let asin = ids.lazy.compactMap({ $0?.trimmedOrNil }).first else { return nil }
            return AudibleMarkedBook(title: book.title, authors: book.authors, asin: asin)
        }
    }

    /// The books owned elsewhere that have no cover stored, each with the IDs it is
    /// known by where it is owned, in capitals.
    public func booksOwnedElsewhereWithoutCover() throws -> [(bookId: Int64, itemIds: [String])] {
        try Set(service.booksOwnedElsewhereWithoutCover()).sorted().compactMap { id in
            guard let book = try store.book(id: id) else { return nil }
            let ids = (book.externalCopies.map(\.itemId) + [book.asin]).compactMap { $0?.trimmedOrNil?.uppercased() }
            return ids.isEmpty ? nil : (id, ids)
        }
    }

    /// Stores a cover for a book that has none. False when it has one, or is not there.
    public func setCoverIfNone(_ cover: CoverImage, for bookId: Int64) throws -> Bool {
        guard isBookId(bookId) else { return false }
        return try service.setCoverIfNone(cover, for: bookId)
    }

    /// G20, GP10: what a lookup found, with every result's genres named as the
    /// library's list names them: before any of it is shown or stored.
    public func inLibraryGenres(_ results: LookupResults) -> LookupResults {
        var results = results
        results.candidates = results.candidates.map(inLibraryGenres)
        return results
    }

    /// The same for one result.
    public func inLibraryGenres(_ candidate: LookupCandidate) -> LookupCandidate {
        var candidate = candidate
        candidate.metadata.genres = service.listedGenres(candidate.metadata.genres)
        return candidate
    }

    /// The book and its files as they are now; nil when no book has that id.
    public func detail(bookId: Int64) throws -> BookDetail? {
        guard isBookId(bookId), let book = try store.book(id: bookId) else { return nil }
        let files = try store.files(bookId: bookId)
        var fileRows = files.compactMap { file -> FileRow? in
            guard let id = file.id else { return nil }
            let url = store.url(for: file)
            var row = FileRow(
                id: id, file: file, url: url, name: url.lastPathComponent,
                // A file on a drive that is away is not a missing file.
                isMissing: store.booksAreReachable && DriveProbe.shared.answers(url)
                    && !FileManager.default.fileExists(atPath: url.path),
                // A file of a format this version does not know stays what it is.
                allowedRoles: file.format.isKnown ? FileRow.allowedRoles(for: file.format) : [file.role])
            row.isKeptOutside = book.keptOutside
            return row
        }
        let firstAudio = files.first { $0.role == .audio }.map { store.url(for: $0) }
        let chapters = firstAudio.flatMap { DriveProbe.shared.answers($0) ? try? FileMetadataIO().read($0).chapters : nil } ?? []
        // The chapters are those of the first audio file, and say where in it damage is.
        if let first = fileRows.firstIndex(where: { $0.file.role == .audio }) { fileRows[first].chapters = chapters }
        let collectionIds = try store.collectionIds(ofBook: bookId)
        let highlights = try store.highlights(forBook: bookId)
        var detail = BookDetail(
            row: row(for: book, id: bookId, files: files, highlights: highlights.count, asksDisk: true), files: fileRows,
            chapterCount: chapters.count, collectionIds: collectionIds)
        detail.highlights = highlights
        detail.othersMarkCounts = Dictionary(
            grouping: try service.marksOfOthers(ofBook: bookId), by: \.patronId).mapValues(\.count)
        detail.readings = try store.readings(forBook: bookId)
        detail.sessions = try store.readingSessions(forBook: bookId)
        detail.chapters = ChapterLine.lines(chapters)
        detail.missingForFiling = try service.tokensMissingForFiling(book, files: files)
        // FL14
        detail.unfiledReason = try service.unfiledReason(for: bookId)
        // PH29
        detail.lastSent = try service.sentRecords(for: bookId).first?.sentAt
        // MG5. A hidden book is not named on a book that is not hidden.
        if let other = try service.bookUsingFolder(of: bookId), let otherId = other.id,
           !other.isHidden || book.isHidden {
            detail.mergeOffer = MergeOffer(bookId: otherId, title: other.title)
        }
        // A hidden edition is not named on a book that is not hidden.
        detail.otherEditions = try service.otherEditions(ofBook: bookId)
            .filter { !$0.isHidden || book.isHidden }
            .map { other in
                let title = other.title.trimmedOrNil ?? "Untitled book"
                return LibraryService.whatSetsApart(other, from: book).map { "\(title) (\($0))" } ?? title
            }
        return detail
    }

    /// Lets books off a check of the library's tidiness, or puts them back under it.
    public func setTidyIgnored(_ ignored: Bool, check: TidyCheck, bookIds: [Int64]) throws {
        try service.setTidyIgnored(ignored, check: check, bookIds: bookIds.filter(isBookId))
    }

    /// Puts back under a check every book that was let off it and that it would still list.
    public func putBackTidy(check: TidyCheck) throws {
        try service.setTidyIgnored(
            false, check: check, bookIds: try service.tidyReport(including: tidyChecksActedOn).letOff[check] ?? [])
    }

    /// Ties these books together as editions of one work.
    public func linkEditions(_ ids: [Int64]) throws {
        try service.linkEditions(ids.filter(isBookId))
    }

    /// Unties a book from the other editions it was tied to.
    public func unlinkEdition(_ id: Int64) throws {
        guard isBookId(id) else { return }
        try service.unlinkEdition(id)
    }

    // MARK: The owner's own fields

    /// Keeps a field: a new one goes last; one with a number replaces what was kept under it.
    @discardableResult
    public func saveCustomField(_ field: CustomField) throws -> CustomField {
        try store.save(field)
    }

    /// Takes a field away. No book's file is touched: the values were in the catalogue alone.
    public func deleteCustomField(id: Int64) throws {
        try store.deleteCustomField(id: id)
    }

    public func orderCustomFields(_ ids: [Int64]) throws {
        try store.orderCustomFields(ids)
    }

    /// The pattern the library files its books by.
    public func folderPattern() throws -> FolderPattern {
        try service.folderPattern()
    }

    /// The folder a new book with these details would be filed in under the library's
    /// folder pattern; nil when it cannot be filed.
    /// - Parameter kind: What kind of book its files make it.
    public func plannedFolder(for metadata: BookMetadata, kind: BookKind) -> String? {
        service.plannedFolder(for: metadata, kind: kind)
    }

    /// The folder a book that has no files yet would be filed in if these were its
    /// first files: from its details, with what they lack read from the files.
    public func plannedFolder(for metadata: BookMetadata, firstFiles: [CandidateFile]) -> String? {
        service.plannedFolder(for: metadata, firstFiles: firstFiles)
    }

    /// FL14: where the first files of each book that has none would be filed, or why
    /// the import would refuse them: a book is never filed into another book's folder.
    /// In their order; the library's folders are read once for all of them.
    public func plannedFirstFilings(for asked: [(book: Book, firstFiles: [CandidateFile])]) -> [PlannedFirstFiling] {
        let planned = asked.map { (folder: service.plannedFolder(for: $0.book.metadata, firstFiles: $0.firstFiles), book: $0.book, kind: BookKind(of: $0.firstFiles)) }
        return refused(planned.map { ($0.folder, $0.book.id, $0.kind) }, reason: LibraryService.folderTakenReason)
    }

    /// FP41: where a new book with each set of details would be filed, or why the
    /// import would refuse it: a new book is never filed into another book's folder.
    /// In their order; the library's folders are read once for all of them.
    public func plannedNewFilings(for asked: [(metadata: BookMetadata, kind: BookKind)]) -> [PlannedFirstFiling] {
        refused(asked.map { (service.plannedFolder(for: $0.metadata, kind: $0.kind), nil, $0.kind) },
                reason: LibraryService.newBookFolderTakenReason)
    }

    /// Each planned folder, or `reason` where it is another book's.
    private func refused(_ planned: [(folder: String?, than: Int64?, kind: BookKind)], reason: String) -> [PlannedFirstFiling] {
        let named = planned.compactMap { entry in entry.folder.map { (folder: $0, than: entry.than, kind: entry.kind) } }
        var taken = service.areFoldersOfAnotherBook(named).makeIterator()
        return planned.map { entry in
            guard let folder = entry.folder else { return PlannedFirstFiling(folder: nil, refusal: nil) }
            return taken.next() == true
                ? PlannedFirstFiling(folder: nil, refusal: reason)
                : PlannedFirstFiling(folder: folder, refusal: nil)
        }
    }

    /// Whether the library's stored folder pattern is one this version cannot read.
    public func storedFolderPatternIsUnreadable() throws -> Bool {
        try service.storedFolderPatternIsUnreadable()
    }

    /// FL3: the first book of the library, by title, that is in a series: what a
    /// layout is shown with. Nil when no book is in one. Reads the catalogue only.
    /// Never a hidden book.
    public func layoutSample() throws -> LayoutSample? {
        guard let book = try BookScope.visible({ try store.firstBookInASeries() }), let id = book.id
        else { return nil }
        return LayoutSample(
            metadata: book.metadata, hasAudio: try store.files(bookId: id).contains { $0.role == .audio })
    }

    // MARK: Folder layout

    /// What changing the library's folder pattern would do. Changes nothing.
    public func planLayoutChange(to pattern: FolderPattern) throws -> LayoutChangePlan {
        try service.planLayoutChange(to: pattern)
    }

    /// Changes the library's folder pattern and moves its book folders, as one
    /// operation that Undo reverses. Returns what was done.
    public func applyLayoutChange(to pattern: FolderPattern) throws -> LayoutChangePlan {
        try service.applyLayoutChange(to: pattern)
    }

    /// FL12: whether a change of folder layout that was interrupted is still to be put
    /// right: while it is, the library refuses everything that changes its files.
    public func hasInterruptedLayoutChange() -> Bool {
        service.hasInterruptedLayoutChange
    }

    /// FL13: gives up on putting right a change of folder layout that was interrupted
    /// (`LibraryService.discardInterruptedLayoutChange`).
    public func discardInterruptedLayoutChange() throws {
        try service.discardInterruptedLayoutChange()
    }

    /// Whether a merge of books that was interrupted is still to be put right: while it
    /// is, the library refuses everything that changes its files.
    public func hasInterruptedMerge() -> Bool {
        service.hasInterruptedMerge
    }

    /// Gives up on putting right a merge of books that was interrupted
    /// (`LibraryService.discardInterruptedMerge`).
    public func discardInterruptedMerge() throws {
        try service.discardInterruptedMerge()
    }

    /// The same two for a mend of audio files that was interrupted.
    public func hasInterruptedMend() -> Bool {
        service.hasInterruptedMend
    }

    public func discardInterruptedMend() throws {
        try service.discardInterruptedMend()
    }

    /// Notes that the owner is told of these files from before a re-encode, which are all there
    /// are now, and gives those not told of before. Each is noted by a short digest of its
    /// place, as there can be thousands.
    func tellOriginals(_ urls: [URL]) throws -> [URL] {
        let key = "toldReencodeOriginals"
        let known = try store.note(key) ?? ""
        let told = Set(known.split(separator: " ").map(String.init))
        let digests = urls.map { url in
            SHA256.hash(data: Data(store.storedPath(for: url).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let now = Set(digests).sorted().joined(separator: " ")
        if now != known { try store.setNote(key, to: now.isEmpty ? nil : now) }
        return zip(urls, digests).filter { !told.contains($1) }.map(\.0)
    }

    /// The same two for an order of parts that was interrupted.
    public func hasInterruptedPartsOrder() -> Bool {
        service.hasInterruptedPartsOrder
    }

    public func discardInterruptedPartsOrder() throws {
        try service.discardInterruptedPartsOrder()
    }

    private func books(for item: SidebarItem) throws -> [Book] {
        switch item {
        case .allBooks: try store.books()
        case .audiobooks: try store.books(having: .audio)
        case .ebooks:
            try { comics in try store.books(having: .ebook).filter { !comics.contains($0.id ?? 0) } }(try store.comicBookIds())
        case .comics:
            try { comics in try store.books(having: .ebook).filter { comics.contains($0.id ?? 0) } }(try store.comicBookIds())
        case .onAudible: try store.books(ownedOn: .audible)
        case .onKindle: try store.books(ownedOn: .kindle)
        case .notDownloaded: try store.booksOnAudibleNotDownloaded()
        case .highlights: try service.booksWithHighlights()
        case .unread: try store.books(readStatus: .unread)
        case .inProgress: try store.books(readStatus: .inProgress)
        case .finished: try store.books(readStatus: .finished)
        case .needsAttention: try store.books(needsAttention: true)
        case .browse(let field, let value): try store.books(where: field, equals: value)
        case .genreGroup(let group): try books(withIds: try service.books(inGroup: group))
        case .noGenre: try books(withIds: try service.booksWithNoGenre())
        case .collection(let id): try store.books(inCollection: id)
        // The library's own books of the list; its rows are made by `upNextRows`.
        case .upNext:
            try service.upNext().items.compactMap { item in
                if case .book(let book) = item { return book }
                return nil
            }
        // None of its lines is a book of the library.
        case .missingFromSeries: []
        // A shelf that is gone holds nothing.
        case .shelf(let id):
            try service.smartShelves().first { $0.id == id }.map { try service.books(on: $0) } ?? []
        // What one check of the library's tidiness finds.
        case .tidy(let check): try books(withIds: try service.tidyFindings(including: tidyChecksActedOn)[check] ?? [])
        // The inbox lists arrivals, which are not yet books.
        case .inbox, .statistics, .badges: []
        // The books a figure of the Statistics page opened.
        case .statisticsBooks: try books(withIds: statisticsBookIds)
        // Asked for by name: these are the books every other list leaves out.
        case .hidden: try store.hiddenBooks()
        }
    }

    /// These books, in the store's order (by title).
    private func books(withIds ids: [Int64]) throws -> [Book] {
        let wanted = Set(ids)
        return try store.books().filter { $0.id.map(wanted.contains) ?? false }
    }

    private func row(
        for book: Book, id: Int64, files: [BookFile], highlights: Int,
        covers: [Int64: (url: URL, modified: Date)]? = nil, asksDisk: Bool = false
    ) -> BookRow {
        var formats: [FileFormat] = []
        for file in files where file.role != .extra && !formats.contains(file.format) {
            formats.append(file.format)
        }
        // From the one reading of the covers folder when the caller made one; a single
        // row asks for its own.
        let stored = covers.map { $0[id] } ?? service.covers.url(for: id).map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        let cover = stored?.url
        let coverModified = stored?.modified
        var row = BookRow(
            id: id, book: book,
            // As the store lists them: a book owned elsewhere as an audiobook is one.
            hasAudio: files.contains { $0.role == .audio } || book.externalCopies.contains { $0.form == .audio },
            hasEbook: files.contains { $0.role == .ebook } || book.externalCopies.contains { $0.form == .ebook },
            formats: formats,
            coverURL: cover,
            coverModified: coverModified,
            hasWriteProblem: files.contains { $0.writeProblem != nil },
            // A file left where it was found is recorded by its whole path.
            outsideFiles: files.filter { $0.path.hasPrefix("/") }.map { store.url(for: $0).path },
            hasFiles: !files.isEmpty,
            lengthProblemFiles: files.filter { $0.lengthProblem != nil }.count,
            repairableLengthFiles: files.filter { $0.lengthProblem?.repairable == true }.count,
            unmeasuredLengthFiles: files.filter { $0.lengthUnmeasured != nil }.count)
        row.highlightCount = highlights
        // Only for a book kept outside: whether its files are where they were left. A list
        // goes by what is known; the disk is asked only for a book looked at by itself.
        if book.keptOutside {
            row.isOutOfReach = files.contains { asksDisk ? askFile(store.url(for: $0)) == nil : isKnownAway($0) }
        }
        return row
    }

    /// For each half-moved file, the name of the file it very likely was: the one file
    /// of a library book that is missing from the folder it lies in, when that folder
    /// has exactly one missing file and one half-moved file. (A file is set aside under
    /// a hidden name in the folder it was going to, which is most often its own.)
    public func likelyNames(ofStranded files: [URL]) throws -> [URL: String] {
        guard !files.isEmpty else { return [:] }
        func folder(_ url: URL) -> String {
            url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        }
        var missing: [String: [String]] = [:]
        for row in try store.allFiles() {
            let url = store.url(for: row)
            if !FileManager.default.fileExists(atPath: url.path) {
                missing[folder(url), default: []].append(url.lastPathComponent)
            }
        }
        let stranded = Dictionary(grouping: files, by: folder)
        var names: [URL: String] = [:]
        for (place, here) in stranded where here.count == 1 {
            if let gone = missing[place], gone.count == 1 { names[here[0]] = gone[0] }
        }
        return names
    }

    /// Works out the content print of a few library files that have none yet.
    /// - Returns: How many were done; 0 when nothing is left that can be done now.
    /// Counts the words of a few more ebooks that have not been counted; 0 when none are left.
    public func countWords() throws -> Int {
        try service.countWords(limit: 10)
    }

    public func fillInContentPrints() throws -> Int {
        try service.fillInContentPrints(limit: 20)
    }

    // MARK: Importing

    /// Scans what was dropped. Each candidate comes with the cover of its first audio or
    /// ebook file that has one (a file that cannot be read has none) and the library book
    /// it most likely belongs to.
    ///
    /// - Parameter progress: Told now and then how many of the files found have been
    ///   held against the library's, and how many there are.
    public func prepareImport(
        _ urls: [URL], progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil
    ) throws -> ImportScan {
        let scan = service.scan(urls, progress: progress)
        let seeds = try seeds(for: scan.candidates)
        return ImportScan(
            seeds: seeds, skipped: scan.skipped, alreadyInLibrary: scan.alreadyInLibrary,
            libraryNotCompared: scan.libraryNotCompared)
    }

    /// Reads a calibre library for importing: its books as `prepareImport(_:)` gives
    /// them, with what calibre says of each beyond its files. Nothing is changed, here
    /// or there. Hidden books are seen too, so that one of them is not brought in twice.
    public func prepareCalibreImport(_ folder: URL) throws -> CalibreImportScan {
        let read = try service.scanCalibreLibrary(folder)
        let seeds = try seeds(for: read.scan.candidates)
        return CalibreImportScan(
            scan: ImportScan(
                seeds: seeds, skipped: read.scan.skipped, alreadyInLibrary: read.scan.alreadyInLibrary,
                libraryNotCompared: read.scan.libraryNotCompared),
            extras: read.extras, withoutFiles: read.withoutFiles, formatsLeftOut: read.formatsLeftOut,
            columns: read.columns)
    }

    /// Gives a book that was imported from calibre what calibre said of it beyond its
    /// files. It only adds: what the book has is never lost.
    public func applyCalibreExtras(
        _ extras: CalibreExtras, toBook bookId: Int64, choices: [String: CalibreColumnChoice] = [:]
    ) throws {
        try service.apply(extras, toBook: bookId, choices: choices)
    }

    /// The candidates with what the review shows beside each. The library is read once
    /// to match them all.
    private func seeds(for candidates: [CandidateBook]) throws -> [ImportSeed] {
        let reader = FileMetadataIO()
        let matches = try importMatches(for: candidates.map(\.metadata))
        return zip(candidates, matches).map { seed(for: $0, match: $1, reader: reader) }
    }

    /// The candidate with what the review shows beside it.
    private func seed(for candidate: CandidateBook, match: ImportMatch?, reader: FileMetadataIO) -> ImportSeed {
        // A file kept in iCloud and not fetched is not read here: that would fetch it.
        let embedded = candidate.files.lazy
            .filter { $0.role != .extra && BookScanner.isOnThisMac($0.url) }
            .compactMap { (try? reader.read($0.url))?.cover }
            .first
        // Failing a cover in the files, the picture found beside the book.
        let beside = embedded == nil ? Self.picture(at: candidate.coverBeside) : nil
        var seed = ImportSeed(
            candidate: candidate, cover: embedded ?? beside, match: match,
            measuredAudio: Self.measuredAudio(of: candidate, reader: reader))
        seed.coverIsFromBeside = beside != nil
        return seed
    }

    /// The picture in a file beside a book, when it is one a cover can be: a JPEG or a
    /// PNG of no more than 20 MB that is on this Mac.
    static func picture(at url: URL?) -> CoverImage? {
        guard let url, BookScanner.isOnThisMac(url),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= 20_000_000,
              let data = try? Data(contentsOf: url)
        else { return nil }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return CoverImage(data: data, mime: "image/jpeg") }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return CoverImage(data: data, mime: "image/png") }
        return nil
    }

    /// The length of the candidate's audio when it is one file whose length could be
    /// measured. The parts of a book in several files are not read here.
    private static func measuredAudio(of candidate: CandidateBook, reader: FileMetadataIO) -> MeasuredAudio? {
        let audio = candidate.files.filter { $0.role == .audio }
        guard audio.count == 1, BookScanner.isOnThisMac(audio[0].url),
              let contents = try? reader.read(audio[0].url), !contents.lengthCouldNotBeMeasured,
              let seconds = contents.metadata.durationSeconds, seconds.isFinite, seconds > 0
        else { return nil }
        return MeasuredAudio(file: audio[0].url, seconds: seconds)
    }

    /// As `prepareImport(_:)` for files found loose in the library folder: a folder in
    /// which no library book has a file is scanned as a folder (`UntrackedInputs`), so
    /// that the parts of one audiobook are one candidate.
    public func prepareImport(
        untracked files: [URL], progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil
    ) throws -> ImportScan {
        let tracked = try store.allFiles().map { store.url(for: $0) }
        return try prepareImport(
            UntrackedInputs.grouped(untracked: files, tracked: tracked, root: store.libraryRoot), progress: progress)
    }

    /// Whether every one of these files is inside the library folder, however it is spelled.
    public func areInsideLibrary(_ files: [URL]) -> Bool {
        files.allSatisfy { !store.storedPath(for: $0).hasPrefix("/") }
    }

    /// The library book a candidate with these details would be added to: the one with
    /// the same Audible ID, else the same title and first author; nil when neither.
    public func existingMatch(for metadata: BookMetadata) throws -> Book? {
        try service.existingMatch(for: metadata)
    }

    /// IH1, IH3: the library book a candidate with these details may be added to, sure
    /// or only possible (`LibraryService.existingMatches(for:)`), with what the review
    /// needs to know of that book's files; nil when there is none.
    public func importMatch(for metadata: BookMetadata) throws -> ImportMatch? {
        try importMatches(for: [metadata])[0]
    }

    /// `importMatch(for:)` for many sets of details at once, in their order. The library
    /// is read once for all of them, not once for each.
    public func importMatches(for list: [BookMetadata]) throws -> [ImportMatch?] {
        try service.existingMatches(for: list).map { try $0.map(importMatch(describing:)) }
    }

    /// What the review needs to know of a matched book's files.
    private func importMatch(describing match: ExistingMatch) throws -> ImportMatch {
        let files = try match.book.id.map { try store.files(bookId: $0) } ?? []
        var found = ImportMatch(
            book: match.book, strength: match.strength,
            hasAudio: files.contains { $0.role == .audio },
            hasPDFEbook: files.contains { $0.role == .ebook && $0.format == .pdf })
        let audio = files.filter { $0.role == .audio }
        found.audioText = AudioCopyText.text(
            formats: audio.map(\.format), urls: audio.map { store.url(for: $0) }, seconds: match.book.durationSeconds)
        found.ebookText = EbookCopyText.text(formats: files.filter { $0.role == .ebook }.map(\.format))
        return found
    }

    public func importItems(
        _ items: [ImportItem], options: ImportOptions, progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> ImportResult {
        try service.importItems(items, options: options, progress: progress)
    }

    // MARK: Audiobookshelf

    /// Which of a server's books the library has, by the server's id of each.
    public func audiobookshelfMatches(_ listed: [AudiobookshelfListed]) throws -> [String: Int64] {
        try service.audiobookshelfMatches(listed)
    }

    /// Brings one book of a server in, with what its listener heard and marked.
    public func bringInAudiobookshelf(
        _ book: AudiobookshelfBook, files: [URL], cover: Data?, existing: Int64?, progress: AudiobookshelfProgress?,
        bookmarks: [AudiobookshelfBookmark]
    ) throws -> AudiobookshelfOutcome {
        try service.bringInAudiobookshelf(book, files: files, cover: cover, existing: existing, progress: progress, bookmarks: bookmarks)
    }

    // MARK: Changing

    public func save(_ edits: [BookEdit]) throws -> [SaveOutcome] {
        let edits = edits.filter { isBookId($0.bookId) }
        guard !edits.isEmpty else { return [] }
        return try service.save(edits)
    }

    public func rewriteTags(for bookIds: [Int64]) throws -> [SaveOutcome] {
        let ids = self.bookIds(bookIds)
        guard !ids.isEmpty else { return [] }
        return try service.rewriteTags(for: ids)
    }

    public func repairLengthHeaders(for bookIds: [Int64]) throws -> [SaveOutcome] {
        let ids = self.bookIds(bookIds)
        guard !ids.isEmpty else { return [] }
        return try service.repairLengthHeaders(for: ids)
    }

    /// Makes an EPUB of each book's ebook, one book after another, and adds it to the
    /// book beside the original. A book that has nothing to convert is passed over and
    /// has no outcome; a book that fails does not stop the ones after it.
    ///
    /// Blocks while the converter runs: seconds for most books, a minute or more for a
    /// large one.
    public func convertToEPUB(bookIds: [Int64], with converter: any EbookConverter) -> [EPUBConversionOutcome] {
        var outcomes: [EPUBConversionOutcome] = []
        for id in self.bookIds(bookIds) {
            do {
                guard try service.fileToConvert(ofBook: id) != nil else { continue }
                let done = try service.convertToEPUB(bookId: id, with: converter)
                let name = store.url(for: done.file).lastPathComponent
                outcomes.append(EPUBConversionOutcome(bookId: id, result: .converted(fileName: name)))
            } catch ConversionError.nothingToConvert {
                continue
            } catch let error as ConversionError {
                outcomes.append(EPUBConversionOutcome(bookId: id, result: .notConverted(error)))
            } catch {
                outcomes.append(EPUBConversionOutcome(bookId: id, result: .problem(UserMessage.text(for: error))))
            }
        }
        return outcomes
    }

    // MARK: Send to Phone

    /// Whether the book can be sent to the phone, what to warn of, and which files
    /// would go. Only reads: it may read an MP3 through to measure it.
    public func sendCompanions(for bookId: Int64) throws -> SendCompanions {
        try service.sendCompanions(for: bookId)
    }

    public func sendCheck(for bookId: Int64) throws -> SendCheck {
        guard isBookId(bookId) else { throw LibraryError.bookNotFound(bookId) }
        return try service.sendCheck(for: bookId)
    }

    /// The one file to send for a checked book, made in `folder` when it is a copy or
    /// a zip: a folder outside the library, new for this send. No library file is changed.
    public func prepareSend(for check: SendCheck, options: SendOptions, in folder: URL) throws -> PreparedSend {
        try service.prepareSend(for: check, options: options, in: folder)
    }

    // MARK: Sending to a Kindle

    /// What of the book can be sent to a Kindle, with the name and the size of the
    /// file when there is one. Changes nothing.
    public func kindleOffer(ofBook bookId: Int64) throws -> KindleOffer {
        guard isBookId(bookId) else { return KindleOffer(choice: .nothing) }
        let choice = try service.kindleChoice(ofBook: bookId)
        guard case .file(let file) = choice else { return KindleOffer(choice: choice) }
        let url = store.url(for: file)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return KindleOffer(choice: choice, fileName: url.lastPathComponent, bytes: bytes)
    }

    /// A copy of the file, named by the book's title, in a new folder under `root`,
    /// which is a temporary folder. The library's file is only read.
    public func stageForKindle(_ file: BookFile, title: String, under root: URL) throws -> URL {
        try service.stageForKindle(file, title: title, under: root)
    }

    /// Records that the book was sent. Not something Undo reverses.
    public func recordSent(bookId: Int64, method: SendMethod, fingerprint: SendFingerprint, at date: Date) throws {
        guard isBookId(bookId) else { return }
        try service.recordSent(bookId: bookId, method: method, fingerprint: fingerprint, at: date)
    }

    // MARK: Merging

    /// What merging these entries would do, with what the sheet says of each entry.
    /// Changes nothing. Ids that are no book's are left out.
    public func planMerge(bookIds: [Int64], keep: Int64?, roles: [Int64: FileRole]) throws -> MergeReading {
        let ids = self.bookIds(bookIds)
        let plan = try service.planMerge(bookIds: ids, keep: keep, roles: roles)
        var seen = Set<Int64>()
        var entries: [MergeEntryFacts] = []
        for id in ids where seen.insert(id).inserted {
            guard let book = try store.book(id: id) else { continue }
            entries.append(
                MergeEntryFacts(
                    id: id, title: book.title, authors: book.authors,
                    roles: try store.files(bookId: id).map(\.role)))
        }
        var reading = MergeReading(plan: plan, entries: entries)
        // Two entries that differ in language, narrator or kind are two editions.
        let books = try entries.compactMap { try store.book(id: $0.id) }
        outer: for (index, book) in books.enumerated() {
            for other in books[(index + 1)...] {
                guard let difference = LibraryService.differAsEditions(book, other) else { continue }
                reading.setsApart = difference
                break outer
            }
        }
        return reading
    }

    /// MG5: how the offer to merge `bookId` with `otherId` stands now.
    public func mergeOfferStanding(for bookId: Int64, with otherId: Int64) throws -> MergeOfferStanding {
        guard try store.book(id: otherId) != nil else { return .otherGone }
        return try service.bookUsingFolder(of: bookId)?.id == otherId ? .holds : .changed
    }

    /// Makes the entries one book, as one operation that Undo reverses. Returns the
    /// kept book's id.
    public func mergeBooks(_ bookIds: [Int64], keep: Int64, roles: [Int64: FileRole]) throws -> Int64 {
        try service.mergeBooks(self.bookIds(bookIds), keep: keep, roles: roles)
    }

    public func setRole(_ role: FileRole, forFile fileId: Int64) throws {
        try service.setRole(role, forFile: fileId)
    }

    /// Hides books, or brings them back into view. Only the catalogue changes, and it
    /// is not an operation Undo reverses.
    public func setHidden(_ hidden: Bool, for bookIds: [Int64]) throws {
        let ids = self.bookIds(bookIds)
        guard !ids.isEmpty else { return }
        try store.setHidden(hidden, bookIds: ids)
    }

    public func setReadStatus(_ status: ReadStatus, for bookIds: [Int64]) throws {
        let ids = self.bookIds(bookIds)
        guard !ids.isEmpty else { return }
        try service.setReadStatus(status, for: ids)
    }

    // MARK: Readings

    public func addReading(toBook bookId: Int64, on date: Date?, for patronId: Int64?) throws {
        guard isBookId(bookId) else { throw LibraryError.bookNotFound(bookId) }
        try store.addReading(toBook: bookId, on: date, basis: .byHand, for: patronId)
    }

    public func changeReading(id: Int64, to date: Date?) throws {
        try store.changeReading(id: id, to: date)
    }

    public func removeReading(id: Int64) throws {
        try store.removeReading(id: id)
    }

    // MARK: Editions

    /// What the book's own files say that bears on which edition it is. Reads the
    /// catalogue only.
    public func editionEvidence(for bookId: Int64) throws -> EditionEvidence {
        guard isBookId(bookId) else { throw LibraryError.bookNotFound(bookId) }
        return try service.editionEvidence(for: bookId)
    }

    /// What a check of the book's edition would come to, given what a lookup found.
    /// Changes nothing.
    public func assessEdition(of bookId: Int64, results: [LookupCandidate]) throws -> EditionKindAssessment {
        guard isBookId(bookId) else { throw LibraryError.bookNotFound(bookId) }
        return try service.assessEdition(of: bookId, results: results)
    }

    /// Records each book's edition kind, worked out from its files and from what a
    /// lookup found for it, as one undoable operation (`LibraryService.checkEditions`).
    public func checkEditions(_ checks: [EditionCheck]) throws -> [EditionCheckOutcome] {
        let real = checks.filter { isBookId($0.bookId) }
        // A check of no books at all is still a check, as it was before; one of nothing
        // but ids that are no book's is not.
        guard !real.isEmpty || checks.isEmpty else { return [] }
        return try service.checkEditions(real)
    }

    /// Adds a book that is owned elsewhere and has no files here, or, when the library
    /// has the book already, gives that book the copy (`LibraryService.addExternalBook`).
    public func addExternalBook(
        metadata: BookMetadata, cover: CoverImage?, copy: ExternalCopy
    ) throws -> ExternalBookOutcome {
        try service.addExternalBook(metadata: metadata, cover: cover, copy: copy)
    }

    /// Marks each book as owned on Audible, or takes the mark away. Only the catalogue
    /// changes, and it is not an operation Undo reverses.
    ///
    /// Marking gives a book that is not on Audible yet an Audible copy as an audiobook,
    /// in `store`, with the book's own ASIN when it has one; a book that is marked
    /// already is left exactly as it is. Unmarking takes away every Audible copy.
    ///
    /// - Returns: The books that were left marked because they have no files, and with
    ///   no mark would be empty entries. Ids that are not in the library are passed over.
    public func setOnAudible(_ on: Bool, for bookIds: [Int64], store audibleStore: AudibleStore) throws -> [Int64] {
        var refused: [Int64] = []
        for id in self.bookIds(bookIds) {
            guard let book = try store.book(id: id), book.isOwned(on: .audible) != on else { continue }
            var copies = book.externalCopies
            if on {
                copies.append(
                    ExternalCopy(
                        kind: .audible, form: .audio, store: audibleStore.rawValue, itemId: book.asin?.trimmedOrNil))
            } else {
                copies.removeAll { $0.kind == .audible }
            }
            do {
                try service.setExternalCopies(copies, for: id)
            } catch LibraryError.wouldLeaveNothing {
                refused.append(id)
            }
        }
        return refused
    }

    /// Says that these books are held in a place, as the copy describes.
    public func hold(_ copy: ExternalCopy, for bookIds: [Int64]) throws {
        try service.hold(copy, for: self.bookIds(bookIds))
    }

    /// Reads a list of books held somewhere from a file. Nothing is changed.
    public func heldList(inFile file: URL) throws -> [HeldListItem] {
        try HeldListFile.items(in: try Data(contentsOf: file))
    }

    /// Brings such a list into the library, or says what doing so would do.
    public func bringInHeldList(
        _ items: [HeldListItem], on kind: ExternalKind, placeName: String? = nil, form: FileRole, holding: Holding?,
        apply: Bool
    ) throws -> HeldListReport {
        try service.bringInHeldList(items, on: kind, placeName: placeName, form: form, holding: holding, apply: apply)
    }

    /// Reads a Goodreads or StoryGraph export from a file. Nothing is changed.
    public func readingHistory(inFile file: URL) throws -> (
        source: ReadingHistoryFile.Source, items: [ReadingHistoryItem], unreadable: [Int]
    ) {
        try ReadingHistoryFile.items(in: try Data(contentsOf: file))
    }

    /// Brings such a history into the library, or says what doing so would do.
    public func bringInReadingHistory(
        _ items: [ReadingHistoryItem], from source: ReadingHistoryFile.Source, unreadable: [Int], apply: Bool,
        for patronId: Int64?
    ) throws -> ReadingHistoryReport {
        try service.bringInReadingHistory(items, from: source, unreadable: unreadable, apply: apply, for: patronId)
    }

    /// Brings in what was read in Readwise Books, or says what doing so would do.
    public func bringInReadwiseBooks(
        _ read: ReadwiseBooksRead, answers: [String: Int64?], apply: Bool
    ) throws -> ReadwiseBooksReport {
        try service.bringInReadwiseBooks(read, answers: answers, apply: apply)
    }

    /// Says that a book is no longer held in a place. False when that would leave a
    /// book with no files held nowhere: it is then left as it is.
    public func release(copyWithIdentity identity: String, ofBook bookId: Int64) throws -> Bool {
        do {
            try service.release(copyWithIdentity: identity, ofBook: bookId)
            return true
        } catch LibraryError.wouldLeaveNothing {
            return false
        }
    }

    /// Removes each in turn; returns the ids that could not be removed, with why.
    public func removeBooks(ids: [Int64], moveFilesToTrash: Bool) -> [(id: Int64, reason: String)] {
        var failures: [(id: Int64, reason: String)] = []
        for id in bookIds(ids) {
            do {
                try service.removeBook(id: id, moveFilesToTrash: moveFilesToTrash)
            } catch {
                failures.append((id, UserMessage.text(for: error)))
            }
        }
        return failures
    }

    public func locateFile(fileId: Int64, at url: URL) throws {
        try service.locateFile(fileId: fileId, at: url)
    }

    /// The name of what Undo would reverse, as it is shown: a hidden book is not named in it.
    public func undoLabel() throws -> String? {
        try BookScope.visible { try service.undoLabel() }
    }

    /// Reverses the last operation, and says which mended files were left as they are.
    public func undoLast() throws -> UndoReport {
        try service.undoLastReporting()
    }

    public func reconcile() throws -> ReconcileReport {
        try service.reconcile()
    }

    /// Mends what can be mended safely in one EPUB; the file as it was goes to the Trash.
    public func repairEbook(fileId: Int64) throws -> EbookRepairReport {
        // The file is written anew where it is: its size is asked again.
        askedFiles[fileId] = nil
        return try service.repairEbook(fileId: fileId)
    }

    /// Check Files: every audio file and EPUB opened and read, and what is wrong with
    /// each recorded. Hidden books are read too: a file going bad is worth knowing of
    /// wherever it is.
    public func checkFiles(
        of bookIds: Set<Int64>? = nil, again: Bool,
        progress: @Sendable (Int, Int, String) -> Void, isCancelled: @Sendable () -> Bool
    ) throws -> FileCheckReport {
        try service.checkFiles(of: bookIds, again: again, progress: progress, isCancelled: isCancelled)
    }

    /// Listens through a book's audio for damage, and records what is found. No file is changed.
    public func listenThrough(
        bookId: Int64, progress: @Sendable (Double) -> Void, isCancelled: @Sendable () -> Bool
    ) throws -> ListenReport {
        try service.listenThrough(bookId: bookId, progress: progress, isCancelled: isCancelled)
    }

    /// Re-encodes the files of a book that differ in format. It takes minutes, and the worker
    /// does nothing else meanwhile.
    public func reencodeMixed(bookId: Int64) throws -> ReencodeReport {
        try service.reencodeMixed(bookId: bookId)
    }

    /// What `reencodeMixed` would do. No file is changed.
    public func reencodePlan(bookId: Int64) throws -> (files: [Int64], refused: [(Int64, String)]) {
        try service.reencodePlan(bookId: bookId)
    }

    // MARK: Mending

    /// The size and date of a file now; nil when it, or its drive, cannot be looked at.
    private func stamp(of url: URL) -> FileChecked? {
        guard store.booksAreReachable, DriveProbe.shared.answers(url) else { return nil }
        return FileChecked(fileAt: url, findings: [])
    }

    /// What can be mended of what was found in a file. Only the file's index is read, and only
    /// where it has changed since it was last asked about.
    ///
    /// What is done to the book as a whole is offered from the finding alone, and no file is
    /// looked at for it: that can mean reading every part through, which is done when it is
    /// asked for (`reencodeOffer`, `partsToOrder`).
    /// - Parameter isAllMP3: Whether every audio file of the book is an MP3.
    func mends(of row: FileRow, isAllMP3: Bool) -> FileMends {
        var mends = FileMends()
        func offer(_ fault: FileFault) { if let button = MendButton(fault) { mends.buttons.append(button) } }
        for fault in row.faultsToMend {
            switch fault {
            case .partsOrder: offer(fault)
            case .mixedFormats:
                if isAllMP3 { mends.notes[fault] = MendText.refused(MendText.mp3NotReencoded) } else { offer(fault) }
            case .soundDamaged:
                guard stamp(of: row.url) != nil else {
                    mends.away = MendText.away
                    continue
                }
                // A refusal is of the file that was listened to. Another is listened to again first.
                if let listen = row.file.checked?.listen, let why = listen.silenceRefused, listen.describes(fileAt: row.url) {
                    mends.notes[fault] = MendText.refused(why)
                } else {
                    offer(fault)
                }
            default:
                guard let stamp = stamp(of: row.url), let plan = try? mendPlan(of: row.file, stamp) else {
                    mends.away = MendText.away
                    continue
                }
                let why = plan.refused[fault]
                if plan.mendable.contains(fault) {
                    offer(fault)
                    mends.notes[fault] = why.map(MendText.partlyRefused)
                } else {
                    mends.notes[fault] = why.map(MendText.refused) ?? MendText.noLongerFound
                }
            }
        }
        return mends
    }

    /// What mending a file would do. One that could not be read now is not remembered.
    private func mendPlan(of file: BookFile, _ stamp: FileChecked) throws -> MendPlan {
        if let kept = keptMendPlans[file.path], kept.stamp == stamp { return kept.plan }
        guard let id = file.id else { throw LibraryError.fileNotFound(0) }
        mendPlansRead += 1
        let plan = try service.mendPlan(fileId: id)
        if keptMendPlans.count >= 2000 { keptMendPlans = [:] }
        keptMendPlans[file.path] = (stamp, plan)
        return plan
    }

    /// What re-encoding a book's files would do. The MP3 files beside others are read through
    /// for it, so it is worked out only when a person asks for the re-encode.
    func reencodeOffer(ofBook bookId: Int64) throws -> ReencodeOffer {
        reencodePlansRead += 1
        let plan = try service.reencodePlan(bookId: bookId)
        let names = try partNames(ofBook: bookId)
        return ReencodeOffer(files: plan.files.count, refused: plan.refused.map { (names[$0.0], $0.1) })
    }

    /// Re-encodes a book's files that differ, and names them as they are afterwards.
    func reencode(bookId: Int64) throws -> ReencodeDone {
        let report = try service.reencodeMixed(bookId: bookId)
        return ReencodeDone(report, names: (try? partNames(ofBook: bookId)) ?? [:])
    }

    /// The row of a file to mend as it is now.
    private func row(of wanted: MendWanted) throws -> (id: Int64, file: BookFile) {
        let rows = try store.files(bookId: wanted.bookId)
        guard let file = rows.first(where: { $0.id == wanted.fileId }) ?? rows.first(where: { $0.path == wanted.path }),
              let id = file.id
        else { throw LibraryError.fileNotFound(wanted.fileId) }
        return (id, file)
    }

    /// How many of the files are listened to again before they are filled with silence: what
    /// is known of their damage is of another file, or not all of it was kept.
    func listensBeforeMending(_ wanted: [MendWanted]) throws -> Int {
        try wanted.filter { item in
            guard item.kinds.contains(.silence) else { return false }
            let file = try row(of: item).file, url = store.url(for: file)
            guard let listen = file.checked?.listen else { return false }
            return listen.result(for: url) == nil && !(listen.silenceRefused != nil && listen.describes(fileAt: url))
        }.count
    }

    /// The chapters these mends would write. A file that has none to write is left out of it.
    func chaptersToWrite(_ wanted: [MendWanted], isAll: Bool) throws -> MendChapters {
        var sheet = MendChapters(files: [], wanted: [], isAll: isAll)
        for var item in wanted {
            if item.kinds.contains(.chapters) {
                let (id, file) = try row(of: item)
                if let chapters = try service.plannedChapters(fileId: id) {
                    guard let stamp = stamp(of: store.url(for: file)) else { throw LibraryError.booksNotReachable }
                    item.chapters = chapters
                    sheet.files.append(.init(
                        id: id, name: store.url(for: file).lastPathComponent, lines: ChapterLine.lines(chapters),
                        leavesAList: try mendPlan(of: file, stamp).leavesChapterList))
                } else {
                    item.kinds.remove(.chapters)
                }
            }
            if !item.kinds.isEmpty { sheet.wanted.append(item) }
        }
        return sheet
    }

    /// Mends the files, as one operation. Chapters that are no longer those that were shown are
    /// not written.
    func mend(
        _ wanted: [MendWanted], progress: @Sendable (Double) -> Void, isCancelled: @Sendable () -> Bool
    ) throws -> MendDone {
        var done = MendDone()
        var asked: [(fileId: Int64, kinds: Set<AudioMendKind>)] = []
        for item in wanted {
            let (id, file) = try row(of: item)
            var kinds = item.kinds
            if kinds.contains(.chapters), let shown = item.chapters, try service.plannedChapters(fileId: id) != shown {
                done.refused.append(UserMessage.leftLine(store.url(for: file).lastPathComponent, MendText.chaptersChanged))
                kinds.remove(.chapters)
            }
            if !kinds.isEmpty { asked.append((id, kinds)) }
        }
        guard !asked.isEmpty else { return done }
        let report = try service.mendAudio(asked, progress: progress, isCancelled: isCancelled)
        // The rows are those there are now.
        let names = try fileNames(of: report.refused.map(\.fileId))
        done.mended = report.mended.count
        done.refused += report.refused.map { UserMessage.leftLine(names[$0.fileId], $0.reason) }
        done.stopped = report.stopped
        return done
    }

    /// The names of these files, by their rows as they are now.
    func fileNames(of ids: [Int64]) throws -> [Int64: String] {
        var names: [Int64: String] = [:]
        for id in ids where names[id] == nil {
            names[id] = try store.file(id: id).map { store.url(for: $0).lastPathComponent }
        }
        return names
    }

    /// The names of a book's audio files, by their rows. Parts in a folder for each disc can
    /// have the same names: then each is named with its folder.
    private func partNames(ofBook bookId: Int64) throws -> [Int64: String] {
        var paths: [Int64: String] = [:]
        for file in try store.files(bookId: bookId) where file.role == .audio { if let id = file.id { paths[id] = file.path } }
        func last(_ count: Int) -> [Int64: String] {
            paths.mapValues { ($0 as NSString).pathComponents.suffix(count).joined(separator: "/") }
        }
        let names = last(1)
        return Set(names.values).count < names.count ? last(2) : names
    }

    /// The orders a book's parts can be put in. The tags of each of its files are read.
    func partsToOrder(bookId: Int64) throws -> PartsToOrder {
        let order = try service.partsOrder(ofBook: bookId), names = try partNames(ofBook: bookId)
        var paths: [Int64: String] = [:]
        for file in try store.files(bookId: bookId) { if let id = file.id { paths[id] = file.path } }
        return PartsToOrder(
            bookId: bookId, byTracks: order.byTracks?.compactMap { names[$0] }, byNames: order.byNames.compactMap { names[$0] },
            namesGoAgainstDiscs: order.namesGoAgainstDiscs,
            shown: PartsOrderShown(
                byTracks: order.byTracks?.compactMap { paths[$0] }, byNames: order.byNames.compactMap { paths[$0] },
                namesGoAgainstDiscs: order.namesGoAgainstDiscs),
            hasMarksByTime: try hasMarksByTime(bookId: bookId), order: order.byTracks == nil ? .names : .tracks)
    }

    /// Whether the catalogue holds a bookmark or mark of the book, anybody's, that is placed
    /// by its time in the book's own sound. What came from Audible is placed in Audible's
    /// recording, which an order of the files here does not touch.
    private func hasMarksByTime(bookId: Int64) throws -> Bool {
        func counts(_ source: HighlightSource, _ sourceId: String, _ kind: HighlightLocationKind?) -> Bool {
            kind == .time && source != .audible && !(source == .own && sourceId.hasPrefix("audible:"))
        }
        return try store.highlights(forBook: bookId).contains { counts($0.source, $0.sourceId, $0.locationKind) }
            || service.marksOfOthers(ofBook: bookId).contains { counts($0.source, $0.sourceId, $0.locationKind) }
    }

    /// - Parameter shown: What the person was shown; where the files give another order now,
    ///   nothing is changed.
    func putPartsInOrder(bookId: Int64, order: PartsChoice, shown: PartsOrderShown?) throws -> [SaveOutcome] {
        try service.putPartsInOrder(bookId: bookId, order: order == .tracks ? .tracks : .names, shown: shown)
    }

    // MARK: Series

    // The series is named exactly as the sidebar names it. None of these is undone by
    // Undo, and none touches a file.

    /// The books of a series as Check Series asks Audible about them, by id. Hidden
    /// books are not asked about.
    public func seriesCheckBooks(named name: String) throws -> [SeriesCheckBook] {
        try BookScope.visible { try service.librarySeriesBooks(named: name) }.map { book in
            let author = try store.book(id: book.id)?.authors.lazy.compactMap(\.trimmedOrNil).first
            var asked = SeriesCheckBook(
                id: book.id, title: book.title, author: author, number: book.number, asin: book.asins.first)
            asked.isbn = book.isbn
            return asked
        }
    }

    /// The library's books of a series, as a list's entries are matched with them.
    /// Hidden books are left out, as they are of what is asked about.
    public func librarySeriesBooks(named name: String) throws -> [LibrarySeriesBook] {
        try BookScope.visible { try service.librarySeriesBooks(named: name) }
    }

    public func saveSeriesList(
        _ list: SeriesList, forSeries name: String, now: Date, origin: SeriesLinkOrigin, fellFrom: SeriesPass?
    ) throws {
        try service.saveSeriesList(list, forSeries: name, now: now, origin: origin, fellFrom: fellFrom)
    }

    public func saveSeriesList(_ series: WikidataSeries, forSeries name: String, now: Date) throws {
        try service.saveSeriesList(series, forSeries: name, now: now)
    }

    public func saveSeriesList(_ list: AudibleSeriesList, forSeries name: String, now: Date) throws {
        try service.saveSeriesList(list, forSeries: name, now: now)
    }

    /// Hides a missing entry of a stored list, or shows it again. `id` is the entry's
    /// own (`MissingEntry.id`), not its row's.
    public func setMissingEntry(id: Int64, hidden: Bool) throws {
        try service.setMissingEntry(id: id, hidden: hidden)
    }

    public func unlinkSeries(named name: String) throws {
        try service.unlinkSeries(named: name)
    }

    /// One edit for each book of the series that Audible numbers differently: to be
    /// saved with `save`. Only the books that are shown: a hidden book of the series is
    /// left as it is numbered.
    public func editsUsingAudibleNumbers(forSeries name: String) throws -> [BookEdit] {
        try BookScope.visible { try service.editsUsingAudibleNumbers(forSeries: name) }
    }

    // MARK: Watch folders and the inbox

    public func watchFolders() throws -> [WatchFolder] {
        try service.watchFolders()
    }

    /// Starts watching a folder; returns every watch folder as they are then.
    public func addWatchFolder(_ url: URL, now: Date) throws -> [WatchFolder] {
        try service.addWatchFolder(url, now: now)
        return try service.watchFolders()
    }

    /// Changes the settings of the watch folder as it is stored at this moment, so
    /// that two changes made one straight after the other both hold. Returns every
    /// watch folder as they are then.
    public func updateWatchFolder(
        id: Int64, _ change: @Sendable (inout WatchFolder) -> Void
    ) throws -> [WatchFolder] {
        guard var folder = try service.watchFolders().first(where: { $0.id == id }) else {
            throw WatchFolderError.notFound(id)
        }
        change(&folder)
        try service.updateWatchFolder(folder)
        return try service.watchFolders()
    }

    /// Stops watching a folder; returns the watch folders that are left.
    public func removeWatchFolder(id: Int64) throws -> [WatchFolder] {
        try service.removeWatchFolder(id: id)
        return try service.watchFolders()
    }

    public func scanExisting(inWatchFolder id: Int64) throws {
        try service.scanExisting(inWatchFolder: id)
    }

    /// Looks into the watch folders. The engine remembers, from check to check, what
    /// it saw and the tags it read: every check of a library is made here.
    public func checkInbox(now: Date) throws -> InboxReport {
        try service.checkInbox(now: now)
    }

    public func dismissArrivals(ids: [String]) throws {
        try service.dismissArrivals(ids: ids)
    }

    public func recordImported(_ files: [URL]) throws {
        try service.recordImported(files)
    }

    /// As `prepareImport(_:)` for books that arrived in a watch folder, each already
    /// grouped as the Inbox shows it: the candidates are taken as they are, not
    /// scanned again, so that a folder of parts stays one book. A candidate with a
    /// file that is no longer there is left out.
    public func prepareImport(candidates: [CandidateBook]) throws -> [ImportSeed] {
        try seeds(for: candidates.filter { $0.files.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) } })
    }

    // MARK: Smart shelves and Up Next

    // None of these is undone by Undo, and none touches a file.

    /// How many books a shelf would hold now; the shelf need not be a stored one.
    public func shelfCount(_ shelf: SmartShelf) throws -> Int {
        try BookScope.visible { try service.books(on: shelf).count }
    }

    /// Stores a shelf and returns it as stored; nil for one with a blank name.
    public func saveSmartShelf(_ shelf: SmartShelf) throws -> SmartShelf? {
        try service.saveSmartShelf(shelf)
    }

    public func deleteSmartShelf(id: Int64) throws {
        try service.deleteSmartShelf(id: id)
    }

    public func addToUpNext(_ ids: [Int64]) throws {
        try service.addToUpNext(bookIds(ids))
    }

    public func removeFromUpNext(_ ids: [Int64]) throws {
        try service.removeFromUpNext(bookIds(ids))
    }

    // MARK: Collections

    public func createCollection(name: String) throws -> BookCollection {
        try store.createCollection(name: name)
    }

    public func renameCollection(id: Int64, to name: String) throws {
        try store.renameCollection(id: id, to: name)
    }

    public func deleteCollection(id: Int64) throws {
        try store.deleteCollection(id: id)
    }

    public func add(bookIds: [Int64], toCollection id: Int64) throws {
        for bookId in self.bookIds(bookIds) {
            try store.add(bookId: bookId, toCollection: id)
        }
    }

    public func remove(bookIds: [Int64], fromCollection id: Int64) throws {
        for bookId in self.bookIds(bookIds) {
            try store.remove(bookId: bookId, fromCollection: id)
        }
    }
}
