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

    /// From the sound of a real file to the list, and off it once another copy is in its place.
    @Test func AM42b_aListenPutsABookOnTheListAndAnotherCopyTakesItOff() throws {
        let f = try F()
        let made = try f.makeM4B("a.m4b", tags: F.meta("x", "y"), seconds: 90)
        let id = try f.importNew([made], F.meta("Worn", "Ann Author"))
        let url = f.store.url(for: try #require(try f.store.files(bookId: id).first))
        let whole = try Data(contentsOf: url)
        #expect(try f.service.tidyFindings()[.audioWorthReplacing] == nil)
        // Over a minute of it.
        try ListenThroughBookTests.damage(url, packets: Array(200..<3_200))
        try f.service.listenThrough(bookId: id)
        #expect(try f.service.tidyFindings()[.audioWorthReplacing] == [id])

        try whole.write(to: url)
        try f.service.listenThrough(bookId: id)
        #expect(try f.service.tidyFindings()[.audioWorthReplacing] == nil)
    }
}
