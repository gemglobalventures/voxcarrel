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

        // One made by 1.2 is given it, and loses nothing.
        let root = try makeTempDir()
        do {
            let store = try LibraryStore(libraryRoot: root)
            var kept = BookFile(path: "An Author/Kept/Kept.m4b", format: .m4b, role: .audio, position: 0)
            kept.contentPrint = "m4b:one"
            try store.insert(
                Book(metadata: BookMetadata(title: "Kept", authors: ["An Author"])), files: [kept])
            try store.dbQueue.write { db in
                try db.execute(sql: "ALTER TABLE bookFile DROP COLUMN earlierPrints; DELETE FROM grdb_migrations WHERE identifier = 'v35';")
            }
            #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) } == false)
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) })
        let bookId = try #require(try store.books().first?.id)
        let row = try #require(try store.files(bookId: bookId).first)
        #expect(row.earlierPrints == [] && row.contentPrint == "m4b:one" && row.allPrints == ["m4b:one"])
        // The migration runs only when the column is missing, so a library that has it
        // (a test build ran it) is opened as it is.
        try store.dbQueue.write { db in try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v35';") }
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
        row.replacePrint(with: "m4b:fourth")
        // A file with no print of its own has none to keep.
        var bare = BookFile(path: "b.m4b", format: .m4b, role: .audio, position: 0)
        bare.contentPrint = ""
        bare.replacePrint(with: "m4b:x")
        #expect(bare.earlierPrints == [])
        // The list is capped, the oldest forgotten.
        for number in 0..<(BookFile.mostEarlierPrints + 5) { row.replacePrint(with: "m4b:p\(number)") }
        #expect(row.earlierPrints.count == BookFile.mostEarlierPrints && row.earlierPrints.first == "m4b:p\(BookFile.mostEarlierPrints + 3)")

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
        // Mended: the library's file now holds other sound, so has another print.
        try f.store.replacePrint(ofFile: fileId, with: "m4b:mended-and-different")

        let again = f.inbox.appendingPathComponent("Later/whatever it is called.m4b")
        try FileManager.default.createDirectory(at: again.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original, to: again)
        let result = f.service.scan([again.deletingLastPathComponent()])
        #expect(result.alreadyInLibrary.map(\.lastPathComponent) == ["whatever it is called.m4b"])
        #expect(result.candidates.isEmpty)

        // Without the earlier print (and the bytes it arrived with, which the file no
        // longer is) it would have been offered as new.
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE bookFile SET earlierPrints = NULL, arrivedPrint = NULL") }
        #expect(f.service.scan([again.deletingLastPathComponent()]).candidates.count == 1)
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

    @Test func AM14b_aRowThatCannotBeMatchedKeepsBothLists() throws {
        var snapshot = BookFile(path: "a.m4b", format: .m4b, role: .audio, position: 0)
        snapshot.earlierPrints = ["m4b:old", "m4b:older"]
        var current = BookFile(path: "a.m4b", format: .m4b, role: .audio, position: 0)
        current.earlierPrints = ["m4b:new", "m4b:old"]
        #expect(BookFile.joinedPrints(current.earlierPrints, snapshot.earlierPrints) == ["m4b:new", "m4b:old", "m4b:older"])
        #expect(BookFile.joinedPrints([], ["m4b:a"]) == ["m4b:a"])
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
}
