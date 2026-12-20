import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// The Tidy list of audiobooks so damaged that another copy is the remedy.
@Suite struct TidyWorthReplacingTests {
    typealias F = LibraryFixture

    /// A book of these files in the catalogue alone: no file is made, so none can be opened.
    private func add(_ f: F, _ title: String, _ worth: [Bool?]) throws -> Int64 {
        let files = worth.enumerated().map { index, worth in
            let listen = FileListen(
                size: 1, modified: 2, findings: [FileFinding(fault: .soundDamaged, spans: [FileSpan(start: 1, end: 90)], worthReplacing: worth)],
                damagedPackets: nil)
            var file = BookFile(path: "Ann Author/\(title)/\(index).m4b", format: .m4b, role: .audio, position: index)
            file.checked = FileChecked(size: 1, modified: 2, findings: [], listen: listen)
            return file
        }
        return try #require(try f.store.insert(Book(metadata: F.meta(title, "Ann Author")), files: files).id)
    }

    @Test func AM42_aBookWorthReplacingIsListed() throws {
        let f = try F()
        let worn = try add(f, "Worn", [true])
        let scratched = try add(f, "Scratched", [false])
        let unjudged = try add(f, "Unjudged", [nil])
        // One part of several is enough, and the book is listed once.
        let parts = try add(f, "Parts", [false, true, true])
        let found = try f.service.tidyFindings()
        #expect(found[.audioWorthReplacing] == [worn, parts])
        #expect(found[.audioDamaged] == [worn, scratched, unjudged, parts])
        #expect(TidyCheck.audioWorthReplacing.title == "Audiobooks Worth Replacing")
        #expect(!TidyCheck.audioWorthReplacing.isShownOnlyWhereActedOn)

        // It can be let off this list and stay on the other.
        try f.service.setTidyIgnored(true, check: .audioWorthReplacing, bookIds: [worn])
        let report = try f.service.tidyReport()
        #expect(report.found[.audioWorthReplacing] == [parts] && report.letOff[.audioWorthReplacing] == [worn])
        #expect(report.found[.audioDamaged]?.contains(worn) == true)
    }

    /// A book with over a minute of damaged sound, listened to; and its file as it was before.
    private func wornBook(_ f: F) throws -> (id: Int64, file: URL, whole: Data) {
        let made = try f.makeM4B("a.m4b", tags: F.meta("x", "y"), seconds: 90)
        let id = try f.importNew([made], F.meta("Worn", "Ann Author"))
        let url = f.store.url(for: try #require(try f.store.files(bookId: id).first))
        let whole = try Data(contentsOf: url)
        try ListenThroughBookTests.damage(url, packets: Array(200..<3_200))
        #expect(try listed(f) == nil)
        try f.service.listenThrough(bookId: id)
        #expect(try listed(f) == [id])
        return (id, url, whole)
    }

    private func listed(_ f: F) throws -> [Int64]? { try f.service.tidyFindings()[.audioWorthReplacing] }

    /// Check Files alone is enough to know that the sound listened to is gone.
    @Test func AM42b_aBookLeavesTheListByCheckFilesOnceItsFileIsReplaced() throws {
        let f = try F()
        let book = try wornBook(f)
        // Nothing has changed: it stays.
        try f.service.checkFiles()
        #expect(try listed(f) == [book.id])
        try book.whole.write(to: book.file)
        try f.service.checkFiles()
        #expect(try listed(f) == nil)
    }

    @Test func AM42e_aMendTakesABookOffTheListAndUndoPutsItBack() throws {
        let f = try F()
        let book = try wornBook(f)
        let file = try #require(try f.store.files(bookId: book.id).first?.id)
        #expect(try f.service.mendAudio(fileIds: [file], kinds: [.silence]).mended.count == 1)
        #expect(try listed(f) == nil)
        _ = try f.service.undoLast()
        #expect(try listed(f) == [book.id])
    }
}
