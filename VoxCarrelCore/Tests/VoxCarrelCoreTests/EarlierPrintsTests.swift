import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// AM11 to AM14 and AM59: a library file remembers its earlier content prints, so that
/// a mended file keeps its transcript and is still recognised when its original comes in
/// again.
@Suite struct EarlierPrintsTests {
    typealias F = LibraryFixture

    /// A book of one M4B in the library, and a copy of the file as it came in.
    private func imported(_ f: F) throws -> (id: Int64, original: URL) {
        let source = f.inbox.appendingPathComponent("Shelf/Ann Author - Far Stars.m4b")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MediaFixtures.makeAAC(at: source, seconds: 2)
        let original = try makeTempDir().appendingPathComponent("the original.m4b")
        try FileManager.default.copyItem(at: source, to: original)
        let candidate = try #require(f.service.scan([source]).candidates.first)
        let outcome = try #require(
            try f.service.importItems([ImportItem(candidate: candidate)], options: ImportOptions(mode: .copy)).outcomes.first)
        return (try f.importedId(outcome), original)
    }

    private func file(_ f: F, _ id: Int64) throws -> BookFile {
        try #require(try f.store.files(bookId: id).first)
    }

    @Test func AM11_aNewLibraryAndAnOldOneBothHaveTheColumn() throws {
        // A new library has it.
        let fresh = try LibraryStore(libraryRoot: try makeTempDir())
        let columns = try fresh.dbQueue.read { try $0.columns(in: "bookFile").map(\.name) }
        #expect(columns.contains("earlierPrints"))

        // One made by 1.2 (every migration up to v35 done, rows in it) is given it, and
        // loses nothing.
        let root = try makeTempDir()
        do {
            let queue = try DatabaseQueue(path: root.appendingPathComponent(LibraryStore.databaseFileName).path)
            try LibraryStore.migrator.migrate(queue, upTo: "v35")
            try queue.write { db in
                #expect(try db.columns(in: "bookFile").contains { $0.name == "earlierPrints" } == false)
                try db.execute(sql: """
                    INSERT INTO book (title, authors, narrators, tags, rating, needsAttention, folderPath,
                                      durationSeconds, dateAdded, readStatus, appOnlyFields, externalCopies)
                    VALUES ('Kept', '["An Author"]', '[]', '[]', 4, 0, 'An Author/Kept', 7200.5,
                            '2025-01-02 03:04:05.000', 'finished', '[]', '[]');
                    INSERT INTO bookFile (bookId, path, format, role, position, contentPrint)
                    VALUES (1, 'An Author/Kept/Kept.m4b', 'm4b', 'audio', 0, 'm4b:one');
                    """)
            }
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) })
        let bookId = try #require(try store.books().first?.id)
        let row = try #require(try store.files(bookId: bookId).first)
        #expect(row.path == "An Author/Kept/Kept.m4b")
        #expect(row.earlierPrints == [] && row.contentPrint == "m4b:one" && row.allPrints == ["m4b:one"])
        // The migration runs only when the column is missing, so a library that has it
        // (a test build ran it) is opened as it is.
        try store.dbQueue.write { db in try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v36';") }
        let again = try LibraryStore(libraryRoot: root)
        #expect(try again.files(bookId: bookId).first?.earlierPrints == [])
        // A value this code cannot read counts as none.
        try again.dbQueue.write { db in try db.execute(sql: "UPDATE bookFile SET earlierPrints = '{not a list'") }
        #expect(try again.files(bookId: bookId).first?.earlierPrints == [])
        #expect(try again.contentPrints() == ["m4b:one"])
    }

    @Test func AM12_replacePrintKeepsTheOldOneFirst() throws {
        var row = BookFile(path: "a.m4b", format: .m4b, role: .audio, position: 0)
        row.contentPrint = "m4b:first"
        row.replacePrint(with: "m4b:second")
        #expect(row.contentPrint == "m4b:second" && row.earlierPrints == ["m4b:first"])
        row.replacePrint(with: "m4b:third")
        #expect(row.earlierPrints == ["m4b:second", "m4b:first"])
        // A print already in the list moves to the front and is not listed twice.
        row.replacePrint(with: "m4b:first")
        row.replacePrint(with: "m4b:second")
        #expect(row.earlierPrints == ["m4b:first", "m4b:third", "m4b:second"] && row.allPrints == ["m4b:second", "m4b:first", "m4b:third"])
        // A file with no print of its own has none to keep.
        var bare = BookFile(path: "b.m4b", format: .m4b, role: .audio, position: 0)
        bare.contentPrint = ""
        bare.replacePrint(with: "m4b:x")
        #expect(bare.earlierPrints == [])
        // The list is capped, and the oldest print, the one the file came in with, stays.
        var long = BookFile(path: "c.m4b", format: .m4b, role: .audio, position: 0)
        long.contentPrint = "m4b:original"
        for number in 0..<(BookFile.mostEarlierPrints + 10) { long.replacePrint(with: "m4b:p\(number)") }
        #expect(long.earlierPrints.count == BookFile.mostEarlierPrints)
        #expect(long.earlierPrints.last == "m4b:original" && long.earlierPrints.first == "m4b:p\(BookFile.mostEarlierPrints + 8)")
        #expect(long.contentPrint == "m4b:p\(BookFile.mostEarlierPrints + 9)")

        // The same through the store, on the stored row.
        let f = try F()
        let (id, _) = try imported(f)
        let stored = try file(f, id)
        let fileId = try #require(stored.id)
        let first = try #require(stored.contentPrint)
        try f.store.replacePrint(ofFile: fileId, with: "m4b:mended")
        let after = try file(f, id)
        #expect(after.contentPrint == "m4b:mended" && after.earlierPrints == [first])
        #expect(try f.store.contentPrints().isSuperset(of: [first, "m4b:mended"]))
    }

    @Test func AM13_anImportOfTheOriginalIsRecognisedAfterAMend() throws {
        let f = try F().knowsFilesAgain()
        let (id, original) = try imported(f)
        let fileId = try #require(try file(f, id).id)
        // Mended: the library's file now holds other sound, so has another print. The
        // bytes it arrived with are not a means of knowing the original here: the file
        // has no record of them.
        try f.store.replacePrint(ofFile: fileId, with: "m4b:mended-and-different")
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE bookFile SET arrivedPrint = NULL") }

        // A byte for byte copy of the original, and another with other tags written in.
        func copy(_ folder: String, retagged: Bool) throws -> URL {
            let url = f.inbox.appendingPathComponent("\(folder)/whatever it is called.m4b")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: original, to: url)
            if retagged {
                try FileMetadataIO().write(BookMetadata(title: "Retitled Elsewhere", authors: ["Another Name"]), to: url)
            }
            return url
        }
        let same = try copy("Same", retagged: false)
        let retagged = try copy("Retagged", retagged: true)
        for url in [same, retagged] {
            let result = f.service.scan([url.deletingLastPathComponent()])
            #expect(result.alreadyInLibrary.map(\.lastPathComponent) == ["whatever it is called.m4b"])
            #expect(result.candidates.isEmpty)
        }

        // Without the earlier print alone, both are offered as new.
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE bookFile SET earlierPrints = NULL") }
        for url in [same, retagged] {
            #expect(f.service.scan([url.deletingLastPathComponent()]).candidates.count == 1)
        }
    }

    @Test func AM14_undoTakesThePrintBackAndKeepsTheList() throws {
        let f = try F().knowsFilesAgain()
        let (id, _) = try imported(f)
        let before = try file(f, id)
        let fileId = try #require(before.id)
        let first = try #require(before.contentPrint)

        // An operation, then a mend after it (made here by changing the row).
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Far Stars, Retitled"
        _ = try f.service.save([edit])
        let saved = try file(f, id)
        #expect(saved.id != fileId)
        try f.store.replacePrint(ofFile: try #require(saved.id), with: "m4b:mended")

        _ = try f.service.undoLast()
        let undone = try file(f, id)
        #expect(undone.id == fileId)
        #expect(undone.contentPrint == first && undone.earlierPrints == [first])
        #expect(undone.allPrints == [first])

        // The store's own restore does the same to one row.
        try f.store.replacePrint(ofFile: fileId, with: "m4b:again")
        try f.store.restorePrint(ofFile: fileId, to: first)
        let restored = try file(f, id)
        #expect(restored.contentPrint == first && restored.earlierPrints == [first])
    }

    /// The rows a book has now and the snapshot's rows, as `earlierPrintsKept` is given them.
    private func row(_ path: String, id: Int64? = nil, earlier: [String]) -> BookFile {
        var row = BookFile(path: path, format: .m4b, role: .audio, position: 0)
        row.id = id
        row.earlierPrints = earlier
        return row
    }

    @Test func AM14b_aRowWithNoMatchKeepsItsOwnListFirstAndThenTheRowsNoOneElseHas() throws {
        let f = try F()
        let mine = row("A/a.m4b", id: 1, earlier: ["own1", "own2"])
        let other = row("A/b.m4b", id: 2, earlier: ["other1"])
        // The current rows are at other paths and ids: nothing matches.
        let now = [row("B/x.m4b", id: 11, earlier: ["now1", "own1"]), row("B/y.m4b", id: 12, earlier: ["now2"])]
        let kept = f.service.earlierPrintsKept(for: [mine, other], current: now, paths: UndoPaths([]))
        #expect(kept[0] == ["own1", "own2", "now1", "now2"])
        #expect(kept[1] == ["other1", "now1", "own1", "now2"])
        // Nothing to borrow from: the snapshot's list as it is.
        #expect(f.service.earlierPrintsKept(for: [mine], current: [], paths: UndoPaths([])) == [["own1", "own2"]])
    }

    @Test func AM14c_aJoinedListIsCappedKeepingTheOldestAndTheRowsOwnBeforeBorrowedOnes() throws {
        let f = try F()
        let own = (0..<15).map { "own\($0)" }
        let borrowed = (0..<15).map { "borrowed\($0)" }
        let mine = row("A/a.m4b", id: 1, earlier: own)
        let now = [row("B/x.m4b", id: 11, earlier: borrowed)]
        let kept = try #require(f.service.earlierPrintsKept(for: [mine], current: now, paths: UndoPaths([])).first)
        #expect(kept.count == BookFile.mostEarlierPrints)
        // The row's own list is whole, and the oldest print of the whole list stays.
        #expect(Array(kept.prefix(14)) == Array(own.prefix(14)))
        #expect(Array(kept[14..<19]) == (0..<5).map { "borrowed\($0)" })
        #expect(kept.last == "own14")
    }

    @Test func AM14g_aFullListKeepsItsOriginalWhateverJoinsIt() throws {
        let f = try F()
        // A full list: newest first, the print the file came in with last.
        let full = (0..<19).map { "s\($0)" } + ["original"]
        // A certain match: the current row holds one more mend, and has dropped nothing.
        let snapshot = row("A/a.m4b", id: 1, earlier: full)
        let current = row("A/a.m4b", id: 1, earlier: ["new"] + full.prefix(19))
        let certain = try #require(f.service.earlierPrintsKept(for: [snapshot], current: [current], paths: UndoPaths([])).first)
        #expect(certain.count == BookFile.mostEarlierPrints && certain.last == "original" && certain.first == "new")
        // The current row's list was capped with its original pinned: so it is the same list but for the new print.
        let capped = ["new"] + full.prefix(18) + ["original"]
        let matched = try #require(f.service.earlierPrintsKept(
            for: [snapshot], current: [row("A/a.m4b", id: 1, earlier: capped)], paths: UndoPaths([])).first)
        #expect(matched.count == BookFile.mostEarlierPrints && matched.last == "original" && matched.first == "new")

        // No certain match: another row's prints are borrowed, the row's own original stays.
        let borrowed = (0..<20).map { "other\($0)" }
        let none = try #require(f.service.earlierPrintsKept(
            for: [snapshot], current: [row("B/x.m4b", id: 9, earlier: borrowed)], paths: UndoPaths([])).first)
        #expect(none.count == BookFile.mostEarlierPrints && none.last == "original" && none.first == "s0")

        // A mend of a file with a full list keeps the original too.
        var mended = BookFile(path: "c.m4b", format: .m4b, role: .audio, position: 0)
        mended.contentPrint = "now"
        mended.earlierPrints = full
        mended.replacePrint(with: "newer")
        #expect(mended.earlierPrints.count == BookFile.mostEarlierPrints)
        #expect(mended.earlierPrints.first == "now" && mended.earlierPrints.last == "original")
    }

    /// A catalogue of `books` books with one file each, and a batch of `moves` moves.
    private func bigUndo(_ f: F, books: Int, moves: Int, earlier: Bool) throws -> (snapshots: [BookSnapshot], moves: [MoveRecord]) {
        var snapshots: [BookSnapshot] = []
        let book = Book(metadata: BookMetadata(title: "B", authors: ["A"]))
        for number in 0..<books {
            var current = BookFile(path: "A/B\(number)/B.m4b", format: .m4b, role: .audio, position: 0)
            if earlier { current.earlierPrints = ["e\(number)"] }
            let stored = try f.store.insert(book, files: [current])
            let id = try #require(stored.id)
            // The snapshot's row is the file as it was, at the path it will be moved back to.
            var before = BookFile(path: "Old/B\(number)/B.m4b", format: .m4b, role: .audio, position: 0)
            before.id = nil
            snapshots.append(BookSnapshot(bookId: id, bookBefore: book, filesBefore: [before], fileStates: [], storedCoverBefore: nil))
        }
        let list = (0..<moves).map { index in
            MoveRecord(from: f.store.libraryRoot.path + "/Old/B\(index % books)/m\(index).m4b",
                       to: f.store.libraryRoot.path + "/A/B\(index % books)/m\(index).m4b", wasCopy: false)
        }
        return (snapshots, list)
    }

    @Test func AM14h_undoingAManyBookBatchResolvesPathsOnceForEachMoveAndNotAtAllWhereItCannotMatter() throws {
        let f = try F()
        // No file holds an earlier print: nothing is resolved on disk.
        let plain = try bigUndo(f, books: 2000, moves: 20_000, earlier: false)
        var paths = UndoPaths(plain.moves)
        var kept = try f.service.knownToKeep(books: plain.snapshots, merge: nil, paths: paths)
        #expect(paths.resolved == 0 && kept.byBook.count == 2000)

        // Rows hold prints and none is found by id: every move is resolved once, not once for each book.
        let g = try F()
        let held = try bigUndo(g, books: 2000, moves: 20_000, earlier: true)
        paths = UndoPaths(held.moves)
        kept = try g.service.knownToKeep(books: held.snapshots, merge: nil, paths: paths)
        #expect(paths.resolved <= held.moves.count + 3 * 2000)
        #expect(kept.byBook.values.allSatisfy { $0.count == 1 && $0[0].earlierPrints.count == 1 })

        // Rows hold prints and every snapshot row finds its current row by id: nothing is resolved.
        let h = try F()
        let byId = try bigUndo(h, books: 2000, moves: 20_000, earlier: true)
        let withIds = try byId.snapshots.map { book -> BookSnapshot in
            var book = book
            book.filesBefore = try h.store.files(bookId: book.bookId)
            return book
        }
        paths = UndoPaths(byId.moves)
        kept = try h.service.knownToKeep(books: withIds, merge: nil, paths: paths)
        #expect(paths.resolved == 0 && kept.byBook.count == 2000)
    }

    @Test func AM14d_aRenamedBooksPartsEachKeepOnlyTheirOwnList() throws {
        let f = try F().knowsFilesAgain()
        let tags = F.meta("Three Parts", "Ann Author")
        let parts = try f.makeMP3Parts(folder: "Three Parts", tags: tags, count: 3, seconds: 1)
        let result = try f.service.importItems([ImportItem(candidate: f.candidate(parts, tags))])
        let id = try f.importedId(result.outcomes[0])
        for (index, row) in try f.store.files(bookId: id).enumerated() {
            let fileId = try #require(row.id)
            try f.store.replacePrint(ofFile: fileId, with: "part\(index)-b")
        }
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Three Parts, Renamed"
        _ = try f.service.save([edit])
        // After the edit each part is mended again.
        for (index, row) in try f.store.files(bookId: id).enumerated() {
            try f.store.replacePrint(ofFile: try #require(row.id), with: "part\(index)-c")
        }
        let now = try f.store.files(bookId: id).map(\.earlierPrints)
        #expect(now.count == 3 && Set(now).count == 3)

        _ = try f.service.undoLast()
        let undone = try f.store.files(bookId: id)
        #expect(undone.map(\.contentPrint) == (0..<3).map { "part\($0)-b" })
        #expect(undone.map(\.earlierPrints) == now)
    }

    @Test func AM14e_undoingAMergeKeepsEachEntrysPrintsAndMixesNone() throws {
        let f = try F().knowsFilesAgain()
        let ebook = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let notes = try f.importNew([try f.makePDF("notes.pdf")], F.meta("Dune Notes", "Frank Herbert"))
        for id in [ebook, notes] {
            let row = try #require(try f.store.files(bookId: id).first)
            try f.store.replacePrint(ofFile: try #require(row.id), with: "m\(id)-1")
        }
        _ = try f.service.mergeBooks([ebook, notes], keep: ebook, roles: [:])
        // After the merge, the removed entry's file is the kept book's, and is mended.
        let merged = try f.store.files(bookId: ebook)
        #expect(merged.count == 2)
        let notesRow = try #require(merged.first { $0.contentPrint == "m\(notes)-1" })
        try f.store.replacePrint(ofFile: try #require(notesRow.id), with: "m\(notes)-2")
        let notesNow = try #require(try f.store.files(bookId: ebook).first { $0.contentPrint == "m\(notes)-2" }).earlierPrints
        #expect(notesNow.first == "m\(notes)-1")

        _ = try f.service.undoLast()
        let keptRow = try #require(try f.store.files(bookId: ebook).first)
        let removedRow = try #require(try f.store.files(bookId: notes).first)
        #expect(keptRow.contentPrint == "m\(ebook)-1" && keptRow.earlierPrints.count == 1)
        #expect(keptRow.allPrints.allSatisfy { !$0.hasPrefix("m\(notes)") })
        #expect(removedRow.contentPrint == "m\(notes)-1" && removedRow.earlierPrints == notesNow)
    }

    @Test func AM14f_aFailedReadStopsTheUndoBeforeAnyFileMoves() throws {
        let f = try F().knowsFilesAgain()
        let (id, _) = try imported(f)
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Far Stars, Retitled"
        _ = try f.service.save([edit])
        let moved = f.store.url(for: try file(f, id))
        #expect(FileManager.default.fileExists(atPath: moved.path))
        // The catalogue's file rows can no longer be read.
        try f.store.dbQueue.write { db in
            try db.execute(sql: "ALTER TABLE bookFile RENAME COLUMN earlierPrints TO earlier")
        }
        #expect(throws: (any Error).self) { try f.service.undoLast() }
        #expect(FileManager.default.fileExists(atPath: moved.path))
    }

    @Test func AM59_anEditKeepsTheEarlierPrints() throws {
        let f = try F().knowsFilesAgain()
        let (id, _) = try imported(f)
        let before = try file(f, id)
        let first = try #require(before.contentPrint)
        try f.store.replacePrint(ofFile: try #require(before.id), with: "m4b:mended")

        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Far Stars, Retitled"
        _ = try f.service.save([edit])
        var now = try file(f, id)
        #expect(now.earlierPrints == [first] && now.contentPrint == "m4b:mended")

        // Once more, with the file filed under another name.
        edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "A Quite Different Name"
        _ = try f.service.save([edit])
        now = try file(f, id)
        #expect(now.path.contains("A Quite Different Name") && now.earlierPrints == [first] && now.contentPrint == "m4b:mended")
    }

    @Test func AM68_theFilesOfBooksWithEarlierPrintsAreGivenInOneQueryAndNoOthers() throws {
        let store = try LibraryStore(libraryRoot: try makeTempDir())
        func add(_ title: String, hidden: Bool = false, _ files: [(print: String?, earlier: [String], role: FileRole)]) throws -> Int64 {
            var book = Book(metadata: BookMetadata(title: title, authors: ["Ann Author"]))
            book.isHidden = hidden
            return try #require(try store.insert(
                book,
                files: files.enumerated().map { index, file in
                    var row = BookFile(
                        path: "\(title)/\(index)", format: file.role == .audio ? .mp3 : .epub, role: file.role, position: index)
                    row.contentPrint = file.print
                    row.earlierPrints = file.earlier
                    row.checked = FileChecked(size: 1, modified: 0, findings: [])
                    return row
                }).id)
        }
        // One mended part: the whole book's audio is given, in order, and not its ebook.
        let mended = try add("Mended", [("a2", ["a1"], .audio), ("b", [], .audio), ("e", [], .ebook), (nil, [], .audio)])
        let hidden = try add("Hidden", hidden: true, [("h2", ["h1"], .audio)])
        _ = try add("Never mended", [("n", [], .audio)])
        _ = try add("A mended ebook", [("t2", ["t1"], .ebook), ("s", [], .audio)])

        let all = try store.audioFilesOfBooksWithEarlierPrints()
        #expect(Set(all.keys) == [mended, hidden])
        let files = try #require(all[mended])
        #expect(files.map(\.path) == ["Mended/0", "Mended/1", "Mended/3"])
        #expect(files.map(\.allPrints) == [["a2", "a1"], ["b"], []])
        #expect(files.allSatisfy { $0.id != nil && $0.bookId == mended && $0.role == .audio })
        // What can be large in a row is not read.
        #expect(files.allSatisfy { $0.checked == nil })
        #expect(Set(try store.audioFilesOfBooksWithEarlierPrints(among: [hidden]).keys) == [hidden])
        #expect(try store.audioFilesOfBooksWithEarlierPrints(among: []).isEmpty)

        // One question however many books there are.
        final class Count: @unchecked Sendable { var asked = 0 }
        let count = Count()
        for number in 0..<30 { _ = try add("More \(number)", [("m\(number)", ["l\(number)"], .audio)]) }
        try store.dbQueue.inDatabase { db in
            db.trace { if "\($0)".contains("bookFile") { count.asked += 1 } }
        }
        #expect(try store.audioFilesOfBooksWithEarlierPrints().count == 32)
        #expect(count.asked == 1)
    }
}

extension LibraryService {
    /// The two steps of an undo's matching as one, for rows given by hand.
    fileprivate func earlierPrintsKept(for snapshot: [BookFile], current: [BookFile], paths: UndoPaths) -> [[String]] {
        earlierPrintsKept(for: snapshot, current: current, candidates: currentRows(for: snapshot, current: current, paths: paths))
    }
}
