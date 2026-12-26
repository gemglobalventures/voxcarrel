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

    @Test func theSidebarNamesOfTheChecksDifferFromTheirFirstWord() {
        let first = TidyCheck.allCases.map { String($0.sidebarTitle.prefix(12)) }
        #expect(Set(first).count == first.count)
        #expect(TidyCheck.audioDamaged.sidebarTitle == "Damaged Sound")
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
    /// `cameLikeThat`: it was damaged when it came into the library; otherwise its sound went bad since.
    private func wornBook(_ f: F, cameLikeThat: Bool = true) throws -> (id: Int64, file: URL, whole: Data) {
        let made = try f.makeM4B("a.m4b", tags: F.meta("x", "y"), seconds: 90)
        let id = try f.importNew([made], F.meta("Worn", "Ann Author"))
        let url = f.store.url(for: try #require(try f.store.files(bookId: id).first))
        let whole = try Data(contentsOf: url)
        try ListenThroughBookTests.damage(url, packets: Array(200..<3_200))
        if cameLikeThat, let print = ContentPrint.of(url) {
            try f.store.setContentPrint(print, forFile: try #require(try f.store.files(bookId: id).first?.id))
        }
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

    private func row(_ f: F, _ id: Int64) throws -> BookFile { try #require(try f.store.files(bookId: id).first) }

    private func damaged(_ f: F) throws -> [Int64]? { try f.service.tidyFindings()[.audioDamaged] }

    private func fill(_ f: F, _ id: Int64) throws {
        let file = try #require(try row(f, id).id)
        #expect(try f.service.mendAudio(fileIds: [file], kinds: [.silence]).mended.count == 1)
    }

    /// The words are still lost: silence lets it play, and another copy is still the remedy.
    @Test func AM42e_aBookFilledWithSilenceStaysListedAndUndoPutsItsDamageBack() throws {
        let f = try F()
        let book = try wornBook(f)
        let damage = try #require(try row(f, book.id).checked?.listen?.findings.first)
        try fill(f, book.id)
        #expect(try listed(f) == [book.id] && damaged(f) == nil)
        let checked = try #require(try row(f, book.id).checked), filled = try #require(checked.filled?.damage)
        #expect(checked.allFindings.isEmpty && checked.listen?.hasDamage == false)
        #expect(filled.worthReplacing == true && filled.spans?.map(\.start) == damage.spans?.map(\.start))
        #expect(filled.spans?.map(\.end) == damage.spans?.map(\.end))
        // Nothing is left to fill.
        #expect(try f.service.mendAudio(fileIds: [#require(row(f, book.id).id)], kinds: [.silence]).mended.isEmpty)
        _ = try f.service.undoLast()
        #expect(try listed(f) == [book.id] && damaged(f) == [book.id] && row(f, book.id).checked?.filled == nil)
    }

    @Test(arguments: ["check", "listen", "save", "index", "another program", "index after a save"])
    func AM42f_aFilledBookStaysListedUntilItsFileIsReplaced(how: String) throws {
        let f = try F()
        let book = try wornBook(f)
        try fill(f, book.id)
        let filled = try row(f, book.id).checked?.filled
        func url() throws -> URL { f.store.url(for: try row(f, book.id)) }
        func save() throws {
            var edit = BookEdit(book: try #require(try f.store.book(id: book.id)))
            edit.metadata.title = "Worn Again"
            guard case .saved? = try f.service.save([edit]).first else { throw Boom() }
        }
        func index() throws {
            try MediaFixtures.moveIndexToEnd(try url())
            #expect(try f.service.mendAudio(fileIds: [#require(row(f, book.id).id)], kinds: [.index]).mended.count == 1)
        }
        switch how {
        case "check": try f.service.checkFiles(again: true)
        case "listen":
            // As when the listen kept is of no use: the file is listened to again.
            try f.store.changeChecked(ofFiles: [try #require(try row(f, book.id).id)]) { _, checked in checked?.listen = nil }
            #expect(try f.service.listenThrough(bookId: book.id).files == 1)
        case "save": try save()
        case "index": try index()
        case "another program":
            var tags = F.meta("Retagged", "Ann Author")
            tags.publisher = "Somebody"
            try f.io.write(tags, to: try url())
        default:
            try save()
            try index()
        }
        // Any mend can give the file another print, which is noted with the rest.
        func now() throws -> FileFinding? { try row(f, book.id).checked?.filled?.damage }
        for _ in 1...2 {
            #expect(try filled != nil && now() == filled?.damage && listed(f) == [book.id] && damaged(f) == nil)
            try f.service.checkFiles()
        }
        // Another copy of the book takes its place.
        try book.whole.write(to: try url())
        if how == "listen" { try f.service.listenThrough(bookId: book.id) } else { try f.service.checkFiles() }
        #expect(try listed(f) == nil && row(f, book.id).checked?.filled == nil)
    }

    /// The sound went bad in the library, was filled, and the file is then replaced by the whole
    /// one it came in as, from a backup.
    @Test func AM42i_theWholeFilePutBackFromABackupIsNotWorthReplacing() throws {
        let f = try F()
        let book = try wornBook(f, cameLikeThat: false)
        try fill(f, book.id)
        for _ in 1...2 {
            #expect(try listed(f) == [book.id] && damaged(f) == nil)
            try f.service.checkFiles(again: true)
        }
        let url = f.store.url(for: try row(f, book.id))
        try f.io.write(F.meta("Retagged", "Ann Author"), to: url)
        try f.service.checkFiles()
        #expect(try listed(f) == [book.id])
        try book.whole.write(to: url)
        try f.service.checkFiles()
        #expect(try listed(f) == nil && f.service.fileFindings(ofBook: book.id).isEmpty)
    }

    /// The mend cannot be undone, and an edit made before it is: the file is still filled.
    @Test func AM42g_undoOfAnEarlierEditKeepsWhatWasFilled() throws {
        let f = try F()
        let book = try wornBook(f)
        var edit = BookEdit(book: try #require(try f.store.book(id: book.id)))
        edit.metadata.publisher = "Somebody"
        guard case .saved? = try f.service.save([edit]).first else { throw Boom() }
        try fill(f, book.id)
        let filled = try row(f, book.id).checked?.filled, url = f.store.url(for: try row(f, book.id))
        try f.io.write(F.meta("Retagged", "Ann Author"), to: url)
        #expect(try f.service.undoLastReporting().leftMended.count == 1)
        #expect(try row(f, book.id).checked?.filled == filled && listed(f) == [book.id])
        _ = try f.service.undoLastReporting()
        for _ in 1...2 {
            #expect(try filled != nil && row(f, book.id).checked?.filled == filled && listed(f) == [book.id])
            try f.service.checkFiles()
        }
    }

    @Test func AM42h_anOlderRowReadsAsBefore() throws {
        let plain = FileChecked(size: 1, modified: 2, findings: [FileFinding(.indexAtEnd)], audioChecks: 1)
        let text = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!text.contains("filled"))
        #expect(try JSONDecoder().decode(FileChecked.self, from: Data(text.utf8)) == plain)
        // One a later version wrote in another way costs only itself.
        let odd = text.dropLast() + #","filled":{"damage":7}}"#
        #expect(try JSONDecoder().decode(FileChecked.self, from: Data(odd.utf8)) == plain)
        var full = plain
        full.filled = FilledDamage(damage: FileFinding(fault: .soundDamaged, spans: [FileSpan(start: 1, end: 2)]), prints: ["p"])
        #expect(try JSONDecoder().decode(FileChecked.self, from: JSONEncoder().encode(full)) == full)
        // It is no fault, and nothing is offered for it.
        #expect(full.allFindings == plain.findings)
    }
}
