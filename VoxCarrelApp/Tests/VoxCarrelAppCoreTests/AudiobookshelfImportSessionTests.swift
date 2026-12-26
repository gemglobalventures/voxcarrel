import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// What stands in for fetching a book's files: it writes a real file of the kind asked
/// for, and keeps the addresses asked.
final class FakeAudiobookshelfDownload: @unchecked Sendable {
    private let lock = NSLock()
    private var storedAsked: [URLRequest] = []
    private var storedStatus = 200
    private var storedPlaces: [URL] = []

    var asked: [URLRequest] { lock.withLock { storedAsked } }

    /// Where each file was to be put.
    var places: [URL] { lock.withLock { storedPlaces } }

    /// What every fetch answers with. Nothing is written when it is not 200.
    var status: Int {
        get { lock.withLock { storedStatus } }
        set { lock.withLock { storedStatus = newValue } }
    }

    func fetch(_ request: URLRequest, to destination: URL) throws -> Int {
        lock.withLock {
            storedAsked.append(request)
            storedPlaces.append(destination)
        }
        guard status == 200 else { return status }
        switch destination.pathExtension.lowercased() {
        case "mp3": try MediaFixtures.makeSilentMP3(seconds: 1).write(to: destination)
        case "epub":
            let made = try MediaFixtures.makeEPUB3(in: try makeTempDir())
            try FileManager.default.moveItem(at: made, to: destination)
        default: try MediaFixtures.makeAAC(at: destination, seconds: 1)
        }
        return 200
    }
}

/// Import from Audiobookshelf, as the sheet drives it. AS1–AS7.
/// The server is the harness's fake transport answering with a real server's words.
@MainActor
@Suite struct AudiobookshelfImportSessionTests {
    private func object(_ json: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    /// The server answers as the real one did; sign-in gives a token.
    private func serve(_ h: Harness, download: Bool = true) throws {
        h.audible.answer("/status", with: try object(AudiobookshelfSamples.status))
        h.audible.answer("/login", with: ["user": ["id": "u1", "accessToken": "ACCESS", "refreshToken": "REFRESH"]])
        var me = try #require(try object(AudiobookshelfSamples.me) as? [String: Any])
        if !download {
            var permissions = (me["permissions"] as? [String: Any]) ?? [:]
            permissions["download"] = false
            me["permissions"] = permissions
        }
        h.audible.answer("/api/me", with: me)
        h.audible.answer("/api/libraries", with: try object(AudiobookshelfSamples.libraries))
        h.audible.answer(
            "/api/libraries/\(AudiobookshelfSamples.libraryId)/items", with: try object(AudiobookshelfSamples.list))
        h.audible.answer("/api/items/\(AudiobookshelfSamples.itemId)", with: try object(AudiobookshelfSamples.item))
    }

    /// The sheet open, signed in and read.
    private func reviewed(_ h: Harness, download: Bool = true) async throws -> (AudiobookshelfImportSession, FakeAudiobookshelfDownload) {
        try serve(h, download: download)
        let fetch = FakeAudiobookshelfDownload()
        h.model.audiobookshelfDownload = { try fetch.fetch($0, to: $1) }
        h.model.beginAudiobookshelfImport()
        let session = try #require(h.model.audiobookshelfImport)
        session.addressText = "127.0.0.1:13378"
        session.username = "ann"
        session.password = "secret"
        session.connect()
        await session.running?.value
        return (session, fetch)
    }

    // AS1
    @Test func nothingIsAskedBeforeConnectAndThePasswordIsDroppedAfterIt() async throws {
        let h = try await Harness.empty()
        try serve(h)
        h.model.beginAudiobookshelfImport()
        let session = try #require(h.model.audiobookshelfImport)
        #expect(session.phase == .signIn && !session.canConnect && h.audible.asked.isEmpty)
        session.addressText = "127.0.0.1:13378"
        session.username = "ann"
        session.password = "secret"
        #expect(session.canConnect)
        session.connect()
        #expect(session.password.isEmpty && session.phase == .reading)
        await session.running?.value
        #expect(session.phase == .review && session.problem == nil)
        let login = try #require(h.audible.asked.first { $0.url?.path == "/login" })
        #expect(String(decoding: login.httpBody ?? Data(), as: UTF8.self).contains("secret"))
        // Only the sign-in carries the password; the rest carry the token.
        let rest = h.audible.asked.filter { $0.url?.path.hasPrefix("/api/") == true }
        #expect(!rest.isEmpty && rest.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer ACCESS" })
        #expect(h.audible.asked.allSatisfy { $0.url?.host == "127.0.0.1" && $0.url?.port == 13378 })
    }

    // AS2
    @Test func aWrongSignInAndASilentAddressAreSaidAndTheSheetStaysAtSignIn() async throws {
        let h = try await Harness.empty()
        try serve(h)
        h.audible.answer("/login", with: [:], status: 401)
        h.model.beginAudiobookshelfImport()
        let session = try #require(h.model.audiobookshelfImport)
        session.addressText = "books.example.com"
        session.username = "ann"
        session.password = "wrong"
        session.connect()
        await session.running?.value
        #expect(session.phase == .signIn && session.problem == "The server did not accept that sign-in.")

        h.audible.answer("/status", with: ["app": "something else"])
        session.connect()
        await session.running?.value
        #expect(session.problem == "Something answered at that address, but it is not an Audiobookshelf server.")

        session.addressText = "https://"
        session.connect()
        #expect(session.phase == .signIn && session.problem == AudiobookshelfImportText.noAddress)
    }

    // AS3
    @Test func anAPIKeySignsInWithoutTheLoginCall() async throws {
        let h = try await Harness.empty()
        try serve(h)
        h.model.beginAudiobookshelfImport()
        let session = try #require(h.model.audiobookshelfImport)
        session.addressText = "http://127.0.0.1:13378"
        session.usesKey = true
        session.apiKey = " KEY "
        #expect(session.canConnect)
        session.connect()
        await session.running?.value
        #expect(session.phase == .review)
        #expect(!h.audible.asked.contains { $0.url?.path == "/login" })
        #expect(h.audible.asked.last?.value(forHTTPHeaderField: "Authorization") == "Bearer KEY")
    }

    // AS4
    @Test func aBookTheLibraryLacksComesInWithItsFilesStatusAndBookmarks() async throws {
        let h = try await Harness.empty()
        let (session, fetch) = try await reviewed(h)
        #expect(session.rows.map(\.title) == ["The Clockmaker's Apprentice"] && session.rows.first?.isHad == false)
        #expect(session.summary.hasPrefix("1 book on the server"))
        #expect(session.canImport && session.fetchesFiles && session.canFetchFiles && session.downloadNote == nil)
        session.start()
        #expect(session.phase == .importing)
        await session.running?.value
        #expect(session.phase == .done && session.closeTitle == "Done")
        #expect(session.outcome.first == "Brought in 1 book.")
        #expect(!fetch.asked.isEmpty)
        #expect(fetch.asked.allSatisfy {
            $0.url?.path.hasPrefix("/api/items/\(AudiobookshelfSamples.itemId)/file/") == true
                && $0.value(forHTTPHeaderField: "Authorization") == "Bearer ACCESS"
        })
        let id = try h.id("The Clockmaker's Apprentice")
        let book = try h.book(id)
        #expect(book.authors == ["Ruth Abernathy"])
        #expect(try h.fileURLs(id).count == fetch.asked.count)
        let highlights = try h.store().highlights(forBook: id)
        #expect(highlights.contains { $0.text == AudiobookshelfText.place })
        #expect(highlights.count >= 2 && highlights.allSatisfy { $0.locationKind == .time })

        // Closing forgets the sign-in.
        session.cancel()
        #expect(h.model.audiobookshelfImport == nil && session.apiKey.isEmpty)
    }

    // AS5
    @Test func aBookTheLibraryHasGetsOnlyWhatWasHeardAndNoFileIsFetched() async throws {
        let h = try await Harness.demo()
        let id = try h.id("The Clockmaker's Apprentice")
        let filesBefore = try h.fileURLs(id)
        let (session, fetch) = try await reviewed(h)
        #expect(session.rows.first?.isHad == true)
        #expect(session.rows.first?.detail.contains("already in your library") == true)
        #expect(session.summary == "1 book on the server. 1 is already in your library.")
        session.start()
        await session.running?.value
        #expect(session.phase == .done && fetch.asked.isEmpty)
        #expect(!session.outcome.contains { $0.hasPrefix("Brought in") })
        #expect(session.outcome.contains { $0.hasPrefix("Added ") && $0.contains("highlight") })
        #expect(try h.fileURLs(id) == filesBefore)
        #expect(try h.store().highlights(forBook: id).contains { $0.text == AudiobookshelfText.place })

        // Run again: nothing is kept twice.
        let count = try h.store().highlights(forBook: id).count
        session.cancel()
        let (again, _) = try await reviewed(h)
        again.start()
        await again.running?.value
        #expect(try h.store().highlights(forBook: id).count == count)
        #expect(again.outcome == ["Everything on the server is here already. Where you had got to is up to date."])
    }

    // AS6
    @Test func anAccountThatMayNotDownloadBringsNoFilesAndSaysSo() async throws {
        let h = try await Harness.empty()
        let (session, fetch) = try await reviewed(h, download: false)
        #expect(session.phase == .review && !session.canFetchFiles && !session.fetchesFiles)
        #expect(session.downloadNote == AudiobookshelfImportText.cannotDownload)
        // The library has none of the server's books, and none can be fetched.
        #expect(!session.canImport)
        session.start()
        #expect(session.phase == .review && fetch.asked.isEmpty)
    }

    // AS7
    @Test func aFileTheServerRefusesIsNamedAndNothingIsLeftInTheLibrary() async throws {
        let h = try await Harness.empty()
        let (session, fetch) = try await reviewed(h)
        fetch.status = 403
        session.start()
        await session.running?.value
        #expect(session.phase == .done)
        #expect(session.outcome == ["1 book could not be brought in: The Clockmaker's Apprentice."])
        #expect(try h.store().books().isEmpty)
    }

    // AS8
    /// The name of a file is the server's to say: it never leads out of the file's own folder, and two of one
    /// name (a disc to a folder) are two files.
    @Test(arguments: ["..", ".", "/", "../../elsewhere.mp3", "Track 01.mp3"])
    func aFilesNameOnTheServerDecidesNothingButItsName(name: String) async throws {
        let h = try await Harness.empty()
        let (session, fetch) = try await reviewed(h)
        var item = AudiobookshelfSamples.item
        for said in ["Part 2.mp3", "The Clockmaker's Apprentice.m4b"] {
            item = item.replacingOccurrences(of: "\"filename\": \"\(said)\"", with: "\"filename\": \"\(name)\"")
        }
        h.audible.answer("/api/items/\(AudiobookshelfSamples.itemId)", with: try object(item))
        session.start()
        await session.running?.value
        let places = fetch.places
        #expect(places.count >= 2 && Set(places.map { $0.deletingLastPathComponent().path }).count == places.count)
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        for place in places {
            let steps = place.path.dropFirst(temporary.count).split(separator: "/")
            #expect(place.path.hasPrefix(temporary) && steps.count == 3 && !steps.contains("..") && !steps.contains("."), "\(place.path)")
            #expect(steps.first?.hasPrefix("VoxCarrel-Audiobookshelf-") == true)
        }
        if name == "Track 01.mp3" {
            #expect(session.outcome.first == "Brought in 1 book.")
            #expect(try h.fileURLs(try h.id("The Clockmaker's Apprentice")).count == places.count)
        }
    }
}
