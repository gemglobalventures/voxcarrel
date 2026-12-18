import Foundation
import Testing
@testable import VoxCarrelCore

/// How long what is done once for each book of a batch takes in a library the size
/// a long-time listener has (`BigLibrary`). A step that reads the whole library is
/// fine once; done for each book, it multiplies.
@Suite(.serialized)
struct BigLibraryTimingTests {
    /// An import of a thousand books asks, for each, whether its folder is another
    /// book's: the library's folders are read once for all of them.
    @Test(.timeLimit(.minutes(1)))
    func BL1_aThousandFolderChecksReadTheFoldersOnce() throws {
        let f = try LibraryFixture()
        try BigLibrary.fill(f.store)
        let asked = (0..<1_000).map { index in
            (folder: "New Author \(index)/New Title \(index)", than: Int64?.none, kind: BookKind.audiobook)
        } + [(folder: "Author 7/Title 7", than: nil, kind: .audiobook)]
        let clock = ContinuousClock()
        var answers: [Bool] = []
        let took = clock.measure { answers = f.service.areFoldersOfAnotherBook(asked) }
        #expect(answers.count == 1_001)
        #expect(answers.dropLast().allSatisfy { !$0 })
        #expect(answers.last == true)
        #expect(took < .seconds(5))
    }

    /// An Audiobookshelf import brings its books in one at a time, as each one's files
    /// arrive: what each costs must not grow with the library.
    @Test(.timeLimit(.minutes(2)))
    func BL2_audiobookshelfBooksComeInQuicklyIntoABigLibrary() throws {
        let f = try LibraryFixture()
        try BigLibrary.fill(f.store)
        let clock = ContinuousClock()
        var took = Duration.zero
        for index in 0..<20 {
            let audio = try f.makeM4B("arrived \(index).m4b", tags: BookMetadata(title: "x", authors: ["y"]))
            var book = AudiobookshelfImportTests.book("Arrived \(index)", "Server Author \(index)")
            book.id = "abs-\(index)"
            var outcome: AudiobookshelfOutcome?
            took += try clock.measure {
                outcome = try f.service.bringInAudiobookshelf(book, files: [audio], cover: nil, existing: nil, progress: nil, bookmarks: [])
            }
            #expect(outcome?.imported == true && outcome?.problem == nil)
        }
        #expect(try f.store.books().count == BigLibrary.books + 20)
        #expect(took < .seconds(20))
    }

    /// The sidebar asks, after every change, what each series lacks and what to read
    /// next: the library is read once for all the series, not once for each.
    @Test(.timeLimit(.minutes(2)))
    func BL3_fiveHundredSeriesAreCheckedInOneReadingOfTheLibrary() throws {
        let f = try LibraryFixture()
        try BigLibrary.fillWithSeries(f)
        let clock = ContinuousClock()
        var missing = 0
        var next = 0
        let took = try clock.measure {
            try BookScope.visible {
                try BookScope.readingOnce {
                    missing = try f.service.missingFromSeries().count
                    next = try f.service.upNext().nextInSeries.count
                }
            }
        }
        #expect(missing == 1_000)
        #expect(next == 500)
        #expect(took < .seconds(3))
    }

    /// What Undo would do is kept while the same batch is the newest, and no longer:
    /// once that batch is undone, the next one may be given its id again.
    @Test func BL4_theKeptUndoLabelFollowsTheNewestBatch() throws {
        let f = try LibraryFixture()
        let inside = f.service.layout.root.appendingPathComponent("A/B.mp3").path
        _ = try f.store.recordBatch(label: "One", moves: [MoveRecord(from: "/x/B.mp3", to: inside, wasCopy: false)])
        #expect(try f.service.undoLabel() == "One")
        try f.store.dbQueue.write { try LibraryStore.popJournal($0) }
        #expect(try f.service.undoLabel() == nil)
        let reused = try f.store.recordBatch(label: "Two", moves: [MoveRecord(from: "/x/B.mp3", to: inside, wasCopy: false)])
        #expect(try f.service.undoLabel() == "Two")
        print("BL4 reused id", reused)
    }

    /// Removing books one by one after a big import: each removal asks whether Undo
    /// still involves the book, and that is not a walk through every recorded move.
    @Test(.timeLimit(.minutes(2)))
    func BL5_booksAreRemovedQuicklyAfterABigImport() throws {
        let f = try LibraryFixture()
        let books = try BigLibrary.fill(f.store)
        // The newest change brought in the second half of the library.
        let root = f.service.layout.root
        _ = try f.store.recordBatch(label: "Import 2,500 books", moves: (2_500..<5_000).flatMap { index in
            (0..<BigLibrary.filesEach).map { part in
                MoveRecord(
                    from: "/Volumes/Inbox/Book \(index)/Part \(part + 1).mp3",
                    to: root.appendingPathComponent("Author \(index % 800)/Title \(index)/Part \(part + 1).mp3").path,
                    wasCopy: true)
            }
        })
        let clock = ContinuousClock()
        let took = try clock.measure {
            for book in books.prefix(20) { try f.service.removeBook(id: try #require(book.id), moveFilesToTrash: false) }
        }
        #expect(try f.store.bookCount() == 4_980)
        // None of them was in it: Undo still reverses the import.
        #expect(try f.service.undoLabel() == "Import 2,500 books")
        #expect(took < .seconds(3))
        // One that was in it: Undo can no longer reverse it.
        try f.service.removeBook(id: try #require(books[4_000].id), moveFilesToTrash: false)
        #expect(try f.service.undoLabel() == nil)
    }

    /// Every save brings the saved books' details files up to date: for one book, that
    /// is not a look at every book's folder.
    @Test(.timeLimit(.minutes(2)))
    func BL6_oneBooksDetailsFilesAreBroughtUpToDateQuickly() throws {
        let f = try LibraryFixture()
        let books = try BigLibrary.fill(f.store)
        let ids = books.prefix(20).compactMap(\.id)
        for book in books.prefix(20) {
            try FileManager.default.createDirectory(
                at: f.store.url(forFolder: try #require(book.folderPath)), withIntermediateDirectories: true)
        }
        let clock = ContinuousClock()
        var written = 0
        let took = clock.measure {
            for id in ids { written += f.service.refreshDetailsFiles(ofBooks: [id]) }
        }
        // metadata.opf and metadata.json beside each.
        #expect(written == 40)
        #expect(took < .seconds(2))
    }

    /// The sidebar's genres and series, and a click on one, at 5,000 books of two genres
    /// each: the shared rules for a name (`GenreName.key`, `SeriesName.key`) are worked
    /// out once for each name, not once for each book, nor for each pair of book and genre.
    @Test(.timeLimit(.minutes(2)))
    func BL7_theSidebarsGenresAndSeriesAreQuickInABigLibrary() throws {
        let f = try LibraryFixture()
        let names = Array(try f.store.genreNames().prefix(40))
        try #require(names.count >= 10)
        _ = try f.store.insert((0..<BigLibrary.books).map { index in
            var details = BookMetadata(title: "Title \(index)", authors: ["Author \(index % 400)"])
            details.genres = [names[index % names.count], names[(index * 7 + 3) % names.count].uppercased()]
            details.series = index % 3 == 0 ? "Saga \(index % 300)" : nil
            return (Book(metadata: details, dateAdded: Date()), [BookFile]())
        })
        let clock = ContinuousClock()
        var counted = 0
        let groups = try clock.measure {
            for group in GenreGroup.allCases { counted += try f.service.books(inGroup: group).count }
        }
        #expect(counted > 0)
        #expect(groups < .milliseconds(150), "genre groups: \(groups)")
        let click = try clock.measure {
            _ = try f.store.books(where: .genre, equals: names[3])
            _ = try f.store.bookIds(inGenre: names[3])
            _ = try f.store.books(where: .series, equals: "saga 7")
            _ = try f.store.distinctValues(.series)
            _ = try f.store.genreList()
        }
        #expect(click < .milliseconds(300), "click and lists: \(click)")
    }
}
