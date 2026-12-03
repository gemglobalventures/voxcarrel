import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// HF1–HF6: a list of books held somewhere, saved as a file, brought into the library.
@Suite struct HeldListTests {
    typealias F = LibraryFixture

    private let list = """
        Title,Authors,Narrators,Publication Date,Purchase Date,Notes
        "Dune","Frank Herbert","Scott Brick, Orlagh Cassidy",1965-08-01,2021-03-09,"one, with a comma"
        "The ""Quoted"" One","Le Guin, Ursula K.",,2000-01-01,03/15/2022,
        ,No Title,,,,
        "A Long
        Title",Ann Author & Bob Writer,Nell Reader,,"March 9, 2024",

        """

    @Test func HF1_theRowsAreReadWhateverIsInTheFields() throws {
        let items = try HeldListFile.items(in: Data(list.utf8))
        #expect(items.map(\.title) == ["Dune", "The \"Quoted\" One", "A Long\nTitle"])
        #expect(items[0].authors == ["Frank Herbert"] && items[0].narrators == ["Scott Brick", "Orlagh Cassidy"])
        #expect(items[0].year == 1965)
        #expect(items[1].authors == ["Le Guin, Ursula K."] && items[1].narrators.isEmpty)
        #expect(items[2].authors == ["Ann Author", "Bob Writer"] && items[2].year == nil)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func day(_ date: Date?) -> [Int] {
            guard let date else { return [] }
            let parts = utc.dateComponents([.year, .month, .day], from: date)
            return [parts.year ?? 0, parts.month ?? 0, parts.day ?? 0]
        }
        #expect(day(items[0].since) == [2021, 3, 9] && day(items[1].since) == [2022, 3, 15] && day(items[2].since) == [2024, 3, 9])
    }

    @Test func HF2_theColumnsAreFoundByTheirHeadingsInAnyOrderAndAFileThatIsNoListIsRefused() throws {
        let other = "\u{FEFF}Date Bought;x,Series Title,Author Name,TITLE\r\n2020-01-02,Saga,Someone Else,Second\r\n"
        let items = try HeldListFile.items(in: Data(other.utf8))
        #expect(items.count == 1 && items[0].title == "Second" && items[0].authors == ["Someone Else"] && items[0].since != nil)
        #expect(throws: HeldListFile.Problem.notAList) { try HeldListFile.items(in: Data("Name,Price\nA,1\n".utf8)) }
        #expect(throws: HeldListFile.Problem.notAList) { try HeldListFile.items(in: Data()) }
        #expect(HeldListFile.date("yesterday") == nil && HeldListFile.date("2024-03-09 10:11:12 UTC") != nil)
    }

    @Test func HF3_aBookTheLibraryHasIsMarkedAndOneItLacksIsAddedWithNoFiles() throws {
        let f = try F()
        let tags = F.meta("Dune", "Frank Herbert")
        let file = try f.makeEPUB("dune.epub")
        let dune = try f.importedId(try f.service.importItems([ImportItem(candidate: f.candidate([file], tags))]).outcomes[0])
        let items = try HeldListFile.items(in: Data(list.utf8))
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Asked first: nothing changes.
        let would = try f.service.bringInHeldList(items, on: .libroFm, form: .audio, holding: .purchased, apply: false, now: now)
        #expect(would.marked == ["Dune"] && would.added.count == 2 && would.alreadyThere == 0)
        #expect(try f.store.books().count == 1)
        #expect(try f.store.book(id: dune)?.externalCopies.isEmpty == true)

        let did = try f.service.bringInHeldList(items, on: .libroFm, form: .audio, holding: .purchased, apply: true, now: now)
        #expect(did == would)
        let books = try f.store.books()
        #expect(books.count == 3)
        let copy = try #require(try f.store.book(id: dune)?.externalCopies.first)
        #expect(copy.kind == .libroFm && copy.form == .audio && copy.holding == .purchased && copy.asOf == now && copy.since != nil)
        let added = try #require(books.first { $0.title == "The \"Quoted\" One" })
        #expect(added.folderPath == nil && added.authors == ["Le Guin, Ursula K."] && added.year == 2000)
        #expect(try f.store.files(bookId: try #require(added.id)).isEmpty && added.isOwned(on: .libroFm))
    }

    @Test func HF4_doneAgainItChangesNothingAndTwoRowsOfOneBookAreOneBook() throws {
        let f = try F()
        let twice = [HeldListItem(title: "Dune", authors: ["Frank Herbert"]), HeldListItem(title: "Dune", authors: ["Frank Herbert"])]
        let first = try f.service.bringInHeldList(twice, on: .chirp, form: .audio, holding: .purchased, apply: true)
        #expect(first.added == ["Dune"] && first.alreadyThere == 1)
        #expect(try f.store.books().count == 1)
        let again = try f.service.bringInHeldList(twice, on: .chirp, form: .audio, holding: .purchased, apply: true)
        #expect(again.changesNothing && again.alreadyThere == 2)
        // The same list from another place marks the same book there too.
        let other = try f.service.bringInHeldList(twice, on: .libroFm, form: .audio, holding: .purchased, apply: true)
        #expect(other.marked == ["Dune"] && other.added.isEmpty)
        #expect(try f.store.books().first?.externalCopies.map(\.kind) == [.chirp, .libroFm])
    }

    @Test func HF5_theHistorySaysItWasBoughtOnTheDayTheListSays() throws {
        let f = try F()
        let bought = Date(timeIntervalSince1970: 1_615_248_000)
        _ = try f.service.bringInHeldList(
            [HeldListItem(title: "Dune", authors: ["Frank Herbert"], since: bought)], on: .libroFm, form: .audio, holding: .purchased,
            apply: true)
        let id = try #require(try f.store.books().first?.id)
        let held = try #require(try f.store.events(forBook: id).first { $0.kind == .held })
        #expect(held.at == bought && held.basis == .source && held.detail["place"] == "libroFm")
    }

    // HF7: Libro.fm's own export, by its real headings and the way it writes a day.
    @Test func HF7_libroFmsOwnExportIsReadWithItsNumberAndItsDays() throws {
        let export = """
            Title,Type,Author(s),Narrator(s),ISBN,Publication Date,Date Purchased,URL
            A Made-Up Book,Audiobook,Ann Author,Nell Reader,9780000000002,"August 12, 2025","December 3, 2026",https://libro.fm/audiobooks/9780000000002-a-made-up-book
            Another One,Audiobook,"Bob Writer, Cy Scribe",Nell Reader,9780000000019,"May 1, 2019","May 30, 2024",https://libro.fm/audiobooks/9780000000019-another-one

            """
        let items = try HeldListFile.items(in: Data(export.utf8))
        #expect(items.map(\.title) == ["A Made-Up Book", "Another One"])
        #expect(items[0].authors == ["Ann Author"] && items[0].narrators == ["Nell Reader"])
        #expect(items[0].isbn == "9780000000002" && items[0].form == .audio && items[0].year == 2025)
        #expect(items[1].authors == ["Bob Writer", "Cy Scribe"] && items[1].year == 2019)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let bought = try #require(items[0].since)
        #expect(utc.dateComponents([.year, .month, .day], from: bought) == DateComponents(year: 2026, month: 12, day: 3))
        #expect(items[1].since.map { utc.component(.month, from: $0) } == 5)
        #expect(HeldListFile.isbn("978-0-00-000000-2") == "9780000000002" && HeldListFile.isbn("B00ABCDEFG") == nil)
        #expect(HeldListFile.form("eBook") == .ebook && HeldListFile.form("Bundle") == nil)

        // Brought in: the copy carries the number, and a new book takes it as its own.
        let f = try F()
        _ = try f.service.bringInHeldList(items, on: .libroFm, form: .ebook, holding: .purchased, apply: true)
        let book = try #require(try f.store.books().first { $0.title == "A Made-Up Book" })
        #expect(book.isbn == "9780000000002" && book.narrators == ["Nell Reader"])
        let copy = try #require(book.externalCopies.first)
        #expect(copy.kind == .libroFm && copy.form == .audio && copy.itemId == "9780000000002" && copy.holding == .purchased)
        #expect(copy.since == bought)
    }

    @Test func HF6_namesInOneCellArePartedWhereTheyAreSeveral() {
        #expect(HeldListFile.names("A B; C D") == ["A B", "C D"])
        #expect(HeldListFile.names("A B and C D") == ["A B", "C D"])
        #expect(HeldListFile.names("Herbert, Frank") == ["Herbert, Frank"])
        #expect(HeldListFile.names("A B, C D, a b") == ["A B", "C D"])
        #expect(HeldListFile.names(nil).isEmpty && HeldListFile.names("  ").isEmpty)
    }
}
