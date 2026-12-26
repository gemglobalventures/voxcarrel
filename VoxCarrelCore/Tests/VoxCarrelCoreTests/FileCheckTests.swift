import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures
import ZIPFoundation

/// Check Files: what reading a library's files through finds, and how it is kept.
@Suite struct FileCheckTests {
    typealias F = LibraryFixture
    typealias M = MediaFixtures

    func place(_ f: F, _ bookId: Int64) throws -> URL {
        let file = try f.store.files(bookId: bookId).first
        return f.store.url(for: try #require(file))
    }

    func faults(_ url: URL) -> [FileFault] { EpubCheck.findings(for: url).map(\.fault) }

    /// An EPUB 3 as the fixture makes it, with one of its files swapped or left out.
    func epub(_ dir: URL, opf: String = M.opf3, nav: String? = M.nav, chapter: Data = Data(M.chapter.utf8),
              cover: Bool = true, extra: [(path: String, data: Data)] = []) throws -> URL {
        let url = dir.appendingPathComponent("\(UUID().uuidString).epub")
        var files: [(path: String, data: Data)] = [("OEBPS/content.opf", Data(opf.utf8)), ("OEBPS/ch1.xhtml", chapter)]
        if let nav { files.append(("OEBPS/nav.xhtml", Data(nav.utf8))) }
        if cover { files.append(("OEBPS/images/cover art.jpg", M.makeImage(.jpeg))) }
        try M.makeEPUB(at: url, files: files + extra)
        return url
    }

    // MARK: EPUB

    // FC1
    @Test func FC1_aSoundEPUBHasNothingFound() throws {
        let dir = try makeTempDir()
        #expect(EpubCheck.findings(for: try M.makeEPUB3(in: dir)) == [])
        #expect(EpubCheck.findings(for: try M.makeEPUB2(in: dir)) == [])
    }

    // FC2
    @Test func FC2_whatIsNotAnArchiveOrIsDamagedIsSaidAndNothingElse() throws {
        let dir = try makeTempDir()
        let notOne = dir.appendingPathComponent("not.epub")
        try Data("this is not a zip".utf8).write(to: notOne)
        #expect(faults(notOne) == [.damaged])

        // A byte of a packed page changed: its check sum no longer holds.
        let url = try M.makeEPUB3(in: dir)
        var bytes = try Data(contentsOf: url)
        let mark = try #require(bytes.range(of: Data("OEBPS/ch1.xhtml".utf8)))
        bytes[mark.upperBound + 4] ^= 0xFF
        try bytes.write(to: url)
        let found = EpubCheck.findings(for: url)
        #expect(found.map(\.fault) == [.damaged])
    }

    // FC3
    @Test func FC3_filesMissingFromTheBookOrFromItsListAreNamed() throws {
        let dir = try makeTempDir()
        let noCover = EpubCheck.findings(for: try epub(dir, cover: false))
        #expect(noCover.contains { $0.fault == .missingFiles && $0.detail?.contains("cover") == true })
        #expect(noCover.contains { $0.fault == .cover })

        let extra = EpubCheck.findings(for: try epub(dir, extra: [("OEBPS/left-over.xhtml", Data(M.chapter.utf8))]))
        #expect(extra == [FileFinding(.unlistedFiles, "OEBPS/left-over.xhtml")])
        // What Apple's own tools add is not counted.
        #expect(faults(try epub(dir, extra: [("iTunesMetadata.plist", Data("x".utf8))])) == [])
    }

    /// A record of the book named by a link, as Standard Ebooks does with `onix.xml`,
    /// is not on the book's list and has no need to be.
    func linking(_ href: String) -> String {
        M.opf3.replacingOccurrences(of: "</metadata>", with: #"<link href="\#(href)" rel="record" media-type="application/xml"/></metadata>"#)
    }

    // FC3b
    @Test func FC3b_aFileThePackageLinksToIsNotLeftOver() throws {
        let dir = try makeTempDir()
        let record = Data("<ONIXMessage/>".utf8)
        #expect(EpubCheck.findings(for: try epub(dir, opf: linking("onix.xml"), extra: [("OEBPS/onix.xml", record)])) == [])
        #expect(EpubCheck.findings(for: try epub(dir, opf: linking("../the%20record.xml#book"), extra: [("the record.xml", record)])) == [])
        // Linked to somewhere else, the file in the book is still one nothing names.
        #expect(EpubCheck.findings(for: try epub(dir, opf: linking("https://example.org/onix.xml"), extra: [("OEBPS/onix.xml", record)]))
            == [FileFinding(.unlistedFiles, "OEBPS/onix.xml")])
    }

    // FC3c
    @Test func FC3c_mendingDoesNotListAFileThePackageLinksTo() throws {
        let dir = try makeTempDir()
        let url = try epub(dir, opf: linking("about.html"), extra: [
            ("OEBPS/about.html", Data(M.chapter.utf8)), ("OEBPS/left-over.xhtml", Data(M.chapter.utf8)),
        ])
        #expect(EpubCheck.findings(for: url) == [FileFinding(.unlistedFiles, "OEBPS/left-over.xhtml")])
        try EpubRepair.repair(url)
        #expect(EpubCheck.findings(for: url) == [])
        let archive = try Archive(url: url, accessMode: .read)
        let package = try EpubIO.Package(archive: archive)
        let hrefs = package.manifest.childElements.compactMap { $0.attribute(forName: "href")?.stringValue }
        #expect(hrefs.contains("left-over.xhtml") && !hrefs.contains("about.html"))
    }

    // FC4
    @Test func FC4_contentsMissingEmptyOrLeadingNowhere() throws {
        let dir = try makeTempDir()
        let noNav = M.opf3.replacingOccurrences(
            of: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#, with: "")
        #expect(EpubCheck.findings(for: try epub(dir, opf: noNav, nav: nil)).contains(FileFinding(.contents, "It has no contents list.")))

        let dead = M.nav.replacingOccurrences(of: "ch1.xhtml", with: "gone.xhtml")
        let found = EpubCheck.findings(for: try epub(dir, nav: dead))
        #expect(found.contains { $0.fault == .contents && $0.detail?.contains("leads nowhere") == true })

        // The older form, not named by the reading order.
        let unnamed = M.opf2.replacingOccurrences(of: #"<spine toc="ncx">"#, with: "<spine>")
        let url = dir.appendingPathComponent("two.epub")
        try M.makeEPUB(at: url, files: [
            ("OEBPS/content.opf", Data(unnamed.utf8)), ("OEBPS/toc.ncx", Data(M.ncx.utf8)), ("OEBPS/ch1.xhtml", Data(M.chapter.utf8)),
        ])
        #expect(faults(url) == [.contents])
    }

    // FC5
    @Test func FC5_detailsEveryEPUBMustState() throws {
        let dir = try makeTempDir()
        let bare = M.opf3.replacingOccurrences(of: "<dc:language>en</dc:language>", with: "")
            .replacingOccurrences(of: #"<meta property="dcterms:modified">2020-01-01T00:00:00Z</meta>"#, with: "")
        let found = EpubCheck.findings(for: try epub(dir, opf: bare))
        #expect(found == [FileFinding(.details, "It does not state a language or the date it was last changed.")])
    }

    // FC6
    @Test func FC6_kindsDeclaredWronglyAndACoverNamedThatIsNotThere() throws {
        let dir = try makeTempDir()
        let wrongKind = M.opf3.replacingOccurrences(
            of: #"href="ch1.xhtml" media-type="application/xhtml+xml""#, with: #"href="ch1.xhtml" media-type="text/plain""#)
        #expect(faults(try epub(dir, opf: wrongKind)) == [.fileTypes])

        // The cover's two attributes in the other order is how a third of real books
        // are written, and troubles only readers long out of use: not a fault.
        let backwards = M.opf3.replacingOccurrences(
            of: #"<meta name="cover" content="cover-img"/>"#, with: #"<meta content="cover-img" name="cover"/>"#)
        #expect(faults(try epub(dir, opf: backwards)) == [])
        let nowhere = M.opf3.replacingOccurrences(of: #"content="cover-img""#, with: #"content="no-such""#)
        #expect(faults(try epub(dir, opf: nowhere)) == [.cover])
    }

    // FC7
    @Test func FC7_aPageThatDoesNotSayHowItsLettersAreKept() throws {
        let dir = try makeTempDir()
        let page = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Un</title></head><body><p>Café</p></body></html>"#
        // Letters kept the older way, and nothing said of it.
        #expect(faults(try epub(dir, chapter: try #require(page.data(using: .isoLatin1)))) == [.encoding])
        // Kept as a page that says nothing is taken to be; plain letters; and a page that says.
        #expect(faults(try epub(dir, chapter: Data(page.utf8))) == [])
        #expect(faults(try epub(dir, chapter: Data(page.replacingOccurrences(of: "é", with: "e").utf8))) == [])
        let says = #"<?xml version="1.0" encoding="iso-8859-1"?>"# + page
        #expect(faults(try epub(dir, chapter: try #require(says.data(using: .isoLatin1)))) == [])
    }

    // FC8
    @Test func FC8_packagingAndProtectedBooks() throws {
        let dir = try makeTempDir()
        #expect(faults(try epub(dir, extra: [("__MACOSX/._ch1.xhtml", Data("x".utf8))])) == [.packaging])

        // The mimetype entry not first.
        let late = dir.appendingPathComponent("late.epub")
        let archive = try Archive(url: late, accessMode: .create)
        for (path, text) in [("META-INF/container.xml", M.container), ("mimetype", "application/epub+zip"),
                             ("OEBPS/content.opf", M.opf2), ("OEBPS/toc.ncx", M.ncx), ("OEBPS/ch1.xhtml", M.chapter)] {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        #expect(faults(late) == [.packaging])

        let rights = Data("<rights/>".utf8)
        #expect(faults(try epub(dir, cover: false, extra: [("META-INF/rights.xml", rights)])) == [.protected])
        // Fonts scrambled as the standard allows are no protection.
        let fonts = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
        <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/></enc:EncryptedData></encryption>
        """
        #expect(faults(try epub(dir, extra: [("META-INF/encryption.xml", Data(fonts.utf8))])) == [])
        let locked = fonts.replacingOccurrences(of: "http://www.idpf.org/2008/embedding", with: "http://www.w3.org/2001/04/xmlenc#aes128-cbc")
        #expect(faults(try epub(dir, extra: [("META-INF/encryption.xml", Data(locked.utf8))])) == [.protected])
    }

    // MARK: Audio

    // FC9
    @Test func FC9_audioThatIsEmptyCutShortOrNotAudio() throws {
        let dir = try makeTempDir()
        let good = dir.appendingPathComponent("good.m4b")
        try M.makeAAC(at: good, seconds: 2)
        #expect(try AudioFileCheck.findings(for: good, aloneInBook: true, arrivedWith: nil) == [])

        let empty = dir.appendingPathComponent("empty.m4b")
        try Data().write(to: empty)
        #expect(try AudioFileCheck.findings(for: empty, aloneInBook: true, arrivedWith: nil) == [FileFinding(.empty)])

        let cut = dir.appendingPathComponent("cut.m4b")
        let whole = try Data(contentsOf: good)
        try whole.prefix(whole.count / 2).write(to: cut)
        #expect(try AudioFileCheck.findings(for: cut, aloneInBook: true, arrivedWith: nil) == [FileFinding(.cutShort)])

        let text = dir.appendingPathComponent("text.m4b")
        try Data(repeating: 0x41, count: 4000).write(to: text)
        #expect(try AudioFileCheck.findings(for: text, aloneInBook: true, arrivedWith: nil) == [FileFinding(.unreadable)])
    }

    // FC10
    @Test func FC10_chaptersAreMissedOnlyInALongBookInOneFile() throws {
        let dir = try makeTempDir()
        // A file this long is written with its index at the end, which is noted too.
        func found(_ url: URL, alone: Bool) throws -> [FileFinding] {
            try AudioFileCheck.findings(for: url, aloneInBook: alone, arrivedWith: nil).filter { $0.fault != .indexAtEnd }
        }
        let long = dir.appendingPathComponent("long.m4b")
        try M.makeAAC(at: long, seconds: AudioFileCheck.leastSecondsForChapters + 5)
        #expect(try found(long, alone: true) == [FileFinding(.noChapters)])
        #expect(try found(long, alone: false) == [])
        let chaptered = dir.appendingPathComponent("chaptered.m4b")
        try M.makeChapteredM4B(at: chaptered, seconds: AudioFileCheck.leastSecondsForChapters + 5, chapters: [(0, "One"), (900, "Two")])
        #expect(try found(chaptered, alone: true) == [])
    }

    // FC11
    @Test func FC11_aFileWhoseSoundHasChangedIsSaidAndOneOnlyTaggedIsNot() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("a.mp3")
        try M.makeSilentMP3(seconds: 3).write(to: url)
        let print = try #require(ContentPrint.of(url))
        try FileMetadataIO().write(BookMetadata(title: "Renamed", authors: ["Someone"]), to: url)
        #expect(try AudioFileCheck.findings(for: url, aloneInBook: true, arrivedWith: print) == [])
        try M.makeSilentMP3(seconds: 4).write(to: url)
        #expect(try AudioFileCheck.findings(for: url, aloneInBook: true, arrivedWith: print) == [FileFinding(.changed)])
    }

    // MARK: The pass over a library

    // FC3d
    @Test func FC3d_aBookOnceSaidToHoldFilesItDoesNotNameIsReadAgain() throws {
        let f = try F()
        let id = try f.importNew([try f.makeEPUB("a.epub")], F.meta("Once Faulty", "An Author"))
        let file = try #require(try f.store.files(bookId: id).first)
        let fileId = try #require(file.id)
        let known = FileChecked(fileAt: f.store.url(for: file), findings: [FileFinding(.unlistedFiles, "epub/onix.xml")])
        try f.store.setChecked([fileId: known])
        #expect(try f.service.tidyFindings()[.ebookFaults] == [id])

        let report = try f.service.checkFiles()
        #expect(report.read == 1 && report.unchanged == 0 && report.booksWithFaults == [])
        #expect(try f.service.tidyFindings()[.ebookFaults] == nil)
        #expect(try f.service.checkFiles().unchanged == 1)
    }

    // FC12
    @Test func FC12_thePassRecordsWhatItFindsAndReadsAFileOnlyOnceWhileItStaysAsItIs() throws {
        let f = try F()
        let sound = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("x", "y"))], F.meta("Sound", "An Author"))
        let faulty = try f.importNew([try f.makeEPUB("b.epub")], F.meta("Faulty", "An Author"))
        #expect(try f.service.tidyFindings()[.ebookFaults] == nil)

        // Nothing wrong yet.
        var report = try f.service.checkFiles()
        #expect(report.read == 2 && report.unchanged == 0 && report.booksWithFaults == [])
        report = try f.service.checkFiles()
        #expect(report.read == 0 && report.unchanged == 2)

        // The EPUB gains a file its list does not name; the audio is cut in half.
        let epub = try place(f, faulty)
        do {
            let archive = try Archive(url: epub, accessMode: .update)
            let data = Data("left over".utf8)
            try archive.addEntry(with: "OEBPS/left.png", type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        let audio = try place(f, sound)
        let whole = try Data(contentsOf: audio)
        try whole.prefix(whole.count / 2).write(to: audio)

        var named: [String] = []
        report = try f.service.checkFiles(progress: { _, _, name in named.append(name) })
        #expect(report.read == 2 && report.booksWithFaults == [sound, faulty].sorted())
        #expect(Set(named) == [epub.lastPathComponent, audio.lastPathComponent])
        #expect(try f.service.fileFindings(ofBook: faulty).first?.findings == [FileFinding(.unlistedFiles, "OEBPS/left.png")])
        #expect(try f.service.fileFindings(ofBook: sound).first?.findings == [FileFinding(.cutShort)])
        let tidy = try f.service.tidyFindings()
        #expect(tidy[.ebookFaults] == [faulty] && tidy[.filesWillNotOpen] == [sound])
        // Kept in the catalogue: there when the library is opened again.
        let again = try LibraryStore(libraryRoot: f.root)
        #expect(try again.files(bookId: sound).first?.checked?.findings == [FileFinding(.cutShort)])
        // A book let off a list is off it.
        try f.service.setTidyIgnored(true, check: .ebookFaults, bookIds: [faulty])
        #expect(try f.service.tidyFindings()[.ebookFaults] == nil)
    }

    // FC13
    @Test func FC13_thePassCanBeStoppedAndKeepsToTheBooksNamed() throws {
        let f = try F()
        let one = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("x", "y"))], F.meta("One", "An Author"))
        _ = try f.importNew([try f.makeM4B("b.m4b", tags: F.meta("x", "y"))], F.meta("Two", "An Author"))
        var report = try f.service.checkFiles(isCancelled: { true })
        #expect(report.stopped && report.read == 0)
        report = try f.service.checkFiles(of: [one])
        #expect(report.read == 1 && !report.stopped)
        report = try f.service.checkFiles(again: true)
        #expect(report.read == 2)
        // A file that is not there is passed over; the launch check says it is missing.
        try FileManager.default.removeItem(at: try place(f, one))
        report = try f.service.checkFiles(again: true)
        #expect(report.read == 1 && report.away == 1)
    }

    // MARK: The catalogue

    // FC14
    @Test func FC14_aCatalogueFromBeforeTheColumnIsGivenItAndLosesNothing() throws {
        let root = try makeTempDir()
        do {
            let store = try LibraryStore(libraryRoot: root)
            var book = Book(metadata: BookMetadata(title: "Kept", authors: ["An Author"]))
            book.rating = 4
            try store.insert(book, files: [BookFile(path: "An Author/Kept/Kept.m4b", format: .m4b, role: .audio, position: 0)])
            try store.dbQueue.write { db in
                try db.execute(sql: "ALTER TABLE bookFile DROP COLUMN checked; DELETE FROM grdb_migrations WHERE identifier = 'v30';")
            }
            #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) } == false)
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) })
        let book = try #require(try store.books().first)
        #expect(book.title == "Kept" && book.rating == 4)
        let bookId = try #require(book.id)
        let first = try store.files(bookId: bookId).first
        let file = try #require(first)
        let fileId = try #require(file.id)
        #expect(file.path == "An Author/Kept/Kept.m4b" && file.checked == nil)
        try store.setChecked([fileId: FileChecked(size: 10, modified: 5, findings: [FileFinding(.empty)])])
        #expect(try store.files(bookId: bookId).first?.checked?.findings == [FileFinding(.empty)])
        let names: [String] = LibraryStore.migrator.migrations
        #expect(names.contains("v30") && Set(names).count == names.count)
    }

    // FC15
    @Test func FC15_aFindingALaterVersionWroteIsLeftOutAndTheRestRead() throws {
        let json = #"{"size":10,"modified":5,"findings":[{"fault":"somethingNew"},{"fault":"empty","detail":"x"}]}"#
        let read = try JSONDecoder().decode(FileChecked.self, from: Data(json.utf8))
        #expect(read.findings == [FileFinding(.empty, "x")])
    }

    // MARK: Mending an EPUB

    /// An EPUB 3 with most of what can be mended wrong with it.
    func faulty(_ dir: URL) throws -> URL {
        let opf = M.opf3
            .replacingOccurrences(of: #"<meta property="dcterms:modified">2020-01-01T00:00:00Z</meta>"#, with: "")
            .replacingOccurrences(
                of: #"href="ch1.xhtml" media-type="application/xhtml+xml"/>"#,
                with: #"href="ch1.xhtml" media-type="text/plain"/>\#n    <item id="gone" href="gone.xhtml" media-type="application/xhtml+xml"/>"#)
            .replacingOccurrences(of: #"<itemref idref="ch1"/>"#, with: #"<itemref idref="ch1"/><itemref idref="gone"/>"#)
        return try epub(dir, opf: opf, extra: [
            ("OEBPS/images/left over.png", M.makeImage(.png)), ("__MACOSX/._ch1.xhtml", Data("x".utf8)),
        ])
    }

    // FC16
    @Test func FC16_whatCanBeMendedSafelyIsAndNothingAReaderSeesChanges() throws {
        let dir = try makeTempDir()
        let url = try faulty(dir)
        let before = EpubCheck.findings(for: url)
        #expect(Set(before.map(\.fault)) == [.packaging, .missingFiles, .unlistedFiles, .fileTypes, .details])
        #expect(EpubRepair.canMend(before))
        let read = try EpubIO.read(url)
        let held = try EpubRepair.contents(of: url).entries

        let outcome = try EpubRepair.repair(url)
        #expect(outcome.remaining == [] && Set(outcome.mended.map(\.fault)) == Set(before.map(\.fault)))
        #expect(EpubCheck.findings(for: url) == [])
        try EpubIO.validate(url)
        // Every page and picture is what it was, and so are the details and the cover.
        #expect(try EpubRepair.contents(of: url).entries == held)
        let reread = try EpubIO.read(url)
        #expect(reread.metadata == read.metadata && reread.cover == read.cover)
        // Nothing is left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".voxcarrel") } == [])
        // The picture that was not listed is, under a name that leads to it.
        let archive = try Archive(url: url, accessMode: .read)
        let package = try EpubIO.Package(archive: archive)
        let added = try #require(package.manifest.elements(forName: "item").first { $0.attribute(forName: "id")?.stringValue == "added-1" })
        #expect(added.attribute(forName: "href")?.stringValue == "images/left%20over.png")
        #expect(added.attribute(forName: "media-type")?.stringValue == "image/png")
        // A second go finds nothing to do, and leaves the file as it is.
        let bytes = try Data(contentsOf: url)
        #expect(throws: EpubRepair.Failure.nothingToMend) { try EpubRepair.repair(url) }
        #expect(try Data(contentsOf: url) == bytes)
    }

    // FC17
    @Test func FC17_whatIsTheOwnersToGiveAndWhatIsProtectedIsLeftAlone() throws {
        let dir = try makeTempDir()
        let noLanguage = try epub(dir, opf: M.opf3.replacingOccurrences(of: "<dc:language>en</dc:language>", with: ""))
        let bytes = try Data(contentsOf: noLanguage)
        #expect(!EpubRepair.canMend(EpubCheck.findings(for: noLanguage)))
        #expect(throws: EpubRepair.Failure.nothingToMend) { try EpubRepair.repair(noLanguage) }
        #expect(try Data(contentsOf: noLanguage) == bytes)

        let locked = try epub(dir, cover: false, extra: [("META-INF/rights.xml", Data("<rights/>".utf8))])
        #expect(throws: EpubRepair.Failure.leftAlone) { try EpubRepair.repair(locked) }
        let broken = dir.appendingPathComponent("not.epub")
        try Data("not a zip".utf8).write(to: broken)
        #expect(throws: EpubRepair.Failure.leftAlone) { try EpubRepair.repair(broken) }
    }

    // FC18
    @Test func FC18_theOlderContentsListIsNamedAndAnIdentifierGiven() throws {
        let dir = try makeTempDir()
        let opf = M.opf2.replacingOccurrences(of: #"<spine toc="ncx">"#, with: "<spine>")
            .replacingOccurrences(of: #"<dc:identifier opf:scheme="uuid" id="uuid_id">abcdef</dc:identifier>"#, with: "")
        let url = dir.appendingPathComponent("two.epub")
        try M.makeEPUB(at: url, files: [
            ("OEBPS/content.opf", Data(opf.utf8)), ("OEBPS/toc.ncx", Data(M.ncx.utf8)), ("OEBPS/ch1.xhtml", Data(M.chapter.utf8)),
        ])
        #expect(Set(faults(url)) == [.contents, .details])
        let isbn = try EpubIO.read(url).metadata.isbn
        let outcome = try EpubRepair.repair(url)
        #expect(outcome.remaining == [] && EpubCheck.findings(for: url) == [])
        // The ISBN it had is the one marked as its own: none was made up.
        #expect(try EpubIO.read(url).metadata.isbn == isbn && isbn == "9780000000002")
    }

    // FC19
    @Test func FC19_theLibraryMendsOneEbookKeepsTheOldFileAndForgetsTheFault() throws {
        let f = try F()
        var trashed: [(name: String, data: Data)] = []
        f.service.trashItem = { url in trashed.append((url.lastPathComponent, try Data(contentsOf: url))) }
        let id = try f.importNew([try f.makeEPUB("b.epub")], F.meta("Faulty", "An Author"))
        let first = try f.store.files(bookId: id).first
        let file = try #require(first)
        let fileId = try #require(file.id)
        let url = f.store.url(for: file)
        do {
            let archive = try Archive(url: url, accessMode: .update)
            let data = M.makeImage(.png)
            try archive.addEntry(with: "OEBPS/left.png", type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        let was = try Data(contentsOf: url)
        // Not until the files have been checked is there anything to mend.
        #expect(!f.service.canRepairEbook(file))
        try f.service.checkFiles()
        let checkedFile = try f.store.file(id: fileId)
        #expect(f.service.canRepairEbook(try #require(checkedFile)))
        #expect(try f.service.tidyFindings()[.ebookFaults] == [id])

        let report = try f.service.repairEbook(fileId: fileId)
        #expect(report.mended.map(\.fault) == [.unlistedFiles] && report.remaining == [] && report.keptAt == nil)
        #expect(trashed.count == 1 && trashed[0].name == url.lastPathComponent && trashed[0].data == was)
        #expect(try f.service.tidyFindings()[.ebookFaults] == nil)
        let afterFile = try f.store.file(id: fileId)
        let after = try #require(afterFile)
        #expect(after.checked?.findings == [] && after.checked?.describes(fileAt: url) == true)
        // The next check does not read it again, and finds nothing changed about it.
        let next = try f.service.checkFiles()
        #expect(next.read == 0 && next.booksWithFaults == [])
        #expect(throws: EpubRepair.Failure.nothingToMend) { try f.service.repairEbook(fileId: fileId) }
        #expect(trashed.count == 1)
    }
}
