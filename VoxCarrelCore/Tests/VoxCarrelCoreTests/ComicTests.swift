import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ZIPFoundation
@testable import VoxCarrelCore

@Suite struct ComicTests {
    // MARK: Helpers

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("comic-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small picture of one colour, in the format asked for.
    static func picture(_ type: UTType = .jpeg, grey: CGFloat = 0.5) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 8, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: grey, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
        let image = try #require(context.makeImage())
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static let info = """
        <?xml version="1.0" encoding="utf-8"?>
        <ComicInfo xmlns:xsd="http://www.w3.org/2001/XMLSchema">
          <Title>The Will</Title>
          <Series>Saga</Series>
          <Number>3</Number>
          <Volume>2012</Volume>
          <Year>2012</Year>
          <Writer>Brian K. Vaughan, Someone Else, brian k. vaughan</Writer>
          <Publisher>Image</Publisher>
          <Summary>  A summary.  </Summary>
          <LanguageISO>en</LanguageISO>
          <Genre>Science Fiction, Fantasy</Genre>
          <Format>Series</Format>
          <GTIN>978-1-60706-601-9</GTIN>
        </ComicInfo>
        """

    /// Writes the entries into a zip, in the order given.
    static func zip(_ entries: [(String, Data)], at url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data) in entries {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
    }

    /// Writes the entries into an archive of another kind with the Mac's own tool.
    static func archive(_ entries: [(String, Data)], format: String, at url: URL) throws {
        let source = try folder()
        defer { try? FileManager.default.removeItem(at: source) }
        for (path, data) in entries {
            let file = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        let process = Process()
        process.executableURL = ComicArchive.tool
        process.currentDirectoryURL = source
        process.arguments = ["--format", format, "-cf", url.path, "--"] + entries.map(\.0)
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    // MARK: The details file

    // CM1
    @Test func detailsAreReadAsTheFileHasThem() throws {
        let read = try #require(ComicInfo(xml: Data(Self.info.utf8)))
        #expect(read.series == "Saga")
        #expect(read.number == "3")
        #expect(read.title == "The Will")
        #expect(read.volume == 2012)
        #expect(read.volumeIsAYear)
        #expect(read.year == 2012)
        #expect(read.writers == ["Brian K. Vaughan", "Someone Else"])
        #expect(read.publisher == "Image")
        #expect(read.summary == "A summary.")
        #expect(read.language == "en")
        #expect(read.genres == ["Science Fiction", "Fantasy"])
        #expect(read.format == "Series")
        #expect(read.isbn == "9781607066019")
    }

    // CM2
    @Test func whatIsNoDetailsFileGivesNothing() {
        #expect(ComicInfo(xml: Data("not xml".utf8)) == nil)
        #expect(ComicInfo(xml: Data("<Other><Series>Saga</Series></Other>".utf8)) == nil)
        #expect(ComicInfo(xml: Data("<ComicInfo><Series> </Series></ComicInfo>".utf8)) == nil)
        #expect(ComicInfo(xml: Data(count: ComicInfo.maxBytes + 1)) == nil)
        // A barcode that is no ISBN is not given as one; a volume that is a run's number is no year.
        let other = ComicInfo(xml: Data("<ComicInfo><Series>S</Series><Volume>2</Volume><GTIN>75960608936800311</GTIN></ComicInfo>".utf8))
        #expect(other?.isbn == nil)
        #expect(other?.volumeIsAYear == false)
    }

    // MARK: The archive

    // CM3
    @Test func aZipGivesItsFirstPageAndItsDetails() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Saga 003.cbz")
        let first = try Self.picture(grey: 0.2)
        try Self.zip([
            ("pages/page10.jpg", try Self.picture(grey: 0.9)),
            ("pages/page2.jpg", first),
            ("__MACOSX/pages/._page1.jpg", Data("x".utf8)),
            (".hidden/page0.jpg", Data("x".utf8)),
            ("notes.txt", Data("x".utf8)),
            ("ComicInfo.xml", Data(Self.info.utf8)),
            ("deep/comicinfo.XML", Data("<ComicInfo><Series>Wrong</Series></ComicInfo>".utf8)),
        ], at: url)
        let before = try Data(contentsOf: url)
        let read = try ComicArchive().read(url)
        #expect(read.pageCount == 2)
        #expect(read.cover == CoverImage(data: first, mime: "image/jpeg"))
        #expect(read.info?.series == "Saga")
        #expect(try Data(contentsOf: url) == before)
    }

    // CM4
    @Test func anArchiveOfAnotherKindIsReadWhateverItsEnding() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try Self.picture(.png, grey: 0.3)
        let entries: [(String, Data)] = [
            ("b/002.png", try Self.picture(.png, grey: 0.8)),
            ("a/-odd [1]*?.png", first),
            ("ComicInfo.xml", Data(Self.info.utf8)),
        ]
        // A 7-zip archive under its own ending, and under a zip's.
        for name in ["Saga 003.cb7", "Saga 003.cbz", "Saga 003.cbr"] {
            let url = folder.appendingPathComponent(name)
            try Self.archive(entries, format: "7zip", at: url)
            let before = try Data(contentsOf: url)
            let read = try ComicArchive().read(url)
            #expect(read.pageCount == 2)
            #expect(read.cover == CoverImage(data: first, mime: "image/png"))
            #expect(read.info?.number == "3")
            #expect(try Data(contentsOf: url) == before)
        }
    }

    // CM5
    @Test func aPageOfAnotherKindOfPictureBecomesAJPEGCover() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("One.cbz")
        try Self.zip([("001.tiff", try Self.picture(.tiff))], at: url)
        let read = try ComicArchive().read(url)
        #expect(read.cover?.mime == "image/jpeg")
        #expect(read.info == nil)
    }

    // CM6
    @Test func whatIsNoArchiveIsSaidToBeUnreadable() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Broken.cbr")
        try Data("this is no archive at all".utf8).write(to: url)
        #expect(throws: ComicArchive.Problem.unreadable) { try ComicArchive().read(url) }
        // An archive with no pages and no details is read, and has neither.
        let empty = folder.appendingPathComponent("Empty.cbz")
        try Self.zip([("notes.txt", Data("x".utf8))], at: empty)
        let read = try ComicArchive().read(empty)
        #expect(read.pageCount == 0 && read.cover == nil && read.info == nil)
    }

    // MARK: The file's name

    // CM7
    @Test(arguments: [
        ("Saga 003 (2012)", "Saga", "3", nil, 2012),
        ("Saga #3", "Saga", "3", nil, nil),
        ("Batgirl Vol.2000 #57 (December, 2004)", "Batgirl", "57", 2000, 2004),
        ("Y - The Last Man #001", "Y - The Last Man", "1", nil, nil),
        ("Akira v02 (2010) (Digital) (Scan-Group)", "Akira", nil, 2, 2010),
        ("Series Name v01", "Series Name", nil, 1, nil),
        ("The_Walking_Dead_010.5", "The Walking Dead", "10.5", nil, nil),
        ("Watchmen", "Watchmen", nil, nil, nil),
        ("2000 AD 1234 (1999)", "2000 AD", "1234", nil, 1999),
        ("300", "300", nil, nil, nil),
        ("Saga - 012 [2013]", "Saga", "12", nil, 2013),
    ] as [(String, String, String?, Int?, Int?)])
    func aNameSaysTheSeriesAndTheNumber(_ name: String, series: String, number: String?, volume: Int?, year: Int?) {
        let read = ComicName(name)
        #expect(read.series == series)
        #expect(read.number == number)
        #expect(read.volume == volume)
        #expect(read.year == year)
    }

    // CM8
    @Test func numbersArePaddedAsComicToolsPadThem() {
        #expect(ComicName.padded("3") == "003")
        #expect(ComicName.padded("12") == "012")
        #expect(ComicName.padded("123") == "123")
        #expect(ComicName.padded("1234") == "1234")
        #expect(ComicName.padded("3.5") == "003.5")
        #expect(ComicName.padded("½") == "½")
        #expect(ComicName.padded("Annual 1") == "Annual 1")
    }
}
