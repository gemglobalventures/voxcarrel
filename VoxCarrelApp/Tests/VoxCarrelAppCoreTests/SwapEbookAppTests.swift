import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// A better copy of an ebook offered as a swap in the import review.
@MainActor
@Suite struct SwapEbookAppTests {
    @Test func anEbookCopyIsDescribedByItsKinds() {
        #expect(EbookCopyText.text(formats: []) == nil)
        #expect(EbookCopyText.text(formats: [.mobi]) == "MOBI")
        #expect(EbookCopyText.text(formats: [.epub, .pdf, .epub]) == "EPUB and PDF")
    }

    @Test func aBetterCopyIsOfferedInPlaceOfTheEbookABookHas() async throws {
        let h = try await Harness.demo()
        // A demo ebook, and another copy of it arriving as an EPUB.
        let row = try #require(h.model.rows.first { $0.hasEbook && $0.hasFiles && !$0.hasAudio && $0.formats == [.epub] })
        let inbox = try Harness.inbox()
        let dir = inbox.appendingPathComponent("Better", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = try MediaFixtures.makeEPUB3(in: dir, name: "\(row.book.title).epub")
        _ = try FileMetadataIO().write(BookMetadata(title: row.book.title, authors: row.book.authors), cover: .keep, to: file)

        await h.model.beginImport([file])
        await h.model.settle()
        var review = try #require(h.model.review)
        var entry = try #require(review.entries.first)
        #expect(entry.existingMatch?.id == row.id)
        if !entry.addToExisting { h.model.updateReview { $0.setAddToExisting(true, for: entry.id) } }
        review = try #require(h.model.review)
        entry = try #require(review.entries.first)
        #expect(entry.offersReplaceEbook && !entry.replacesEbook && !entry.offersReplaceAudio)
        // Left off, it is added beside what the book has, as ever.
        if case .existing(let id) = try #require(review.items().first).target { #expect(id == row.id) } else { Issue.record("not added") }
        let off = try #require(review.replaceEbookText(of: entry.id))
        #expect(off.contains("It has: EPUB.") && off.contains("This copy: EPUB.") && off.contains("beside the ebook it has"))

        h.model.updateReview { $0.setReplacesEbook(true, for: entry.id) }
        review = try #require(h.model.review)
        #expect(try #require(review.items().first).target == .replacingEbook(of: row.id))
        #expect(review.replaceEbookText(of: entry.id)?.contains("goes to the Trash once this copy is in") == true)

        await h.model.confirmImport()
        await h.model.settle()
        let after = try #require(h.model.rows.first { $0.id == row.id })
        #expect(after.formats == [.epub])
        #expect(h.model.rows.filter { $0.book.title == row.book.title }.count == 1)
        #expect(after.book.readStatus == row.book.readStatus)
    }
}
