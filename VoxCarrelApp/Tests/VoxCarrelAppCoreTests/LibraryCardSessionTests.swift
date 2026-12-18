import AppKit
import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// The library card's sheet: which card it opens on, what changing it does to the
/// content, and the picture drawn from it.
@MainActor
@Suite struct LibraryCardSessionTests {
    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// A library with `count` books read in 2026, one a day from 1 January, and four
    /// more that are not read.
    private func library(reading count: Int) async throws -> Harness {
        let h = try await Harness.empty()
        for n in 1...(count + 4) {
            var book = Book(
                metadata: BookMetadata(title: "Title \(n)", authors: ["Ann Author"]), folderPath: nil,
                needsAttention: false)
            book.externalCopies = [ExternalCopy(kind: .audible, form: .audio, store: "uk")]
            book.durationSeconds = 3 * 3600
            let saved = try h.store().insert(book, files: [])
            if n <= count {
                _ = try h.store().addReading(toBook: saved.id!, on: noon(2026, 1, n), basis: .byHand)
            }
        }
        await h.model.reloadAll()
        return h
    }

    private func open(_ h: Harness, showing kind: LibraryCardContent.Kind? = nil) async throws -> LibraryCardSession {
        await h.model.beginLibraryCard(showing: kind)
        return try #require(h.model.libraryCard)
    }

    @Test func itStartsOnTheNewestFullYear() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        #expect(session.kind == .year(2026))
        #expect(session.thinYearNote == nil)
        #expect(session.years == [2026])
        #expect(session.content.title == "LIBRARY CARD · 2026")
    }

    @Test func aThinYearStartsOnTheLibraryCard() async throws {
        let h = try await library(reading: 3)
        let session = try await open(h)
        #expect(session.kind == .library)
        #expect(session.thinYearNote == "2026 has 3 dated books, so the library card is shown first.")
    }

    @Test func withNothingReadItStartsOnTheLibraryCard() async throws {
        let h = try await library(reading: 0)
        let session = try await open(h)
        #expect(session.kind == .library)
        #expect(session.thinYearNote == nil)
        #expect(LibraryCardPicture.png(session.content, covers: [:]) != nil)
    }

    @Test func theCardCanBeOpenedOnAChosenKind() async throws {
        let h = try await library(reading: 3)
        let session = try await open(h, showing: .year(2026))
        #expect(session.kind == .year(2026))
        // The year card stays; the note offers the library card.
        #expect(session.thinYearNote == "Only 3 books have a date in 2026. The library card may make a fuller picture.")
        session.kind = .library
        #expect(session.thinYearNote == nil)
    }

    @Test func pickingAThinYearShowsTheNote() async throws {
        let h = try await library(reading: 3)
        let session = try await open(h)
        // Opened on the library because the year is thin: that is what the note says.
        #expect(session.thinYearNote == "2026 has 3 dated books, so the library card is shown first.")
        session.kind = .year(2026)
        session.kind = .library
        #expect(session.thinYearNote == nil)
        session.kind = .year(2026)
        #expect(session.thinYearNote == "Only 3 books have a date in 2026. The library card may make a fuller picture.")
    }

    @Test func thereIsNothingToShowInAnEmptyLibrary() async throws {
        let h = try await Harness.empty()
        #expect(!h.model.canMakeLibraryCard)
        await h.model.beginLibraryCard()
        #expect(h.model.libraryCard == nil)
    }

    @Test func theCardIsMadeFromAFreshReading() async throws {
        let h = try await library(reading: 12)
        await h.model.statistics.reload()
        let id = try h.id("Title 14")
        _ = try h.store().addReading(toBook: id, on: noon(2026, 3, 1), basis: .byHand)
        let session = try await open(h)
        #expect(session.content.stamp == "13 READ")
    }

    @Test func aFailedReadShowsANoticeAndOpensNothing() async throws {
        let h = try await library(reading: 12)
        h.model.statistics.reader = { throw CocoaError(.fileReadUnknown) }
        await h.model.beginLibraryCard()
        #expect(h.model.libraryCard == nil)
        #expect(h.model.alert == "VoxCarrel could not read the library for the card. Try again in a moment.")
    }

    @Test func theCoversAreReadyOnceLoaded() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        #expect(session.coversReady)
        let chosen = try #require(session.candidates.map(\.id).first { !session.content.coverBookIds.contains($0) })
        session.swapCover(at: 0, to: chosen)
        #expect(!session.coversReady)
        await session.loadCovers()
        #expect(session.coversReady)
    }

    @Test func theShareFileGoesWhenTheSheetCloses() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        let url = try #require(session.shareFile(named: session.suggestedFileName))
        #expect(FileManager.default.fileExists(atPath: url.path))
        session.close()
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test func swappingACover() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        let chosen = try #require(session.candidates.map(\.id).first { !session.content.coverBookIds.contains($0) })
        session.swapCover(at: 2, to: chosen)
        #expect(session.content.coverBookIds[2] == chosen)
        #expect(session.content.coverBookIds.count == 5)
    }

    @Test func swappingForABookAlreadyOnTheCardChangesPlaces() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        let before = session.content.coverBookIds
        session.swapCover(at: 0, to: before[3])
        #expect(session.content.coverBookIds[0] == before[3])
        #expect(session.content.coverBookIds[3] == before[0])
    }

    @Test func changingTheCardStartsTheCoversOver() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        let chosen = try #require(session.candidates.last?.id)
        session.swapCover(at: 0, to: chosen)
        session.set("HOURS", shown: false)
        session.kind = .library
        #expect(session.choices.covers == nil)
        #expect(session.choices.hidden == ["HOURS"])
        #expect(session.content.kind == .library)
    }

    @Test func shuffleGivesOtherCoversOnTheLibraryCardOnly() async throws {
        let h = try await library(reading: 3)
        let session = try await open(h)
        #expect(session.kind == .library)
        let seen = (0..<6).map { _ -> [Int64] in
            session.shuffle()
            return session.content.coverBookIds
        }
        #expect(Set(seen).count > 1)
        session.kind = .year(2026)
        let year = session.content.coverBookIds
        session.shuffle()
        #expect(session.content.coverBookIds == year)
    }

    @Test func hidingHoursRedrawsTheContent() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        #expect(session.content.box.contains { $0.label == "HOURS" })
        session.set("HOURS", shown: false)
        #expect(!session.content.box.contains { $0.label == "HOURS" })
        #expect(session.content.box.contains { $0.label == "BOOKS" })
        session.set("HOURS", shown: true)
        #expect(session.content.box.contains { $0.label == "HOURS" })
        session.set(LibraryCardContent.titlesKey, shown: false)
        #expect(session.content.rows.isEmpty)
        #expect(!session.shows(LibraryCardContent.titlesKey))
    }

    @Test func theSuggestedNames() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        #expect(session.suggestedFileName == "VoxCarrel Library Card 2026.png")
        session.kind = .library
        #expect(session.suggestedFileName == "VoxCarrel Library Card.png")
    }

    @Test func itIsOneSheetAndClosesItself() async throws {
        let h = try await library(reading: 12)
        let session = try await open(h)
        #expect(!h.model.canMakeLibraryCard)
        if case .libraryCard = h.model.windowSheet(progressDue: false) {} else { Issue.record("not the sheet") }
        session.close()
        #expect(h.model.libraryCard == nil)
        #expect(h.model.canMakeLibraryCard)
    }

    // MARK: The picture

    /// A card with every part: nine rows, four box lines, twelve bars, a stamp.
    private func fullYear(
        rows: [LibraryCardContent.Row]? = nil, stamp: String? = "42 READ", box: Bool = true, covers: Int = 5,
        more: String? = "and 37 more"
    ) -> LibraryCardContent {
        let months = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
        let values = [4, 2, 5, 6, 2, 1, 7, 9, 3, 2, 5, 3]
        return LibraryCardContent(
            kind: .year(2026), title: "LIBRARY CARD · 2026", coverBookIds: Array(1...5).prefix(covers).map(Int64.init),
            rows: rows ?? (1...9).map {
                .init(left: "\(10 + $0) JAN", middle: "The Thirty-Nine Steps \($0)", right: "Buchan", stars: $0 % 6)
            },
            more: more,
            box: box
                ? [
                    .init(label: "BOOKS", value: "42"), .init(label: "HOURS", value: "318"),
                    .init(label: "PAGES", value: "6,100"), .init(label: "FIVE STARS", value: "14"),
                ] : [],
            bars: zip(months, values).map { .init(label: $0, value: $1) }, stamp: stamp)
    }

    private var fixedLibrary: LibraryCardContent {
        LibraryCardContent(
            kind: .library, title: "LIBRARY CARD · MY LIBRARY", coverBookIds: [1, 2, 3, 4, 5],
            rows: [
                .init(left: "AUDIOBOOKS", middle: "520", right: "", stars: 0),
                .init(left: "EBOOKS", middle: "380", right: "", stars: 0),
                .init(left: "COMICS", middle: "43", right: "", stars: 0),
                .init(left: "MOST HELD", middle: "John Buchan, 14 books", right: "", stars: 0),
                .init(left: "LONGEST", middle: "The Woman in White, 25 h", right: "", stars: 0),
            ],
            more: nil,
            box: [
                .init(label: "BOOKS", value: "943"), .init(label: "SERIES", value: "61"),
                .init(label: "AUTHORS", value: "412"), .init(label: "HOURS", value: "7,400"),
                .init(label: "UNREAD", value: "808"),
            ],
            bars: [("MYS", 90), ("HIS", 70), ("SF", 55), ("BIO", 40), ("FAN", 30), ("OTH", 18)]
                .map { .init(label: $0, value: $1) },
            stamp: "EST. 2026")
    }

    /// Made covers of fixed titles, so that the pictures have something on them.
    private var fixedCovers: [Int64: LibraryCardPicture.Cover] {
        let titles = [
            "The Elusive Pimpernel", "The Scarlet Pimpernel", "The Mind of Mr. J. G. Reeder", "The Moonstone",
            "The Innocence of Father Brown",
        ]
        let authors = ["Baroness Orczy", "Baroness Orczy", "Edgar Wallace", "Wilkie Collins", "G. K. Chesterton"]
        return Dictionary(
            uniqueKeysWithValues: zip(1...5, zip(titles, authors)).map {
                (Int64($0), LibraryCardPicture.Cover(image: nil, title: $1.0, authors: [$1.1]))
            })
    }

    private func bitmap(_ data: Data) throws -> NSBitmapImageRep {
        try #require(NSBitmapImageRep(data: data))
    }

    @Test func thePictureIsSixteenHundredByNineHundred() throws {
        let png = try #require(LibraryCardPicture.png(fullYear(), covers: fixedCovers))
        let rep = try bitmap(png)
        #expect(rep.pixelsWide == 1600)
        #expect(rep.pixelsHigh == 900)
    }

    @Test func thePictureIsTheSameInDarkAppearance() throws {
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        var inLight: Data?, inDark: Data?
        light.performAsCurrentDrawingAppearance { inLight = LibraryCardPicture.png(fullYear(), covers: fixedCovers) }
        dark.performAsCurrentDrawingAppearance { inDark = LibraryCardPicture.png(fullYear(), covers: fixedCovers) }
        #expect(inLight != nil)
        #expect(inLight == inDark)
    }

    @Test func aBookWithNoCoverGetsADrawnOne() throws {
        let png = try #require(LibraryCardPicture.png(fullYear(), covers: [:]))
        let rep = try bitmap(png)
        // Inside the first cover's frame, in pixels.
        let pixel = try #require(rep.colorAt(x: 160, y: 270)?.usingColorSpace(.sRGB))
        let paper = (r: 243.0 / 255, g: 234.0 / 255, b: 215.0 / 255)
        let apart = abs(pixel.redComponent - paper.r) + abs(pixel.greenComponent - paper.g) + abs(pixel.blueComponent - paper.b)
        #expect(apart > 0.3)
    }

    @Test func eachCardRendersToAPictureThatIsNotBlank() throws {
        let folder = ProcessInfo.processInfo.environment["VOXCARREL_CARD_OUT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, card) in [("year-card.png", fullYear()), ("library-card.png", fixedLibrary)] {
            let png = try #require(LibraryCardPicture.png(card, covers: fixedCovers))
            let url = folder.appendingPathComponent(name)
            try png.write(to: url)
            let rep = try bitmap(try Data(contentsOf: url))
            #expect(rep.pixelsWide == 1600 && rep.pixelsHigh == 900)
            var colours: Set<String> = []
            for y in stride(from: 0, to: 900, by: 15) {
                for x in stride(from: 0, to: 1600, by: 15) {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                        colours.insert("\(Int(c.redComponent * 31)),\(Int(c.greenComponent * 31)),\(Int(c.blueComponent * 31))")
                    }
                }
            }
            #expect(colours.count > 8)
        }
    }

    /// The darkest brightness found in a pixel area, in pixels.
    private func darkest(_ rep: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> CGFloat {
        var least: CGFloat = 1
        for py in y { for px in x {
            if let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) {
                least = min(least, (c.redComponent + c.greenComponent + c.blueComponent) / 3)
            }
        } }
        return least
    }

    @Test func aTitleTooLongForItsRowIsCutAndStaysOffTheBox() throws {
        let long = String(repeating: "A very long title indeed ", count: 8)
        let rows = (1...9).map {
            LibraryCardContent.Row(left: "0\($0) FEB", middle: long, right: "Buchan", stars: 5)
        }
        let rep = try bitmap(try #require(LibraryCardPicture.png(fullYear(rows: rows), covers: fixedCovers)))
        // The strip between the list and the box, on the rows' height, holds no ink.
        #expect(darkest(rep, x: 1075..<1105, y: 400..<800) > 0.7)
        // And the row is still written: there is ink in the stars' column of the first row.
        #expect(darkest(rep, x: 100..<1000, y: 420..<450) < 0.5)
    }

    @Test func japaneseAndHebrewTitlesStayInTheirColumn() throws {
        for title in [
            String(repeating: "吾輩は猫である名前はまだ無い", count: 6),
            String(repeating: "ספר על ספרים ועל הכל ", count: 6),
        ] {
            let rows = (1...3).map { LibraryCardContent.Row(left: "0\($0) FEB", middle: title, right: "Buchan", stars: 5) }
            let rep = try bitmap(try #require(LibraryCardPicture.png(fullYear(rows: rows), covers: fixedCovers)))
            #expect(darkest(rep, x: 1075..<1105, y: 400..<560) > 0.7)
            #expect(darkest(rep, x: 200..<500, y: 420..<450) < 0.5)
        }
    }

    @Test func aLongAuthorIsCut() throws {
        let rows = [LibraryCardContent.Row(left: "12 JAN", middle: "Kim", right: String(repeating: "Kipling-Smythe ", count: 8), stars: 0)]
        let rep = try bitmap(try #require(LibraryCardPicture.png(fullYear(rows: rows, more: nil), covers: fixedCovers)))
        #expect(darkest(rep, x: 520..<1100, y: 415..<450) > 0.7)
        #expect(darkest(rep, x: 280..<480, y: 415..<450) < 0.7)
    }

    @Test func aLineBreakInATitleIsDrawnAsASpace() throws {
        func card(_ title: String) -> LibraryCardContent {
            fullYear(rows: [.init(left: "12 JAN", middle: title, right: "Kipling", stars: 0)], more: nil)
        }
        let broken = try #require(LibraryCardPicture.png(card("Kim\nand\tKim"), covers: fixedCovers))
        let spaced = try #require(LibraryCardPicture.png(card("Kim and Kim"), covers: fixedCovers))
        #expect(broken == spaced)
    }

    @Test func partsThatAreNotThereAreNotDrawn() throws {
        func rep(_ card: LibraryCardContent) throws -> NSBitmapImageRep {
            try bitmap(try #require(LibraryCardPicture.png(card, covers: fixedCovers)))
        }
        // No stamp: the corner is bare paper.
        #expect(darkest(try rep(fullYear(stamp: nil)), x: 1300..<1540, y: 760..<880) > 0.7)
        #expect(darkest(try rep(fullYear()), x: 1300..<1540, y: 760..<880) < 0.8)
        // No box (and no chart under it): where it stood is bare.
        var noBox = fullYear(box: false)
        noBox.bars = []
        #expect(darkest(try rep(noBox), x: 1112..<1560, y: 142..<400) > 0.7)
        #expect(darkest(try rep(fullYear()), x: 1112..<1560, y: 142..<400) < 0.5)
        // With no box the chart rises into its place.
        #expect(darkest(try rep(fullYear(box: false)), x: 1112..<1560, y: 142..<260) < 0.5)
        // Fewer covers laid from the left, with no empty frames after them.
        let two = try rep(fullYear(covers: 2))
        #expect(darkest(two, x: 450..<850, y: 160..<360) > 0.7)
        // No covers, no rows, no more, nothing at all but the frame of the card.
        let bare = LibraryCardContent(
            kind: .library, title: "LIBRARY CARD · MY LIBRARY", coverBookIds: [], rows: [], more: nil, box: [], bars: [],
            stamp: nil)
        #expect(LibraryCardPicture.png(bare, covers: [:]) != nil)
    }

    @Test func noStarsAreDrawnForAnUnratedRow() throws {
        func card(_ stars: Int) -> LibraryCardContent {
            fullYear(rows: [.init(left: "12 JAN", middle: "Kim", right: "Kipling", stars: stars)], more: nil)
        }
        let unrated = try #require(LibraryCardPicture.png(card(0), covers: fixedCovers))
        let rated = try #require(LibraryCardPicture.png(card(5), covers: fixedCovers))
        #expect(unrated != rated)
        let rep = try bitmap(unrated)
        // Where the stars would stand, on the first row.
        #expect(darkest(rep, x: 640..<760, y: 415..<445) > 0.7)
    }

    @Test func aThinYearCardShownSaysSoInItsOwnWords() {
        #expect(LibraryCardText.thinYearShown(2026, books: 1) == "Only 1 book has a date in 2026. The library card may make a fuller picture.")
        #expect(LibraryCardText.thinYearShown(2026, books: 4) == "Only 4 books have a date in 2026. The library card may make a fuller picture.")
    }
}
