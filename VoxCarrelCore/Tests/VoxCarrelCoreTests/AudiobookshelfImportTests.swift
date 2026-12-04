import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Bringing a book in from an Audiobookshelf server, once its files are on this Mac.
@Suite struct AudiobookshelfImportTests {
    typealias F = LibraryFixture

    static func book(_ title: String = "Dune", _ author: String = "Frank Herbert") -> AudiobookshelfBook {
        var metadata = BookMetadata(title: title, authors: [author])
        metadata.narrators = ["Simon Vance"]
        metadata.series = "Dune Chronicles"
        metadata.seriesNumber = "1"
        metadata.year = 1965
        return AudiobookshelfBook(id: "abs-1", metadata: metadata, tags: ["Classics", "book club"], files: [], hasCover: false, addedAt: nil)
    }

    static let started = Date(timeIntervalSince1970: 1_790_000_000)
    static let finished = Date(timeIntervalSince1970: 1_791_000_000)
    static let now = Date(timeIntervalSince1970: 1_796_000_000)

    // AI1
    @Test func aBookComesInWithItsDetailsTagsFilesAndWhatWasHeard() throws {
        let f = try F()
        let audio = try f.makeM4B("anything.m4b", tags: BookMetadata(title: "wrong", authors: ["nobody"]))
        let progress = AudiobookshelfProgress(itemId: "abs-1", seconds: 120, isFinished: false, startedAt: Self.started, finishedAt: nil)
        let marks = [
            AudiobookshelfBookmark(itemId: "abs-1", title: "A good line", seconds: 60, madeAt: Self.started),
            AudiobookshelfBookmark(itemId: "abs-1", title: " ", seconds: 90, madeAt: nil),
        ]
        let outcome = try f.service.bringInAudiobookshelf(
            Self.book(), files: [audio], cover: nil, existing: nil, progress: progress, bookmarks: marks, now: Self.now)
        let id = try #require(outcome.bookId)
        #expect(outcome.imported && outcome.statusChanged && outcome.bookmarks == 3 && outcome.problem == nil)
        let stored = try #require(try f.store.book(id: id))
        // The server's details, not the file's own.
        #expect(stored.title == "Dune" && stored.authors == ["Frank Herbert"] && stored.narrators == ["Simon Vance"])
        #expect(stored.series == "Dune Chronicles" && stored.year == 1965)
        #expect(stored.tags.contains("Classics") && stored.tags.contains("book club"))
        #expect(try f.store.files(bookId: id).count == 1)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(stored.readStatus == .inProgress && stored.dateStarted == Self.started && stored.dateFinished == nil)
        let highlights = try f.store.highlights(forBook: id).sorted { ($0.location ?? 0) < ($1.location ?? 0) }
        #expect(highlights.map(\.text) == ["A good line", AudiobookshelfText.bookmark, AudiobookshelfText.place])
        #expect(highlights.map(\.location) == [60, 90, 120])
        #expect(highlights.allSatisfy { $0.locationKind == .time && $0.source == .own })
        #expect(highlights.first?.madeAt == Self.started)
    }

    // AI2
    @Test func runAgainNothingIsStoredTwiceAndThePlaceMovesOn() throws {
        let f = try F()
        let audio = try f.makeM4B("a.m4b", tags: BookMetadata(title: "Dune", authors: ["Frank Herbert"]))
        let mark = [AudiobookshelfBookmark(itemId: "abs-1", title: "A good line", seconds: 60, madeAt: nil)]
        func progress(_ seconds: Double, finished: Bool = false) -> AudiobookshelfProgress {
            AudiobookshelfProgress(
                itemId: "abs-1", seconds: seconds, isFinished: finished, startedAt: Self.started, finishedAt: finished ? Self.finished : nil)
        }
        let first = try f.service.bringInAudiobookshelf(
            Self.book(), files: [audio], cover: nil, existing: nil, progress: progress(120), bookmarks: mark, now: Self.now)
        let id = try #require(first.bookId)
        #expect(try f.service.audiobookshelfMatches([
            AudiobookshelfListed(id: "abs-1", title: "Dune", author: "Frank Herbert", asin: nil, isbn: nil, size: 1, audioFiles: 1, hasEbook: false),
            AudiobookshelfListed(id: "abs-2", title: "Emma", author: "Jane Austen", asin: nil, isbn: nil, size: 1, audioFiles: 1, hasEbook: false),
        ]) == ["abs-1": id])

        // The book is there already: no files are asked for, and the place moves.
        let second = try f.service.bringInAudiobookshelf(
            Self.book(), files: [], cover: nil, existing: id, progress: progress(300), bookmarks: mark, now: Self.now)
        #expect(second.bookId == id && !second.imported && !second.statusChanged && second.bookmarks == 0)
        #expect(try f.store.books().count == 1)
        var highlights = try f.store.highlights(forBook: id)
        #expect(highlights.count == 2)
        #expect(highlights.first { $0.text == AudiobookshelfText.place }?.location == 300)

        // Finished there: finished here, with the server's day, and the place stays where it was.
        let third = try f.service.bringInAudiobookshelf(
            Self.book(), files: [], cover: nil, existing: id, progress: progress(0, finished: true), bookmarks: [], now: Self.now)
        #expect(third.statusChanged && third.bookmarks == 0)
        let stored = try #require(try f.store.book(id: id))
        #expect(stored.readStatus == .finished && stored.dateStarted == Self.started && stored.dateFinished == Self.finished)
        highlights = try f.store.highlights(forBook: id)
        #expect(highlights.count == 2)

        // Begun again there, the book here does not go back.
        let fourth = try f.service.bringInAudiobookshelf(
            Self.book(), files: [], cover: nil, existing: id, progress: progress(10), bookmarks: [], now: Self.now)
        #expect(!fourth.statusChanged)
        #expect(try f.store.book(id: id)?.readStatus == .finished)
    }

    // AI3
    @Test func withNoFilesAndNoBookNothingIsDone() throws {
        let f = try F()
        let outcome = try f.service.bringInAudiobookshelf(
            Self.book(), files: [], cover: nil, existing: nil,
            progress: AudiobookshelfProgress(itemId: "abs-1", seconds: 5, isFinished: false, startedAt: nil, finishedAt: nil), bookmarks: [])
        #expect(outcome == AudiobookshelfOutcome())
        #expect(try f.store.books().isEmpty)
    }

    // AI4
    @Test func theServersCoverAndABookInSeveralFilesComeIn() throws {
        let f = try F()
        let parts = try f.makeMP3Parts(folder: "parts", tags: BookMetadata(title: "x", authors: ["y"]), count: 2)
        let ebook = try f.makeEPUB("emma.epub")
        let outcome = try f.service.bringInAudiobookshelf(
            Self.book("Emma", "Jane Austen"), files: parts + [ebook], cover: F.jpeg.data, existing: nil, progress: nil, bookmarks: [])
        let id = try #require(outcome.bookId)
        #expect(outcome.imported && !outcome.statusChanged && outcome.bookmarks == 0)
        #expect(try f.store.files(bookId: id).count == 3)
        #expect(f.service.covers.url(for: id) != nil)
        #expect(try f.store.book(id: id)?.readStatus == .unread)
        // What is no picture is not made a cover of.
        let other = try f.makeEPUB("other.epub")
        let plain = try f.service.bringInAudiobookshelf(
            Self.book("Persuasion", "Jane Austen"), files: [other], cover: Data("not a picture".utf8), existing: nil, progress: nil, bookmarks: [])
        #expect(plain.imported)
    }
}
