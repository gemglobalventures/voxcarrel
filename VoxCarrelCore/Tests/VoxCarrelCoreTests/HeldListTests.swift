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

    // HF8: a list made by hand says more, a column each: the series and its number, and
    // where and how each book is held. Rows that say nothing are held as the list is.
    @Test func HF8_aListMadeByHandSaysTheSeriesAndWhereAndHowEachBookIsHeld() throws {
        let list = """
            Title,Author,Series,Number,Format,Place,How
            A Made-Up Book,Ann Author,The Made-Up Saga,2,ebook,apple books,bought
            Another One,Bob Writer,,7,Audiobook,Libby,borrowed
            A Third,Cy Scribe,,,,Humble Bundle,
            A Fourth,Dee Penn,,,,,
            """
        let items = try HeldListFile.items(in: Data(list.utf8))
        #expect(items.map(\.series) == ["The Made-Up Saga", nil, nil, nil])
        // A number means nothing without its series.
        #expect(items.map(\.seriesNumber) == ["2", nil, nil, nil])
        #expect(items.map(\.place) == [.appleBooks, .libby, .other, nil])
        #expect(items.map(\.placeName) == [nil, nil, "Humble Bundle", nil])
        #expect(items.map(\.holding) == [.purchased, .borrowed, nil, nil])
        #expect(HeldListFile.place("Google Play").kind == .googlePlay && HeldListFile.place("LIBRO.FM").kind == .libroFm)
        #expect(HeldListFile.holding("Kindle Unlimited") == .included && HeldListFile.holding("wishlist") == .saved)
        #expect(HeldListFile.holding("maybe") == nil)

        let f = try F()
        let report = try f.service.bringInHeldList(
            items, on: .other, placeName: "My Shelf App", form: .ebook, holding: .saved, apply: true)
        #expect(report.added.count == 4)
        func book(_ title: String) throws -> Book { try #require(try f.store.books().first { $0.title == title }) }
        let first = try book("A Made-Up Book")
        #expect(first.series == "The Made-Up Saga" && first.seriesNumber == "2")
        #expect(first.externalCopies.map(\.kind) == [.appleBooks] && first.externalCopies[0].holding == .purchased)
        #expect(first.externalCopies[0].form == .ebook && first.externalCopies[0].placeName == nil)
        let second = try book("Another One").externalCopies[0]
        #expect(second.kind == .libby && second.form == .audio && second.holding == .borrowed)
        // A place of the row's own: its name, and nothing said of how.
        let third = try book("A Third").externalCopies[0]
        #expect(third.kind == .other && third.placeName == "Humble Bundle" && third.holding == nil)
        // A row that says nothing is held as the whole list is said to be.
        let fourth = try book("A Fourth").externalCopies[0]
        #expect(fourth.kind == .other && fourth.placeName == "My Shelf App" && fourth.holding == .saved && fourth.form == .ebook)
        // Done again it changes nothing.
        let again = try f.service.bringInHeldList(
            items, on: .other, placeName: "My Shelf App", form: .ebook, holding: .saved, apply: true)
        #expect(again.changesNothing && again.alreadyThere == 4)
    }

    // HF9: Goodreads' export, by its own headings (made-up rows): the series it writes in
    // the title, its two columns of authors, its numbers written ="…", and its binding.
    @Test func HF9_goodreadsExportIsReadAsItComes() throws {
        let export = #"""
            Book Id,Title,Author,Author l-f,Additional Authors,ISBN,ISBN13,My Rating,Average Rating,Publisher,Binding,Number of Pages,Year Published,Original Publication Year,Date Read,Date Added,Bookshelves,Bookshelves with positions,Exclusive Shelf,My Review,Spoiler,Private Notes,Read Count,Owned Copies
            101,"A Made-Up Book (The Made-Up Saga, #2)",Ann Author,"Author, Ann","Bob Writer, Cy Scribe","=""0000000019""","=""9780000000002""",4,3.91,Made-Up House,Kindle Edition,320,2019,2018,2021/03/09,2021/02/01,,,read,,,,1,0
            102,Another One (A Subtitle in Brackets),Dee Penn,"Penn, Dee",,"=""""","=""""",0,4.10,Made-Up House,Audible Audio,,2020,2020,,2022/11/30,to-read,to-read (#1),to-read,,,,0,0
            103,A Third,Eve Quill,"Quill, Eve",,"=""0000000027""","=""""",0,3.5,Made-Up House,Paperback,200,1999,1999,,2020/01/15,,,read,,,,1,0
            """#
        let items = try HeldListFile.items(in: Data(export.utf8))
        #expect(items.map(\.title) == ["A Made-Up Book", "Another One (A Subtitle in Brackets)", "A Third"])
        #expect(items[0].series == "The Made-Up Saga" && items[0].seriesNumber == "2" && items[1].series == nil)
        #expect(items[0].authors == ["Ann Author", "Bob Writer", "Cy Scribe"] && items[1].authors == ["Dee Penn"])
        #expect(items.map(\.isbn) == ["9780000000002", nil, "0000000027"])
        #expect(items.map(\.form) == [.ebook, .audio, nil])
        #expect(items.map(\.year) == [2019, 2020, 1999])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let added = try #require(items[0].since)
        #expect(utc.dateComponents([.year, .month, .day], from: added) == DateComponents(year: 2021, month: 2, day: 1))
        #expect(HeldListFile.seriesInTitle("Plain Title") == nil)
        #expect(HeldListFile.seriesInTitle("Half a Book (Saga #1.5)")?.number == "1.5")
    }

    @Test func HF6_namesInOneCellArePartedWhereTheyAreSeveral() {
        #expect(HeldListFile.names("A B; C D") == ["A B", "C D"])
        #expect(HeldListFile.names("A B and C D") == ["A B", "C D"])
        #expect(HeldListFile.names("Herbert, Frank") == ["Herbert, Frank"])
        #expect(HeldListFile.names("A B, C D, a b") == ["A B", "C D"])
        #expect(HeldListFile.names(nil).isEmpty && HeldListFile.names("  ").isEmpty)
    }
}
