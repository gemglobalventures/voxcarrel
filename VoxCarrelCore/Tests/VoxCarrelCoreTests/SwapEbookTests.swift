import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// SE1–SE4: a better copy of a book's ebook takes the place of the ebook the book has.
@Suite struct SwapEbookTests {
    final class Trash: @unchecked Sendable { var names: [String] = [] }

    /// A library holding one book as a MOBI with an audiobook beside it, a highlight
    /// and a status.
    private func made(audio: Bool = true) throws -> (service: LibraryService, bookId: Int64, base: URL, trash: Trash) {
        let base = try makeTempDir()
        let inbox = base.appendingPathComponent("Inbox/The Long Road", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("not opened".utf8).write(to: inbox.appendingPathComponent("The Long Road.mobi"))
        if audio { try MediaFixtures.makeSilentMP3(seconds: 2).write(to: inbox.appendingPathComponent("The Long Road.mp3")) }
        let trash = Trash()
        let store = try LibraryStore(libraryRoot: base.appendingPathComponent("Library", isDirectory: true))
        let service = LibraryService(store: store, trashItem: { url in
            trash.names.append(url.lastPathComponent)
            try FileManager.default.removeItem(at: url)
        })
        var candidate = try #require(service.scan([inbox]).candidates.first)
        candidate.metadata = BookMetadata(title: "The Long Road", authors: ["Ann Author"])
        candidate.metadata.series = "The Saga"
        guard case .imported(let id, _) = try #require(try service.importItems([ImportItem(candidate: candidate)]).outcomes.first)
        else { throw LibraryError.bookNotFound(0) }
        try service.addHighlight(text: "A line worth keeping.", note: nil, toBook: id)
        try service.setReadStatus(.inProgress, for: [id])
        return (service, id, base, trash)
    }

    private func betterEbook(_ base: URL) throws -> CandidateBook {
        let dir = base.appendingPathComponent("Better", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = try MediaFixtures.makeEPUB3(in: dir, name: "The Long Road.epub")
        // A service of its own to scan with would do as well: the scan reads files only.
        return try #require(LibraryService(store: try LibraryStore(libraryRoot: base.appendingPathComponent("Scan"))).scan([file]).candidates.first)
    }

    // SE1: the EPUB takes the MOBI's place. The book is the same entry, with its audio,
    // highlights, series and status; the MOBI is in the Trash.
    @Test func SE1_anEPUBTakesTheMOBIsPlace() throws {
        let m = try made()
        let candidate = try betterEbook(m.base)
        let result = try m.service.importItems([ImportItem(candidate: candidate, target: .replacingEbook(of: m.bookId))])
        guard case .imported(let id, _) = try #require(result.outcomes.first) else {
            Issue.record("not swapped: \(result.outcomes)")
            return
        }
        #expect(id == m.bookId)
        #expect(try m.service.store.books().count == 1)
        let files = try m.service.store.files(bookId: id)
        #expect(files.filter { $0.role == .ebook }.map(\.format) == [.epub])
        #expect(files.filter { $0.role == .audio }.map(\.format) == [.mp3])
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: m.service.store.url(for: $0).path) })
        #expect(m.trash.names == ["The Long Road.mobi"])
        let book = try #require(try m.service.store.book(id: id))
        #expect(book.series == "The Saga" && book.readStatus == .inProgress && !book.needsAttention)
        #expect(book.title == "The Long Road" && book.wordCount == nil)
        #expect(try m.service.highlights(forBook: id).map(\.text) == ["A line worth keeping."])
        let left = try FileManager.default.contentsOfDirectory(atPath: m.service.store.url(forFolder: try #require(book.folderPath)).path)
        #expect(left.filter { $0.hasSuffix(".mobi") }.isEmpty)
        let report = try m.service.reconcile()
        #expect(report.booksWithMissingFiles.isEmpty && report.untrackedFiles.isEmpty)
    }

    // SE2: a book with no audio is swapped the same way, and its one file is the EPUB.
    @Test func SE2_aBookThatIsOnlyAnEbookIsSwappedToo() throws {
        let m = try made(audio: false)
        let result = try m.service.importItems([ImportItem(candidate: try betterEbook(m.base), target: .replacingEbook(of: m.bookId))])
        guard case .imported = try #require(result.outcomes.first) else {
            Issue.record("not swapped: \(result.outcomes)")
            return
        }
        let files = try m.service.store.files(bookId: m.bookId)
        #expect(files.map(\.format) == [.epub] && files[0].path.hasSuffix("/The Long Road.epub"))
        #expect(m.trash.names == ["The Long Road.mobi"])
    }

    // SE3: there must be an ebook on both sides, and a book to swap into. Nothing changes.
    @Test func SE3_thereMustBeAnEbookToReplaceAndOneToPutInItsPlace() throws {
        let m = try made()
        let candidate = try betterEbook(m.base)
        let gone = try m.service.importItems([ImportItem(candidate: candidate, target: .replacingEbook(of: 9_999))])
        guard case .failed(let reason) = try #require(gone.outcomes.first) else { Issue.record("not refused"); return }
        #expect(reason.contains("no longer in the library"))

        // A copy that is audio alone has no ebook to give.
        let mp3 = m.base.appendingPathComponent("Other/The Long Road.mp3")
        try FileManager.default.createDirectory(at: mp3.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MediaFixtures.makeSilentMP3(seconds: 3).write(to: mp3)
        let audioOnly = try #require(m.service.scan([mp3]).candidates.first)
        let none = try m.service.importItems([ImportItem(candidate: audioOnly, target: .replacingEbook(of: m.bookId))])
        guard case .failed(let why) = try #require(none.outcomes.first) else { Issue.record("not refused"); return }
        #expect(why.contains("no ebook to put in place"))
        let untouched = try m.service.store.files(bookId: m.bookId).count
        #expect(m.trash.names.isEmpty && untouched == 2)

        // A book that is audio alone has no ebook to replace.
        let other = try SwapEbookTests().madeAudioOnly()
        let refused = try other.service.importItems([ImportItem(candidate: try betterEbook(other.base), target: .replacingEbook(of: other.bookId))])
        guard case .failed(let last) = try #require(refused.outcomes.first) else { Issue.record("not refused"); return }
        #expect(last.contains("has no ebook filed in the library to replace"))
    }

    private func madeAudioOnly() throws -> (service: LibraryService, bookId: Int64, base: URL) {
        let base = try makeTempDir()
        let file = base.appendingPathComponent("Inbox/The Long Road.mp3")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MediaFixtures.makeSilentMP3(seconds: 2).write(to: file)
        let service = LibraryService(store: try LibraryStore(libraryRoot: base.appendingPathComponent("Library", isDirectory: true)))
        var candidate = try #require(service.scan([file]).candidates.first)
        candidate.metadata = BookMetadata(title: "The Long Road", authors: ["Ann Author"])
        guard case .imported(let id, _) = try #require(try service.importItems([ImportItem(candidate: candidate)]).outcomes.first)
        else { throw LibraryError.bookNotFound(0) }
        return (service, id, base)
    }

    // SE4: a copy with better audio and a better ebook replaces both at once.
    @Test func SE4_audioAndEbookAreReplacedTogether() throws {
        let m = try made()
        let dir = m.base.appendingPathComponent("Both/The Long Road", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try MediaFixtures.makeEPUB3(in: dir, name: "The Long Road.epub")
        try MediaFixtures.makeChapteredM4B(at: dir.appendingPathComponent("The Long Road.m4b"), seconds: 4, chapters: [(0, "One"), (2, "Two")])
        let candidate = try #require(m.service.scan([dir]).candidates.first)
        let result = try m.service.importItems([ImportItem(candidate: candidate, target: .replacingAudioAndEbook(of: m.bookId))])
        guard case .imported = try #require(result.outcomes.first) else {
            Issue.record("not swapped: \(result.outcomes)")
            return
        }
        let files = try m.service.store.files(bookId: m.bookId)
        #expect(Set(files.map(\.format)) == [.m4b, .epub] && files.count == 2)
        // The old audio had been named as a part beside the new before it went.
        #expect(m.trash.names.count == 2 && m.trash.names.contains("The Long Road.mobi") && m.trash.names.contains { $0.hasSuffix(".mp3") })
        let report = try m.service.reconcile()
        #expect(report.booksWithMissingFiles.isEmpty && report.untrackedFiles.isEmpty)
    }
}
