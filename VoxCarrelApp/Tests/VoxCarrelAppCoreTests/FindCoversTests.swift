import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// Find Covers: books with no cover are looked up on a click, and only they, and a cover
/// is never replaced. The lookup is always the test's own: nothing reaches the network.
@MainActor
@Suite struct FindCoversTests {
    static let goodreads = #"""
        Book Id,Title,Author,Author l-f,Additional Authors,ISBN,ISBN13,My Rating,Average Rating,Publisher,Binding,Number of Pages,Year Published,Date Read,Date Added,Bookshelves,Exclusive Shelf,Read Count
        1,"Kim (India, #1)",Rudyard Kipling,"Kipling, Rudyard",,"=""0141326417""","=""9780441013593""",4,3.9,Penguin,Kindle Edition,336,1901,2026/01/12,2026/01/02,,read,1
        2,Dracula,Bram Stoker,"Stoker, Bram",,"=""""","=""""",0,4.0,Penguin,Paperback,418,1897,,2025/11/03,,read,1
        4,Emma,Jane Austen,"Austen, Jane",,"=""""","=""""",0,4.0,Penguin,Hardcover,474,1815,,2026/02/14,to-read,to-read,0

        """#

    /// A library holding three books that have no files and no cover.
    private func library() async throws -> (Harness, [Int64]) {
        let h = try await Harness.empty()
        let url = h.root.appendingPathComponent("export.csv")
        try Self.goodreads.write(to: url, atomically: true, encoding: .utf8)
        await h.model.beginReadingHistory(fromFile: url)
        await h.model.readingHistory?.confirm()
        let worker = try #require(h.model.worker)
        let read = try await worker.rows(for: .readNotOwned, search: "").map(\.id)
        let wished = try await worker.rows(for: .wishList, search: "").map(\.id)
        let ids = read + wished
        #expect(ids.count == 3)
        h.model.readingHistory?.cancel()
        return (h, ids)
    }

    private static let image = CoverImage(data: Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]), mime: "image/jpeg")
    private static let other = CoverImage(data: Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 9, 9]), mime: "image/jpeg")

    /// Remembers which books were asked about.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int64] = []
        var ids: [Int64] { lock.withLock { stored } }
        func add(_ id: Int64) { lock.withLock { stored.append(id) } }
    }

    private final class Holder: @unchecked Sendable {
        var session: FindCoversSession?
    }

    @Test func onlyBooksWithoutACoverAreAsked() async throws {
        let (h, ids) = try await library()
        let worker = try #require(h.model.worker)
        #expect(try await worker.setCoverIfNone(Self.image, for: ids[0]))
        let asked = Asked()
        let session = try #require(h.model.makeFindCovers(for: ids) { row in asked.add(row.id); return nil })
        await session.start()
        #expect(Set(asked.ids) == Set(ids.dropFirst()))
        #expect(session.progress.of == 2 && session.progress.done == 2 && session.progress.found == 0)
        #expect(session.text == "0 covers found. 2 books keep their drawn cover.")
    }

    @Test func aFoundCoverIsKept() async throws {
        let (h, ids) = try await library()
        let worker = try #require(h.model.worker)
        let session = try #require(h.model.makeFindCovers(for: [ids[1]]) { _ in Self.image })
        await session.start()
        #expect(session.progress.found == 1)
        let row = try #require(try await worker.rows(forBookIds: [ids[1]]).first)
        let url = try #require(row.coverURL)
        #expect(try Data(contentsOf: url) == Self.image.data)
        #expect(session.text == "1 cover found. 0 books keep their drawn cover.")
    }

    @Test func aBookWithACoverIsNeverReplaced() async throws {
        let (h, ids) = try await library()
        let worker = try #require(h.model.worker)
        #expect(try await worker.setCoverIfNone(Self.image, for: ids[0]))
        // Asked about by name, the book is still passed over; and writing one directly is refused.
        let session = try #require(h.model.makeFindCovers(for: [ids[0]]) { _ in Self.other })
        await session.start()
        #expect(session.progress.of == 0 && session.progress.found == 0)
        #expect(try await worker.setCoverIfNone(Self.other, for: ids[0]) == false)
        let row = try #require(try await worker.rows(forBookIds: [ids[0]]).first)
        #expect(try Data(contentsOf: try #require(row.coverURL)) == Self.image.data)
    }

    @Test func stopStops() async throws {
        let (h, ids) = try await library()
        let holder = Holder()
        let asked = Asked()
        let session = try #require(h.model.makeFindCovers(for: ids) { row in
            asked.add(row.id)
            await MainActor.run { holder.session?.stop() }
            return nil
        })
        holder.session = session
        await session.start()
        #expect(asked.ids.count == 1)
        #expect(session.phase == .finished)
    }

    @Test func noCoverIsWrittenAfterStop() async throws {
        let (h, ids) = try await library()
        let worker = try #require(h.model.worker)
        let holder = Holder()
        let session = try #require(h.model.makeFindCovers(for: ids) { _ in
            await MainActor.run { holder.session?.stop() }
            return Self.image
        })
        holder.session = session
        await session.start()
        #expect(session.progress.found == 0)
        for row in try await worker.rows(forBookIds: ids) { #expect(row.coverURL == nil) }
    }

    @Test func switchingListStopsARunningLook() async throws {
        let (h, ids) = try await library()
        h.model.sidebarSelection = .readNotOwned
        let asked = Asked()
        let holder = Holder()
        let session = try #require(h.model.makeFindCovers(for: ids) { row in
            asked.add(row.id)
            // The owner picks another list while the first book is being looked up.
            await MainActor.run { h.model.sidebarSelection = .allBooks }
            return Self.image
        })
        holder.session = session
        h.model.findCovers = session
        await session.start()
        #expect(h.model.findCovers == nil)
        #expect(asked.ids.count == 1 && session.progress.found == 0)
    }

    @Test func theMatchIsTheBookAndNotAnotherThatSharesItsOpening() {
        func accepts(_ title: String, _ authors: [String], isbn: String? = nil, of book: String, by own: [String], sent: String? = nil) -> Bool {
            var found = BookMetadata(title: title, authors: authors)
            found.isbn = isbn
            return CoverMatch.accepts(found, title: book, authors: own, isbn: sent)
        }
        #expect(!accepts("Kimberley's Secret", ["Rudyard Kipling"], of: "Kim", by: ["Rudyard Kipling"]))
        #expect(!accepts("Dune Messiah", ["Frank Herbert"], of: "Dune", by: ["Frank Herbert"]))
        #expect(!accepts("Dune", ["Someone Else"], of: "Dune", by: ["Frank Herbert"]))
        #expect(accepts("Dune", ["Frank Herbert"], of: "Dune", by: ["Frank Herbert"]))
        #expect(accepts("Dune: Deluxe Edition", ["Frank Herbert"], of: "Dune", by: ["Frank Herbert"]))
        // No author known: the same title only, not a subtitle form.
        #expect(accepts("Dune", [], of: "Dune", by: []))
        #expect(!accepts("Dune: Deluxe Edition", [], of: "Dune", by: []))
        // A result that names no author is not the work of a book that has one.
        #expect(!accepts("Dune", [], of: "Dune", by: ["Frank Herbert"]))
        #expect(!accepts("Dune", ["  "], of: "Dune", by: ["Frank Herbert"]))
        // The ISBN that was sent is enough, in either of its forms.
        #expect(accepts("Dune", [], isbn: "9780441013593", of: "Dune", by: ["Frank Herbert"], sent: "9780441013593"))
        #expect(accepts("Another Name", ["Nobody"], isbn: "9780441013593", of: "Dune", by: ["Frank Herbert"], sent: "0441013597"))
    }

    @Test func foundCoverTakesTheRightResultOnly() async throws {
        let (h, ids) = try await library()
        let worker = try #require(h.model.worker)
        h.lookup.find(.openLibrary, [
            foundBook(.openLibrary, "wrongTitle", title: "Dracula Returns", authors: ["Bram Stoker"], cover: true),
            foundBook(.openLibrary, "wrongAuthor", title: "Dracula", authors: ["Someone Else"], cover: true),
            foundBook(.openLibrary, "right", title: "Dracula", authors: ["Bram Stoker"], cover: true),
        ])
        h.lookup.cover(Self.image.data)
        let row = try #require(try await worker.rows(forBookIds: ids).first { $0.book.title == "Dracula" })
        let cover = await worker.foundCover(for: row)
        #expect(cover?.data == Self.image.data)
        #expect(h.lookup.coverURLs.map(\.lastPathComponent) == ["right.jpg"])
    }

    @Test func nothingRunsUntilStart() async throws {
        let (h, ids) = try await library()
        let asked = Asked()
        let session = try #require(h.model.makeFindCovers(for: ids) { row in asked.add(row.id); return nil })
        _ = h.model.booksToFindCoversFor
        #expect(asked.ids.isEmpty && session.phase == .ready && session.text == nil)
        #expect(h.lookup.asked.isEmpty)
    }

    @Test func theSentenceNamesTheSourcesAsked() {
        #expect(FindCoversText.beside == "Looks each book up by title, author and ISBN at Open Library and Audible. Nothing else is sent.")
        #expect(LibraryWorker.coverSources == [.openLibrary, .audible])
        #expect(FindCoversText.running(done: 12, of: 40, found: 9) == "Looking for covers: 12 of 40, 9 found")
        #expect(FindCoversText.finished(found: 9, of: 40) == "9 covers found. 31 books keep their drawn cover.")
    }

    @Test func theButtonStartsAtOnceAndHasNoEllipsis() {
        #expect(FindCoversText.buttonTitle == "Find Covers")
    }
}
