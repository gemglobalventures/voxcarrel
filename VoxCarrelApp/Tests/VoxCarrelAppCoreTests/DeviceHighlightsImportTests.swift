import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Import Highlights from a Kindle or Kobo: a file of the device is read and reviewed
/// before anything is changed.
@MainActor
@Suite struct DeviceHighlightsImportTests {
    static let clippings = """
        Quiet Rivers (Okafor, Amara)
        - Your Highlight on page 3 | Location 40-41 | Added on Monday, March 3, 2025 9:14:05 AM

        Rivers do not hurry.
        ==========
        A Book Not Here (Someone Else)
        - Your Highlight on Location 9-10 | Added on Monday, March 3, 2025 9:20:00 AM

        Lost words.
        ==========

        """

    @Test func aKindlesClippingsAreReviewedThenBroughtIn() async throws {
        let h = try await Harness.demo()
        // Chosen as the device: the file is found where a Kindle keeps it.
        let device = try makeTempDir()
        try FileManager.default.createDirectory(at: device.appendingPathComponent("documents"), withIntermediateDirectories: true)
        try Data(Self.clippings.utf8).write(to: device.appendingPathComponent("documents/My Clippings.txt"))
        let quiet = try h.id("Quiet Rivers")
        let before = try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet).count

        await h.model.beginHighlightsImport(fromFile: device)
        let session = try #require(h.model.highlightsImport)
        await session.reading?.value
        #expect(session.phase == .review && session.sources == ["A Kindle's clippings file"])
        #expect(session.canImport && session.lines.contains { $0.contains("A Book Not Here") })
        // Nothing yet.
        #expect(try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet).count == before)

        await session.apply()
        #expect(h.model.highlightsImport == nil)
        let now = try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet)
        #expect(now.count == before + 1 && now.contains { $0.text == "Rivers do not hurry." && $0.source == .kindle })
    }

    static let marks = """
        {"format":"gleeman-marks","version":1,"exported":"2026-12-12T08:00:00Z","books":[
          {"id":"0B0F1F5E-3C1B-4F0E-9A52-0A6E1B0C1111","title":"Quiet Rivers","authors":["Amara Okafor"],"narrator":"","duration":3600,"marks":[
            {"id":"5D0B8B1C-7C56-4C0A-8C2B-2F5A7F1D2222","start":90,"end":120,"pressed":120,"text":"Heard on the phone.","note":"From Gleeman",
             "chapter":"One","made":"2026-12-09T09:14:05Z","changed":"2026-12-09T09:14:05Z"}]}]}
        """

    @Test func marksSentFromGleemanAreReviewedThenBroughtIn() async throws {
        let h = try await Harness.demo()
        let file = try makeTempDir().appendingPathComponent("Quiet Rivers marks.gleeman.json")
        try Data(Self.marks.utf8).write(to: file)
        let quiet = try h.id("Quiet Rivers")
        let before = try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet).count

        await h.model.beginHighlightsImport(fromFile: file)
        let session = try #require(h.model.highlightsImport)
        await session.reading?.value
        #expect(session.phase == .review && session.sources == ["Marks kept in Gleeman"])
        #expect(try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet).count == before)

        await session.apply()
        let now = try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet)
        #expect(now.count == before + 1 && now.contains { $0.text == "Heard on the phone." && $0.note == "From Gleeman" && $0.source == .gleeman && $0.location == 90 })
    }

    @Test func aFileFromANewerGleemanIsSaidToNeedAnUpdate() async throws {
        let h = try await Harness.demo()
        let file = try makeTempDir().appendingPathComponent("marks.gleeman.json")
        try Data("{\"format\":\"gleeman-marks\",\"version\":2,\"books\":[]}".utf8).write(to: file)
        await h.model.beginHighlightsImport(fromFile: file)
        #expect(h.model.highlightsImport == nil && h.model.alert?.contains("newer Gleeman") == true)
    }

    @Test func aFileThatIsNeitherIsSaidToBeNeither() async throws {
        let h = try await Harness.demo()
        let other = try makeTempDir().appendingPathComponent("notes.txt")
        try Data("Just some notes of mine.".utf8).write(to: other)
        await h.model.beginHighlightsImport(fromFile: other)
        #expect(h.model.highlightsImport == nil)
        #expect(h.model.alert == "This is not a Kindle's clippings file (My Clippings.txt), a Kobo's database (KoboReader.sqlite) or a file of marks from Gleeman.")
        h.model.alert = nil

        let empty = try makeTempDir().appendingPathComponent("My Clippings.txt")
        try Data("A Book (An Author)\n- Your Bookmark on page 3 | Added on Monday, March 3, 2025 9:14:05 AM\n\n\n==========\n".utf8).write(to: empty)
        await h.model.beginHighlightsImport(fromFile: empty)
        #expect(h.model.highlightsImport == nil && h.model.alert == "No highlights were found there.")
        #expect(AppModel.highlightsFile(in: other) == other)
    }
}

/// A Kindle on USB as Import Highlights finds and reads it, without a real one.
struct FakeUSBKindles: USBKindleReading {
    var kindles = [USBKindle(id: 1, name: "Kindle Paperwhite")]
    var result: Result<Data, KindleOverUSBError> = .success(Data(DeviceHighlightsImportTests.clippings.utf8))
    /// What each Kindle holds, where it differs from `result`.
    var byKindle: [UInt64: Data] = [:]
    init(name: String? = "Kindle Paperwhite", result: Result<Data, KindleOverUSBError>? = nil) {
        kindles = name.map { [USBKindle(id: 1, name: $0)] } ?? []
        if let result { self.result = result }
    }
    func connectedKindles() -> [USBKindle] { kindles }
    func readClippings(from kindle: USBKindle) throws -> Data {
        if let data = byKindle[kindle.id] { return data }
        return try result.get()
    }
}

/// Import Highlights from a Kindle that speaks MTP only and shows no disk: it is read
/// straight off USB, and reviewed as a chosen file is.
@MainActor
@Suite struct USBKindleHighlightsImportTests {
    @Test func aKindleOnUSBIsFoundByName() async throws {
        let h = try await Harness.demo()
        h.model.usbKindles = FakeUSBKindles()
        #expect(h.model.connectedUSBKindles().map(\.name) == ["Kindle Paperwhite"])
        h.model.usbKindles = FakeUSBKindles(name: nil)
        #expect(h.model.connectedUSBKindles().isEmpty)
    }

    @Test func aKindleOnUSBIsReviewedThenBroughtIn() async throws {
        let h = try await Harness.demo()
        h.model.usbKindles = FakeUSBKindles()
        let quiet = try h.id("Quiet Rivers")
        let before = try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet).count

        await h.model.beginHighlightsImport(fromUSBKindle: USBKindle(id: 1, name: "Kindle Paperwhite"))
        let session = try #require(h.model.highlightsImport)
        await session.reading?.value
        #expect(session.phase == .review)
        #expect(session.sources == ["A Kindle's clippings file, read from Kindle Paperwhite over USB"])
        #expect(try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet).count == before)

        await session.apply()
        let now = try LibraryStore(libraryRoot: h.root).highlights(forBook: quiet)
        #expect(now.count == before + 1 && now.contains { $0.text == "Rivers do not hurry." && $0.source == .kindle })
    }

    @Test(arguments: [
        (KindleOverUSBError.busy, "Another program"),
        (.showsNoFiles, "Unlock"),
        (.noClippingsFile, "first highlight"),
        (.stoppedAnswering, "stopped answering"),
        (.refused(0x2002), "refused"),
    ])
    func whatStopsTheReadingIsSaid(_ problem: KindleOverUSBError, _ words: String) async throws {
        let h = try await Harness.demo()
        h.model.usbKindles = FakeUSBKindles(result: .failure(problem))
        await h.model.beginHighlightsImport(fromUSBKindle: USBKindle(id: 1, name: "Kindle Paperwhite"))
        #expect(h.model.highlightsImport == nil)
        #expect(h.model.alert?.contains(words) == true)
    }

    /// With two Kindles on USB, the one chosen is read and named.
    @Test func theKindleChosenIsTheOneRead() async throws {
        let h = try await Harness.demo()
        var fake = FakeUSBKindles()
        let scribe = USBKindle(id: 2, name: "Kindle Scribe")
        fake.kindles.append(scribe)
        fake.byKindle[1] = Data("not clippings".utf8)
        h.model.usbKindles = fake
        #expect(h.model.connectedUSBKindles().count == 2)

        await h.model.beginHighlightsImport(fromUSBKindle: scribe)
        let session = try #require(h.model.highlightsImport)
        await session.reading?.value
        #expect(session.sources == ["A Kindle's clippings file, read from Kindle Scribe over USB"])
    }

    @Test func aKindleWithOnlyBookmarksHasNothingToBringIn() async throws {
        let h = try await Harness.demo()
        let bookmark = "Quiet Rivers (Okafor, Amara)\r\n- Your Bookmark on page 3 | Location 40 | Added on Friday, 12 December 2026 09:00:00\r\n\r\n\r\n==========\r\n"
        h.model.usbKindles = FakeUSBKindles(result: .success(Data(bookmark.utf8)))
        await h.model.beginHighlightsImport(fromUSBKindle: USBKindle(id: 1, name: "Kindle Paperwhite"))
        #expect(h.model.highlightsImport == nil)
        // Said to have been read, and why nothing came of it.
        #expect(h.model.alert == HighlightsImportText.nothingOnUSBKindle("Kindle Paperwhite"))
        #expect(h.model.alert?.contains("Kindle Paperwhite was read") == true)
        #expect(h.model.alert?.contains("not bookmarks") == true)
    }
}
