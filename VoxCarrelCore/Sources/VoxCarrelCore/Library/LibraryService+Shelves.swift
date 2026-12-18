import Foundation

extension LibraryService {
    /// Every book of the library as a shelf's conditions see it, by title.
    func shelfBooks() throws -> [ShelfBook] {
        let audio = try store.bookIds(having: .audio)
        let ebook = try store.bookIds(having: .ebook)
        let comics = try store.comicBookIds()
        var groups: [String: GenreGroup] = [:]
        for entry in try genreList() where !entry.isHidden { groups[entry.name.lowercased()] = entry.group }
        let fields = Set(try store.customFields().compactMap(\.id))
        return try store.books().compactMap { book in
            guard let id = book.id else { return nil }
            return ShelfBook(
                book: book, hasAudio: audio.contains(id), hasEbook: ebook.contains(id),
                genreGroups: Set(book.genres.compactMap { groups[$0.lowercased()] }), isComic: comics.contains(id),
                fields: fields)
        }
    }

    /// The books a shelf holds now, by title. The shelf need not be a stored one: this
    /// is also how a shelf that is being made is tried out.
    public func books(on shelf: SmartShelf, now: Date = Date()) throws -> [Book] {
        try shelfBooks().filter { shelf.holds($0, now: now) }.map(\.book)
    }

    /// The books any of these shelves holds now, by id: the library is read once for
    /// all of them.
    public func bookIds(onAny shelves: [SmartShelf], now: Date = Date()) throws -> Set<Int64> {
        guard !shelves.isEmpty else { return [] }
        return Set(try shelfBooks().filter { book in shelves.contains { $0.holds(book, now: now) } }.compactMap(\.book.id))
    }

    /// How many books each of these shelves holds now, by the shelf's id: the library
    /// is read once for all of them.
    public func bookCounts(on shelves: [SmartShelf], now: Date = Date()) throws -> [Int64: Int] {
        let books = try shelfBooks()
        var counts: [Int64: Int] = [:]
        for shelf in shelves {
            if let id = shelf.id { counts[id] = books.filter { shelf.holds($0, now: now) }.count }
        }
        return counts
    }

    public func smartShelves() throws -> [SmartShelf] {
        try store.smartShelves()
    }

    /// Stores a shelf under a name that is not blank; nil for a blank one.
    @discardableResult
    public func saveSmartShelf(_ shelf: SmartShelf) throws -> SmartShelf? {
        var tidy = shelf
        tidy.name = shelf.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tidy.name.isEmpty else { return nil }
        return try store.save(tidy)
    }

    public func deleteSmartShelf(id: Int64) throws {
        try store.deleteSmartShelf(id: id)
    }

    /// Puts books on the Up Next list by hand, after those already there.
    public func addToUpNext(_ ids: [Int64]) throws {
        try store.addToUpNext(ids)
    }

    public func removeFromUpNext(_ ids: [Int64]) throws {
        try store.removeFromUpNext(ids)
    }

    /// Which of these books are on the Up Next list by hand.
    public func queuedForUpNext(_ ids: [Int64]) throws -> Set<Int64> {
        Set(try store.upNextIds()).intersection(ids)
    }

    /// What to pick up now.
    ///
    /// 1. The books being read, by title.
    /// 2. For each series that has been begun, the book that comes after the furthest
    ///    one finished, whether the library has it or not (`UpNextRules.next`); the
    ///    series by name. A book the library lacks is known only for a series that has
    ///    been checked against Audible's list, and is never one the owner has hidden.
    /// 3. The books put on the list by hand that are not finished, in the order they
    ///    were put there.
    ///
    /// A finished book put there by hand is not shown, and stays on record.
    public func upNext() throws -> UpNextList {
        try upNext(for: nil)
    }

    /// nil is the owner's Up Next, as now. For anyone else: the books they are reading, then the next of each series they have begun; `queued` is empty.
    public func upNext(for patronId: Int64?) throws -> UpNextList {
        try upNext(for: patronId, among: nil)
    }

    /// The same, worked out as a library holding only the books `offered` would: a book
    /// of a series outside them is passed over, and one that Audible's list of the series
    /// names is a book the library lacks. nil is every book. Each book carries the
    /// person's own state as its `readStatus`.
    public func upNext(for patronId: Int64?, among offered: Set<Int64>?) throws -> UpNextList {
        var list = UpNextList()
        var all = try store.books()
        if let patronId {
            let states = try store.readStates(for: patronId)
            for index in all.indices { all[index].readStatus = all[index].id.flatMap { states[$0] } ?? .unread }
        }
        if let offered { all = all.filter { $0.id.map(offered.contains) == true } }
        list.inProgress = all.filter { $0.readStatus == .inProgress }

        var bySeries: [String: (name: String, books: [Book])] = [:]
        for book in all {
            guard let name = book.series?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            bySeries[name.lowercased(), default: (name, [])].books.append(book)
        }
        let reading = SeriesReading(store: store, wholeLibrary: true)
        for key in bySeries.keys.sorted() {
            guard let series = bySeries[key], series.books.contains(where: { $0.readStatus == .finished }) else { continue }
            let completeness = try seriesCompleteness(forSeries: series.name, in: reading)
            var missing = (completeness?.missing ?? []).filter { !$0.isHidden }.map { (entry: $0, place: $0.entry.sort) }
            if let offered, completeness != nil {
                missing += try entries(ofSeries: series.name, heldOutside: offered, in: reading)
            }
            // A comic's collected volumes are a row of their own beside its issues. What
            // the library lacks is known by plain numbers, so it belongs with the issues.
            let volumes = series.books.filter(UpNextRules.isVolume)
            let others = series.books.filter { !UpNextRules.isVolume($0) }
            if let next = UpNextRules.next(among: others, missing: missing, link: completeness?.link) {
                list.nextInSeries.append(next)
            }
            if let next = UpNextRules.next(among: volumes, missing: [], link: nil) {
                list.nextInSeries.append(next)
            }
        }

        guard patronId == nil else { return list }
        let byId = Dictionary(uniqueKeysWithValues: all.compactMap { book in book.id.map { ($0, book) } })
        list.queued = try store.upNextIds().compactMap { byId[$0] }.filter { $0.readStatus != .finished }
        return list
    }

    /// The entries of a series' stored list that books of the library outside `offered`
    /// are, those the owner has hidden left out, each with its place: what a library
    /// without those books would say it lacks.
    private func entries(
        ofSeries name: String, heldOutside offered: Set<Int64>, in reading: SeriesReading
    ) throws -> [(entry: MissingEntry, place: Double)] {
        guard let stored = try store.seriesList(key: name) else { return [] }
        let books = try librarySeriesBooks(named: name, in: reading)
        let outside = SeriesMatch.match(stored.entries.map(\.entry), with: books).owned.filter { !offered.contains($0.bookId) }
        return outside.compactMap { owned in
            let key = owned.entry.ids.map(SeriesMatch.tidyASIN)
            guard let row = stored.entries.first(where: { $0.entry.ids.map(SeriesMatch.tidyASIN) == key }), let id = row.id,
                  !row.isHidden
            else { return nil }
            return (MissingEntry(id: id, entry: owned.entry, isHidden: false), owned.entry.sort)
        }
    }
}
