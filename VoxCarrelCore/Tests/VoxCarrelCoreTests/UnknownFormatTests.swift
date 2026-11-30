import Foundation
import Testing
@testable import VoxCarrelCore

/// A file of a format this version does not know: what it meets in a library that a
/// later version has put a new kind of file in. It is listed, and left exactly as it is.
@Suite struct UnknownFormatTests {
    typealias F = LibraryFixture

    /// A library with one book as it is, and one whose file a later version would have
    /// put there: a real file, in a folder this version would not have chosen.
    func library() throws -> (f: F, known: Int64, later: Int64) {
        let f = try F()
        let known = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let later = try f.importNew([try f.makeEPUB("emma.epub")], F.meta("Emma", "Jane Austen"))
        let folder = f.lib("Scrolls/Emma")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: f.lib("Jane Austen/Emma/Emma.epub"), to: folder.appendingPathComponent("Emma.scroll"))
        try FileManager.default.removeItem(at: f.lib("Jane Austen"))
        try f.store.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE bookFile SET format = 'scroll', path = 'Scrolls/Emma/Emma.scroll' WHERE bookId = ?",
                arguments: [later])
            try db.execute(sql: "UPDATE book SET folderPath = 'Scrolls/Emma' WHERE id = ?", arguments: [later])
        }
        return (f, known, later)
    }

    func book(_ f: F, _ id: Int64) throws -> Book { try #require(try f.store.book(id: id)) }

    func stored(_ f: F, _ bookId: Int64) throws -> [String] {
        try f.store.dbQueue.read { db in
            try String.fetchAll(
                db, sql: "SELECT format || ' ' || role || ' ' || path FROM bookFile WHERE bookId = ? ORDER BY position",
                arguments: [bookId])
        }
    }

    // UF1
    @Test func aNameThisVersionDoesNotKnowIsKeptAsItIs() throws {
        #expect(FileFormat(rawValue: "epub") == .epub)
        #expect(FileFormat(rawValue: "scroll") == .other("scroll"))
        #expect(FileFormat.other("scroll").rawValue == "scroll")
        #expect(!FileFormat.other("scroll").isKnown && FileFormat.other("scroll").isKeptAsItIs)
        #expect(FileFormat.allCases.allSatisfy { $0.isKnown })
        #expect(Set(FileFormat.allCases.map(\.rawValue)).count == FileFormat.allCases.count)
        for format in FileFormat.allCases { #expect(FileFormat(rawValue: format.rawValue) == format) }
        // No file is taken for one: only the formats this version knows are imported.
        #expect(FileFormat(url: URL(fileURLWithPath: "/x/a.scroll")) == nil)
        #expect(FileFormat(url: URL(fileURLWithPath: "/x/a.EPUB")) == .epub)
        // And it goes to the catalogue and back unchanged, alone and in a list.
        let coded = try JSONEncoder().encode([FileFormat.other("scroll"), .cbz])
        #expect(String(decoding: coded, as: UTF8.self) == #"["scroll","cbz"]"#)
        let back = try JSONDecoder().decode([FileFormat].self, from: coded)
        #expect(back == [.other("scroll"), .cbz])
        #expect(BookKind(files: [(.ebook, .other("scroll"))]) == .notKnown)
        #expect(BookKind(files: [(.audio, .m4b), (.extra, .other("scroll"))]) == .notKnown)
    }

    // UF2
    @Test func theLibraryIsReadWholeWithSuchAFileInIt() throws {
        let (f, known, later) = try library()
        #expect(try f.store.books().count == 2)
        #expect(try f.store.allFiles().count == 2)
        #expect(try f.store.files(bookId: later).map(\.format) == [.other("scroll")])
        #expect(try f.store.files(bookId: known).map(\.format) == [.epub])
        #expect(try f.store.booksOfUnknownFormat() == [later])
        #expect(try f.store.comicBookIds().isEmpty)
        let again = try LibraryStore(libraryRoot: f.root).allFiles()
        #expect(again.count == 2)
        // Nothing is written beside it, and Tidy does not call it an older kind of ebook.
        _ = f.service.refreshDetailsFiles()
        #expect(!FileManager.default.fileExists(atPath: f.lib("Scrolls/Emma/metadata.opf").path))
        #expect(FileManager.default.fileExists(atPath: f.lib("Frank Herbert/Dune/metadata.opf").path))
        #expect(try f.service.unfiledReason(for: later) == LibraryService.notKnownReason)
    }

    // UF3
    @Test func savingSuchABookMovesNothingAndKeepsItsFormat() throws {
        let (f, _, later) = try library()
        let before = try f.bytes(f.lib("Scrolls/Emma/Emma.scroll"))
        var edit = BookEdit(book: try book(f, later))
        edit.metadata.title = "Emma, Again"
        edit.metadata.authors = ["Someone Else"]
        _ = try f.service.save([edit])
        #expect(try stored(f, later) == ["scroll ebook Scrolls/Emma/Emma.scroll"])
        #expect(try book(f, later).folderPath == "Scrolls/Emma")
        #expect(try book(f, later).title == "Emma, Again")
        #expect(try f.bytes(f.lib("Scrolls/Emma/Emma.scroll")) == before)
        // Nor can it be made anything other than what it is.
        let rows = try f.store.files(bookId: later)
        let file = try #require(rows.first?.id)
        #expect(throws: LibraryError.invalidRole) { try f.service.setRole(.extra, forFile: file) }
        #expect(try stored(f, later) == ["scroll ebook Scrolls/Emma/Emma.scroll"])
    }

    // UF4
    @Test func aChangeOfLayoutLeavesItWhereItIs() throws {
        let (f, known, later) = try library()
        let plan = try f.service.applyLayoutChange(to: try FolderPattern("{Kind}/{Author}/{Title}"))
        #expect(plan.moves.count == 1)
        #expect(try book(f, known).folderPath == "Ebooks/Frank Herbert/Dune")
        #expect(try book(f, later).folderPath == "Scrolls/Emma")
        #expect(try stored(f, later) == ["scroll ebook Scrolls/Emma/Emma.scroll"])
        #expect(FileManager.default.fileExists(atPath: f.lib("Scrolls/Emma/Emma.scroll").path))
        _ = try f.service.undoLast()
        #expect(try book(f, known).folderPath == "Frank Herbert/Dune")
        #expect(try stored(f, later) == ["scroll ebook Scrolls/Emma/Emma.scroll"])
    }

    // UF5
    @Test func noBookIsFiledIntoItsFolderAndItCanBeRemoved() throws {
        let (f, _, later) = try library()
        let outcome = try f.service.importItems(
            [ImportItem(candidate: f.candidate([try f.makeEPUB("x.epub")], F.meta("Emma", "Scrolls")), cover: .keep)],
            options: ImportOptions(mode: .move))
        #expect(isFailed(try #require(outcome.outcomes.first)) == LibraryService.newBookFolderTakenReason)
        let service = LibraryService(store: f.store, trashItem: { try FileManager.default.removeItem(at: $0) })
        try service.removeBook(id: later, moveFilesToTrash: true)
        #expect(try f.store.books().count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.lib("Scrolls").path))
    }
}
