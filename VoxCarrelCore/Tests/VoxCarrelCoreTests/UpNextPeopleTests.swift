import Foundation
import Testing
@testable import VoxCarrelCore

/// Up Next is worked out for one person from their own readings.
@Suite struct UpNextPeopleTests {
    typealias F = LibraryFixture
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func add(
        _ f: F, _ title: String, series: String? = nil, number: String? = nil, status: ReadStatus = .unread,
        asin: String? = nil
    ) throws -> Int64 {
        var metadata = BookMetadata(title: title, authors: ["Tom Clancy"])
        metadata.series = series
        metadata.seriesNumber = number
        var book = Book(metadata: metadata)
        book.readStatus = status
        book.asin = asin
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func ids(_ items: [UpNextItem]) -> [Int64?] {
        items.map { item in if case .book(let book) = item { return book.id } else { return nil } }
    }

    @Test func aPersonsUpNextComesFromTheirOwnLines() throws {
        let f = try F()
        let one = try add(f, "A One", series: "Saga", number: "1", status: .finished)
        let two = try add(f, "A Two", series: "Saga", number: "2", status: .finished)
        let three = try add(f, "A Three", series: "Saga", number: "3")
        let b = try add(f, "B")
        let amy = try f.store.addPatron(named: "Amy").id
        try f.store.recordLine(.finished, ofBook: one, for: amy, at: now)
        try f.store.recordLine(.started, ofBook: b, for: amy, at: now)

        let list = try f.service.upNext(for: amy)
        #expect(list.inProgress.map(\.id) == [b])
        #expect(ids(list.nextInSeries) == [two])
        #expect(list.queued.isEmpty)
        // The owner's own list goes by the book's status: they finished both, and are reading nothing.
        let owners = try f.service.upNext(for: nil)
        #expect(owners.inProgress.isEmpty)
        #expect(ids(owners.nextInSeries) == [three])
    }

    @Test func theOwnersQueueIsNotAnyoneElses() throws {
        let f = try F()
        let c = try add(f, "C")
        let amy = try f.store.addPatron(named: "Amy").id
        try f.service.addToUpNext([c])
        #expect(try f.service.upNext().queued.map(\.id) == [c])
        #expect(try f.service.upNext(for: amy).queued.isEmpty)
    }

    /// Jack Ryan 1 to 3 in one library, of which 2 is not offered, and in another library 1 and 3 alone:
    /// someone who finished 1 is told the same next book in both, with the series checked against Audible's list or not.
    @Test(arguments: [false, true])
    func aPersonsUpNextAmongTheirBooksIsAsALibraryOfOnlyThose(_ checked: Bool) throws {
        func library(holdingTwo: Bool) throws -> (f: F, amy: Int64, offered: Set<Int64>) {
            let f = try F()
            let one = try add(f, "The Hunt for Red October", series: "Jack Ryan", number: "1", asin: "B000000001")
            if holdingTwo { _ = try add(f, "Patriot Games", series: "Jack Ryan", number: "2", asin: "B000000002") }
            let three = try add(f, "The Cardinal of the Kremlin", series: "Jack Ryan", number: "3", asin: "B000000003")
            if checked {
                try f.service.saveSeriesList(SeriesStoreTests.list(SeriesStoreTests.four), forSeries: "Jack Ryan", now: now)
            }
            let amy = try f.store.addPatron(named: "Amy").id
            try f.store.recordLine(.finished, ofBook: one, for: amy, at: now)
            return (f, amy, [one, three])
        }
        func said(_ items: [UpNextItem]) -> [String] {
            items.map { item in
                switch item {
                case .book(let book): return book.title
                case .missing(let entry, _): return "missing " + entry.entry.preferred.title
                }
            }
        }
        let whole = try library(holdingTwo: true)
        let theirs = try library(holdingTwo: false)
        let among = try whole.f.service.upNext(for: whole.amy, among: whole.offered)
        let alone = try theirs.f.service.upNext(for: theirs.amy)
        #expect(said(among.nextInSeries) == said(alone.nextInSeries))
        #expect(!alone.nextInSeries.isEmpty)
    }
}
