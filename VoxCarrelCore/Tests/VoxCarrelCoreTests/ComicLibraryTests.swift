import Foundation
import Testing
@testable import VoxCarrelCore

/// Comics in a library: a kind of their own, filed by series in folders they share.
@Suite struct ComicLibraryTests {
    typealias F = LibraryFixture

    // MARK: Helpers

    /// A comic in the fixture's inbox, with a details file inside when given.
    static func comic(_ f: F, _ name: String, info: String? = nil) throws -> URL {
        let url = f.inbox.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var entries: [(String, Data)] = [("001.jpg", try ComicTests.picture()), ("002.jpg", try ComicTests.picture(grey: 0.8))]
        if let info { entries.append(("ComicInfo.xml", Data(info.utf8))) }
        // Each file differs, so that none is taken for another.
        entries.append(("name.txt", Data(name.utf8)))
        try ComicTests.zip(entries, at: url)
        return url
    }

    static func issue(_ series: String, _ number: String?, title: String? = nil) -> BookMetadata {
        var metadata = BookMetadata(title: title ?? ComicDetails.title(series: series, number: number))
        metadata.series = series
        metadata.seriesNumber = number
        return metadata
    }

    /// The files in the library, without the folders they are in.
    static func files(_ f: F) -> [String] {
        f.libraryTree().filter { !($0 as NSString).pathExtension.isEmpty }
    }

    func book(_ f: F, _ id: Int64) throws -> Book { try #require(try f.store.book(id: id)) }
    func paths(_ f: F, _ id: Int64) throws -> [String] { try f.store.files(bookId: id).map(\.path) }

    // MARK: What a comic is

    // CL1
    @Test func aBookIsAComicByItsFiles() {
        #expect(BookKind(files: [(.ebook, .cbz)]) == .comic)
        #expect(BookKind(files: [(.ebook, .cbr), (.ebook, .cb7), (.extra, .pdf)]) == .comic)
        #expect(BookKind(files: [(.ebook, .cbz), (.ebook, .epub)]) == .ebook)
        #expect(BookKind(files: [(.ebook, .cbz), (.audio, .m4b)]) == .audiobook)
        #expect(BookKind(files: [(.ebook, .epub)]) == .ebook)
        #expect(BookKind(files: [(.extra, .cbz)]) == .ebook)
        #expect(BookKind(files: []) == .ebook)
        #expect(FileFormat.cbz.isKeptAsItIs && FileFormat.cbz.isComic && FileFormat.cbz.defaultRole == .ebook)
        #expect(!FileFormat.epub.isComic)
    }

    // CL2
    @Test func aComicsDetailsComeFromItselfAndThenItsName() {
        #expect(ComicDetails.seriesName("Saga", volume: 2012) == "Saga (2012)")
        #expect(ComicDetails.seriesName("Saga (2012)", volume: 2012) == "Saga (2012)")
        #expect(ComicDetails.seriesName("Akira", volume: 2) == "Akira v2")
        #expect(ComicDetails.seriesName("Akira", volume: 1) == "Akira")
        #expect(ComicDetails.seriesName("Akira", volume: nil) == "Akira")

        let read = ComicDetails.metadata(from: ComicInfo(xml: Data(ComicTests.info.utf8))!)
        #expect(read.series == "Saga (2012)" && read.seriesNumber == "3" && read.title == "The Will")
        #expect(read.authors == ["Brian K. Vaughan", "Someone Else"] && read.year == 2012)

        let named = ComicDetails.metadata(fileName: "Saga 003 (2013).cbz", folderName: "Anything")
        #expect(named.series == "Saga" && named.seriesNumber == "3" && named.title == "Saga #3" && named.year == 2013)
        // A file named by its number alone is an issue of what its folder is named for.
        let numbered = ComicDetails.metadata(fileName: "003.cbz", folderName: "Saga (2012)")
        #expect(numbered.series == "Saga (2012)" && numbered.seriesNumber == "3" && numbered.title == "Saga #3")
        #expect(ComicDetails.metadata(fileName: "012.cbz", folderName: "2000 AD").series == "2000 AD")
        #expect(ComicDetails.metadata(fileName: "003.cbz", folderName: nil).title == "003")
        // A volume with no issue is a collected volume, as manga is.
        let volume = ComicDetails.metadata(fileName: "Akira v02 (2010) (Digital).cbz", folderName: nil)
        #expect(volume.series == "Akira" && volume.seriesNumber == "v2" && volume.title == "Akira Vol. 2")
        #expect(PathBuilder.comicFileStem(metadata: volume) == "Akira v02")
        // And so is what the file itself calls a trade paperback: its number is a volume's.
        let collected = ComicDetails.metadata(from: ComicInfo(xml: Data("""
            <ComicInfo><Series>Green Lantern Corps</Series><Number>2</Number><Volume>2025</Volume>
            <Title>Lanterns United</Title><Format>TPB</Format></ComicInfo>
            """.utf8))!)
        #expect(collected.series == "Green Lantern Corps (2025)" && collected.seriesNumber == "v2")
        #expect(collected.title == "Lanterns United")
        #expect(PathBuilder.comicFileStem(metadata: collected) == "Green Lantern Corps (2025) v02")
        let untitled = ComicDetails.metadata(from: ComicInfo(xml: Data(
            "<ComicInfo><Series>Cyberarchy</Series><Number>1</Number><Format>Trade Paperback</Format></ComicInfo>".utf8))!)
        #expect(untitled.title == "Cyberarchy Vol. 1" && untitled.seriesNumber == "v1")
        for (format, collects) in [("TPB", true), ("HC", true), ("Graphic Novel", true), ("Omnibus", true),
                                   ("Series", false), ("Single Issue", false), ("One-Shot", false), ("Annual", false)] {
            var info = ComicInfo()
            info.format = format
            #expect(info.isCollected == collects, "\(format)")
        }
        // A writer is taken from a name only where it stands before the series the file names.
        #expect(ComicDetails.writer(
            inFileName: "Morgan Hampton - Green Lantern Corps Vol. 2 - Lanterns United (2026).cbz",
            series: "Green Lantern Corps (2025)") == "Morgan Hampton")
        #expect(ComicDetails.writer(
            inFileName: "Absolute Cassandra Cain - The Shadow's Hand 001 (2026).cbz",
            series: "Absolute Cassandra Cain - The Shadow's Hand") == nil)
        #expect(ComicDetails.writer(inFileName: "Green Lantern Corps 002.cbz", series: "Green Lantern Corps") == nil)
        // A name that says no number is of no series.
        let single = ComicDetails.metadata(fileName: "Watchmen.cbz", folderName: "Comics")
        #expect(single.series == nil && single.title == "Watchmen")
    }

    // CL3
    @Test func comicsAreNamedAndPlacedBySeries() {
        #expect(PathBuilder.comicFolder(metadata: Self.issue("Saga (2012)", "3")) == "Comics/Saga (2012)")
        #expect(PathBuilder.comicFileStem(metadata: Self.issue("Saga (2012)", "3")) == "Saga (2012) #003")
        #expect(PathBuilder.comicFileStem(metadata: Self.issue("Saga", "10.5")) == "Saga #010.5")
        #expect(PathBuilder.comicFileStem(metadata: Self.issue("Akira v2", nil)) == "Akira v2")
        #expect(PathBuilder.comicFileStem(metadata: Self.issue("Akira", "v12")) == "Akira v12")
        #expect(PathBuilder.comicFolder(metadata: BookMetadata(title: "Watchmen")) == "Comics/One-Shots")
        #expect(PathBuilder.comicFileStem(metadata: BookMetadata(title: "Watchmen")) == "Watchmen")
        #expect(PathBuilder.comicFolder(metadata: BookMetadata(title: " ")) == nil)
        #expect(PathBuilder.comicFolder(metadata: Self.issue("a/b: c", "1")) == "Comics/a-b- c")
        // The names in the folder that are other books' are not given again.
        let files = [CandidateFile(url: URL(fileURLWithPath: "/x/a.cbz"), role: .ebook)]
        #expect(PathBuilder.fileNames(title: "Saga #003", files: files, taken: ["saga #003.CBZ"]) == ["Saga #003 2.cbz"])
    }

    // MARK: Filing

    // CL4
    @Test func theIssuesOfASeriesAreFiledInOneFolder() throws {
        let f = try F()
        let third = try f.importNew([try Self.comic(f, "a.cbz")], Self.issue("Saga (2012)", "3"))
        let fourth = try f.importNew([try Self.comic(f, "b.cbz")], Self.issue("Saga (2012)", "4"))
        let single = try f.importNew([try Self.comic(f, "c.cbz")], BookMetadata(title: "Watchmen"))
        #expect(try book(f, third).folderPath == "Comics/Saga (2012)")
        #expect(try book(f, fourth).folderPath == "Comics/Saga (2012)")
        #expect(try book(f, single).folderPath == "Comics/One-Shots")
        #expect(Self.files(f) == [
            "Comics/One-Shots/Watchmen.cbz",
            "Comics/Saga (2012)/Saga (2012) #003.cbz",
            "Comics/Saga (2012)/Saga (2012) #004.cbz",
        ])
        #expect(try f.store.comicBookIds() == [third, fourth, single])
        #expect(try !book(f, third).needsAttention && !book(f, fourth).needsAttention)
        // The first page is the cover, and nothing is written beside the comics.
        #expect(f.service.covers.url(for: third) != nil)
        #expect(f.service.refreshDetailsFiles() == 0)
        #expect(Self.files(f).count == 3)
    }

    // CL5
    @Test func aWholeSeriesComesInAtOnce() throws {
        let f = try F()
        let items = try (1...40).map { number in
            ImportItem(
                candidate: f.candidate([try Self.comic(f, "in/\(number).cbz")], Self.issue("Saga", String(number))),
                cover: .keep)
        }
        let result = try f.service.importItems(items, options: ImportOptions(mode: .move))
        #expect(result.outcomes.allSatisfy { if case .imported = $0 { true } else { false } })
        #expect(Self.files(f).count == 40)
        #expect(Self.files(f).allSatisfy { $0.hasPrefix("Comics/Saga/Saga #0") })
        #expect(Set(try f.store.books().map(\.folderPath)) == ["Comics/Saga"])
    }

    // CL6
    @Test func twoComicsOfOneNumberBothKeepTheirFiles() throws {
        let f = try F()
        let first = try f.importNew([try Self.comic(f, "a.cbz")], Self.issue("Saga", "3"))
        let second = try f.importNew([try Self.comic(f, "b.cbz")], Self.issue("Saga", "3", title: "A Variant"))
        #expect(try paths(f, first) == ["Comics/Saga/Saga #003.cbz"])
        #expect(try paths(f, second) == ["Comics/Saga/Saga #003 2.cbz"])
        // Saving either again moves nothing.
        _ = try f.service.save([BookEdit(book: try book(f, second))])
        _ = try f.service.save([BookEdit(book: try book(f, first))])
        #expect(Self.files(f) == ["Comics/Saga/Saga #003 2.cbz", "Comics/Saga/Saga #003.cbz"])
    }

    // CL7
    @Test func aBookAndAComicNeverShareAFolder() throws {
        let f = try F()
        // A book whose folder is where a comic's series would be.
        var metadata = F.meta("Saga", "Comics")
        let ebook = try f.importNew([try f.makeEPUB("saga.epub")], metadata)
        #expect(try book(f, ebook).folderPath == "Comics/Saga")
        let outcome = try f.service.importItems(
            [ImportItem(candidate: f.candidate([try Self.comic(f, "a.cbz")], Self.issue("Saga", "1")), cover: .keep)],
            options: ImportOptions(mode: .move))
        #expect(isFailed(try #require(outcome.outcomes.first)) == LibraryService.newBookFolderTakenReason)

        // And a book that would be filed where comics are.
        let comic = try f.importNew([try Self.comic(f, "b.cbz")], Self.issue("Akira", "1"))
        #expect(try book(f, comic).folderPath == "Comics/Akira")
        metadata = F.meta("Akira", "Comics")
        let refused = try f.service.importItems(
            [ImportItem(candidate: f.candidate([try f.makeEPUB("akira.epub")], metadata), cover: .keep)],
            options: ImportOptions(mode: .move))
        #expect(isFailed(try #require(refused.outcomes.first)) == LibraryService.newBookFolderTakenReason)
        #expect(f.service.isFolderOfAnotherBook("Comics/Akira", than: nil, kind: .ebook))
        #expect(!f.service.isFolderOfAnotherBook("Comics/Akira", than: nil, kind: .comic))
        #expect(f.service.isFolderOfAnotherBook("Comics/Saga", than: nil, kind: .comic))
        // A comic is never offered as the book another is to be made one with.
        #expect(try f.service.bookUsingFolder(of: comic) == nil)
    }

    // CL8
    @Test func changingAnIssuesSeriesMovesThatIssueAlone() throws {
        let f = try F()
        let third = try f.importNew([try Self.comic(f, "a.cbz")], Self.issue("Saga", "3"))
        let fourth = try f.importNew([try Self.comic(f, "b.cbz")], Self.issue("Saga", "4"))
        var edit = BookEdit(book: try book(f, fourth))
        edit.metadata.series = "Saga (2012)"
        edit.metadata.seriesNumber = "12"
        _ = try f.service.save([edit])
        #expect(Self.files(f) == ["Comics/Saga (2012)/Saga (2012) #012.cbz", "Comics/Saga/Saga #003.cbz"])
        #expect(try book(f, third).folderPath == "Comics/Saga")
        #expect(try book(f, fourth).folderPath == "Comics/Saga (2012)")
        #expect(try !book(f, fourth).needsAttention)
        // And back, into the folder the other issue has.
        #expect(try f.service.undoLast().isEmpty == false)
        #expect(Self.files(f) == ["Comics/Saga/Saga #003.cbz", "Comics/Saga/Saga #004.cbz"])
        #expect(try book(f, fourth).folderPath == "Comics/Saga")
    }

    // CL9
    @Test func removingAnIssueLeavesTheOthersAndTheirFolder() throws {
        let f = try F()
        let service = LibraryService(store: f.store, trashItem: { try FileManager.default.removeItem(at: $0) })
        let third = try f.importNew([try Self.comic(f, "a.cbz")], Self.issue("Saga", "3"))
        let fourth = try f.importNew([try Self.comic(f, "b.cbz")], Self.issue("Saga", "4"))
        try service.removeBook(id: third, moveFilesToTrash: true)
        #expect(Self.files(f) == ["Comics/Saga/Saga #004.cbz"])
        #expect(try book(f, fourth).folderPath == "Comics/Saga")
        // The last one takes the folders with it.
        try service.removeBook(id: fourth, moveFilesToTrash: true)
        #expect(f.libraryTree().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.lib("Comics").path))
    }

    // CL10
    @Test func aChangeOfLayoutMovesTheBooksAndNoComic() throws {
        let f = try F()
        let third = try f.importNew([try Self.comic(f, "a.cbz")], Self.issue("Saga", "3"))
        let fourth = try f.importNew([try Self.comic(f, "b.cbz")], Self.issue("Saga", "4"))
        let alone = try f.importNew([try Self.comic(f, "c.cbz")], Self.issue("Akira", "1"))
        let ebook = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let before = Self.files(f).filter { $0.hasPrefix("Comics/") }

        let plan = try f.service.applyLayoutChange(to: try FolderPattern("{Kind}/{Author}/{Title}"))
        #expect(plan.moves.count == 1)
        #expect(plan.staying.isEmpty)
        #expect(plan.unchangedCount == 3)
        #expect(try book(f, ebook).folderPath == "Ebooks/Frank Herbert/Dune")
        #expect(Self.files(f).filter { $0.hasPrefix("Comics/") } == before)
        for id in [third, fourth, alone] { #expect(try !book(f, id).needsAttention) }

        _ = try f.service.undoLast()
        #expect(try book(f, ebook).folderPath == "Frank Herbert/Dune")
        #expect(Self.files(f).filter { $0.hasPrefix("Comics/") } == before)
    }

    // MARK: Coming in

    // CL11
    @Test func theScannerMakesEachComicABookOfItsOwn() throws {
        let f = try F()
        let folder = f.inbox.appendingPathComponent("Saga (2012)")
        _ = try Self.comic(f, "Saga (2012)/001.cbz")
        _ = try Self.comic(f, "Saga (2012)/002.cbz")
        _ = try Self.comic(f, "Saga (2012)/Tagged.cbz", info: ComicTests.info)
        // A book of the same name beside them is a book, and no part of a comic.
        _ = try f.makeEPUB("Saga (2012)/001.epub")
        _ = try f.makePDF("Saga (2012)/notes.pdf")
        try Data("<package/>".utf8).write(to: folder.appendingPathComponent("metadata.opf"))
        try ComicTests.picture().write(to: folder.appendingPathComponent("cover.jpg"))

        let result = BookScanner(reader: FileMetadataIO()).scan([folder])
        let comics = result.candidates.filter { BookKind(of: $0.files) == .comic }
        #expect(comics.count == 3)
        #expect(comics.allSatisfy { $0.files.count == 1 && $0.coverBeside == nil && $0.sourceFolder == nil })
        let byNumber = Dictionary(uniqueKeysWithValues: comics.map { ($0.metadata.seriesNumber ?? "", $0.metadata) })
        #expect(byNumber["1"]?.series == "Saga (2012)" && byNumber["1"]?.title == "Saga #1")
        #expect(byNumber["2"]?.series == "Saga (2012)")
        #expect(byNumber["3"]?.title == "The Will" && byNumber["3"]?.authors.first == "Brian K. Vaughan")
        // The other files make books of their own, with no comic among their files.
        let others = result.candidates.filter { BookKind(of: $0.files) != .comic }
        #expect(others.flatMap(\.files).allSatisfy { FileFormat(url: $0.url)?.isComic == false })
        #expect(result.skipped.allSatisfy { !["cbz", "cbr", "cb7"].contains($0.pathExtension) })
    }

    // CL12
    @Test func anOlderCatalogueKnowsNothingOfComicsAndLosesNothing() throws {
        let f = try F()
        let ebook = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        #expect(try f.store.comicBookIds().isEmpty)
        // No change is made to the catalogue for comics: the last one is still the last.
        #expect(LibraryStore.migrator.migrations.last == "v27")
        #expect(try book(f, ebook).folderPath == "Frank Herbert/Dune")
    }
    // CL13: for trying real comics by hand. Does nothing unless VOXCARREL_COMIC_SAMPLES
    // names a folder of them (or several, with colons between); they are copied into a library made for the test, and
    // what became of each is printed. The folder itself is only read.
    @Test func realComicsAreTakenIn() throws {
        guard let path = ProcessInfo.processInfo.environment["VOXCARREL_COMIC_SAMPLES"] else { return }
        let f = try F()
        // Several folders are given with a colon between them.
        let scan = BookScanner(reader: FileMetadataIO()).scan(path.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
        let started = Date()
        let result = try f.service.importItems(
            scan.candidates.map { ImportItem(candidate: $0, cover: .keep) }, options: ImportOptions(mode: .copy))
        print("SAMPLES took \(String(format: "%.2f", Date().timeIntervalSince(started))) s; skipped \(scan.skipped.count)")
        for (candidate, outcome) in zip(scan.candidates, result.outcomes) {
            guard case .imported(let id, let problems) = outcome, let book = try f.store.book(id: id) else {
                print("SAMPLES not imported: \(candidate.files[0].url.lastPathComponent): \(outcome)")
                continue
            }
            let file = try f.store.files(bookId: id).map(\.path).joined(separator: ", ")
            print("SAMPLES \(candidate.files[0].url.lastPathComponent)")
            print("SAMPLES   file: \(file)")
            print("SAMPLES   title: \(book.title) | series: \(book.series ?? "-") | number: \(book.seriesNumber ?? "-") | authors: \(book.authors) | year: \(book.year.map(String.init) ?? "-") | publisher: \(book.publisher ?? "-") | cover: \(f.service.covers.url(for: id) != nil) | flagged: \(book.needsAttention) | problems: \(problems.count) | guessed from name: \(candidate.guessNotes.contains(.fromFileName))")
        }
        #expect(result.outcomes.allSatisfy { if case .imported = $0 { true } else { false } })
    }
}
