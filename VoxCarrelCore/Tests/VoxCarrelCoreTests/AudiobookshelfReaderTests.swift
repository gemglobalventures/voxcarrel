import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Reading an Audiobookshelf server, against what a real one answered.
@Suite struct AudiobookshelfReaderTests {
    typealias FakeTransport = AudibleLibraryTests.FakeTransport
    typealias S = AudiobookshelfSamples

    static let address = URL(string: "http://books.test:13378")!
    static let server = AudiobookshelfServer(address: address, token: "a-token")

    static func transport() -> FakeTransport {
        let transport = FakeTransport()
        transport.answers["/status"] = (Data(S.status.utf8), 200)
        transport.answers["/api/libraries"] = (Data(S.libraries.utf8), 200)
        transport.answers["/api/libraries/\(S.libraryId)/items"] = (Data(S.list.utf8), 200)
        transport.answers["/api/items/\(S.itemId)"] = (Data(S.item.utf8), 200)
        transport.answers["/api/me"] = (Data(S.me.utf8), 200)
        return transport
    }

    // AR1
    @Test func anAddressAsTypedIsMadeOneThatCanBeAsked() {
        func made(_ typed: String) -> String? { AudiobookshelfReader.address(from: typed)?.absoluteString }
        #expect(made(" books.example.com/ ") == "https://books.example.com")
        #expect(made("https://books.example.com/abs/") == "https://books.example.com/abs")
        #expect(made("http://books.example.com") == "http://books.example.com")
        #expect(made("192.168.1.20:13378") == "http://192.168.1.20:13378")
        #expect(made("nas.local") == "http://nas.local" && made("nas") == "http://nas")
        #expect(made("localhost:13378") == "http://localhost:13378")
        #expect(made("") == nil && made("my server") == nil && made("https://") == nil)
    }

    // AR2
    @Test func theServerSaysWhatItIsBeforeAnyoneSignsIn() async throws {
        let transport = Self.transport()
        #expect(try await AudiobookshelfReader.status(at: Self.address, transport: transport).version == "2.38.0")
        #expect(transport.asked.last?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(transport.asked.last?.url?.absoluteString == "http://books.test:13378/status")

        transport.answers["/status"] = (Data(#"{"isInit": false, "app": "audiobookshelf"}"#.utf8), 200)
        await #expect(throws: AudiobookshelfError.notSetUp) { try await AudiobookshelfReader.status(at: Self.address, transport: transport) }
        transport.answers["/status"] = (Data("<html>hello</html>".utf8), 200)
        await #expect(throws: AudiobookshelfError.notAudiobookshelf) { try await AudiobookshelfReader.status(at: Self.address, transport: transport) }
        transport.answers["/status"] = (Data(#"{"ok": true}"#.utf8), 200)
        await #expect(throws: AudiobookshelfError.notAudiobookshelf) { try await AudiobookshelfReader.status(at: Self.address, transport: transport) }
        transport.answers["/status"] = nil
        await #expect(throws: AudiobookshelfError.notAudiobookshelf) { try await AudiobookshelfReader.status(at: Self.address, transport: transport) }
        transport.fails = true
        await #expect(throws: AudiobookshelfError.notReachable) { try await AudiobookshelfReader.status(at: Self.address, transport: transport) }
    }

    // AR3
    @Test func signingInGivesTheTokenAndKeepsNothing() async throws {
        let transport = Self.transport()
        transport.answers["/login"] = (Data(#"{"user": {"accessToken": "short-lived", "token": "old"}}"#.utf8), 200)
        let server = try await AudiobookshelfReader.signIn(at: Self.address, username: "ann", password: "pw", transport: transport)
        #expect(server == AudiobookshelfServer(address: Self.address, token: "short-lived"))
        let asked = try #require(transport.asked.last)
        #expect(asked.httpMethod == "POST" && asked.url?.path == "/login")
        let sent = try #require(asked.httpBody)
        #expect(try JSONSerialization.jsonObject(with: sent) as? [String: String] == ["username": "ann", "password": "pw"])

        // A server from before access tokens gives only the old one.
        transport.answers["/login"] = (Data(#"{"user": {"token": "old"}}"#.utf8), 200)
        #expect(try await AudiobookshelfReader.signIn(at: Self.address, username: "a", password: "b", transport: transport).token == "old")
        transport.answers["/login"] = (Data("Unauthorized".utf8), 401)
        await #expect(throws: AudiobookshelfError.wrongSignIn) {
            try await AudiobookshelfReader.signIn(at: Self.address, username: "a", password: "b", transport: transport)
        }
        transport.answers["/login"] = (Data(#"{"user": {}}"#.utf8), 200)
        await #expect(throws: AudiobookshelfError.unreadable) {
            try await AudiobookshelfReader.signIn(at: Self.address, username: "a", password: "b", transport: transport)
        }
    }

    // AR4
    @Test func theLibrariesAndTheirListsAreRead() async throws {
        let transport = Self.transport()
        let libraries = try await AudiobookshelfReader.libraries(of: Self.server, transport: transport)
        #expect(libraries.map(\.name) == ["Books", "Shows"] && libraries.map(\.isBooks) == [true, false])
        #expect(transport.asked.last?.value(forHTTPHeaderField: "Authorization") == "Bearer a-token")

        let listed = try await AudiobookshelfReader.listed(in: S.libraryId, of: Self.server, transport: transport)
        let book = try #require(listed.first)
        #expect(listed.count == 1 && book.id == S.itemId)
        #expect(book.title == "The Clockmaker's Apprentice" && book.author == "Ruth Abernathy")
        #expect(book.audioFiles == 1 && book.hasEbook && book.size == 147_104 && book.asin == nil)
        #expect(transport.asked.last?.url?.query == "limit=100&page=0")

        transport.answers["/api/libraries"] = (Data("{}".utf8), 401)
        await #expect(throws: AudiobookshelfError.wrongSignIn) { try await AudiobookshelfReader.libraries(of: Self.server, transport: transport) }
    }

    // AR5
    @Test func aLongListIsAskedForAPageAtATime() async throws {
        let transport = Self.transport()
        func page(_ ids: Range<Int>, total: Int) -> (Data, Int) {
            let results = ids.map { ["id": "b\($0)", "mediaType": "book", "media": ["metadata": ["title": "Book \($0)"]]] as [String: Any] }
            return (try! JSONSerialization.data(withJSONObject: ["results": results, "total": total]), 200)
        }
        let path = "/api/libraries/big/items"
        transport.answers[path + "?limit=100&page=0"] = page(0..<100, total: 230)
        transport.answers[path + "?limit=100&page=1"] = page(100..<200, total: 230)
        transport.answers[path + "?limit=100&page=2"] = page(200..<230, total: 230)
        let listed = try await AudiobookshelfReader.listed(in: "big", of: Self.server, transport: transport)
        #expect(listed.count == 230 && listed.last?.title == "Book 229")
        #expect(transport.asked.count == 3)
    }

    // AR6
    @Test func aBookIsReadInFullWithItsFilesInOrder() async throws {
        let transport = Self.transport()
        let book = try await AudiobookshelfReader.book(S.itemId, of: Self.server, transport: transport)
        #expect(transport.asked.last?.url?.query == "expanded=1")
        let metadata = book.metadata
        #expect(metadata.title == "The Clockmaker's Apprentice" && metadata.authors == ["Ruth Abernathy"])
        #expect(metadata.narrators == ["Simon Feld"] && metadata.genres == ["Historical Fiction"] && metadata.year == 2021)
        #expect(metadata.series == "The Clockwork Cycle" && metadata.seriesNumber == "2")
        #expect(metadata.asin == "B0TESTASIN" && metadata.isbn == nil && metadata.subtitle == nil)
        #expect(metadata.summary == "An apprentice mends more than clocks.")
        #expect(metadata.durationSeconds == 2.392)
        #expect(book.tags == ["book club"] && book.hasCover && book.addedAt != nil)
        // The audio in the server's order, the one it leaves out left out, then the ebook.
        #expect(book.files.map(\.name) == ["The Clockmaker's Apprentice.m4b", "Part 2.mp3", "The Clockmaker's Apprentice.epub"])
        #expect(book.files.map(\.isEbook) == [false, false, true])
        #expect(book.files.first?.size == 112_413)

        let first = try #require(book.files.first)
        let request = AudiobookshelfReader.fileRequest(first, ofBook: book.id, on: Self.server)
        #expect(request.url?.path == "/api/items/\(S.itemId)/file/\(first.ino)/download")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer a-token")
    }

    // AR7
    @Test func theListenersProgressAndBookmarksAreRead() async throws {
        let listener = try await AudiobookshelfReader.listener(of: Self.server, transport: Self.transport())
        #expect(listener.canDownload)
        // A podcast's episode is not a book's progress.
        #expect(Set(listener.progress.keys) == [S.itemId, "done-item"])
        let begun = try #require(listener.progress[S.itemId])
        #expect(begun.seconds == 1.2 && !begun.isFinished && begun.startedAt != nil && begun.finishedAt == nil)
        let done = try #require(listener.progress["done-item"])
        #expect(done.isFinished && done.finishedAt == Date(timeIntervalSince1970: 1_796_100_000))
        #expect(listener.bookmarks[S.itemId]?.map(\.title) == ["Earlier", "A good line"])
        #expect(listener.bookmarks[S.itemId]?.map(\.seconds) == [0.5, 1])
    }

    // AR8
    @Test func theCoverIsAskedForAsTheServerKeepsIt() async throws {
        let transport = Self.transport()
        #expect(await AudiobookshelfReader.cover(ofBook: "x", on: Self.server, transport: transport) == nil)
        transport.answers["/api/items/x/cover"] = (Data([0xFF, 0xD8, 0xFF]), 200)
        #expect(await AudiobookshelfReader.cover(ofBook: "x", on: Self.server, transport: transport) == Data([0xFF, 0xD8, 0xFF]))
        #expect(transport.asked.last?.url?.query == "raw=1")
    }

    // AR9
    @Test func anAccountThatMayNotIsToldSo() async throws {
        let transport = Self.transport()
        transport.answers["/api/items/\(S.itemId)"] = (Data("Forbidden".utf8), 403)
        await #expect(throws: AudiobookshelfError.notAllowed) { try await AudiobookshelfReader.book(S.itemId, of: Self.server, transport: transport) }
        transport.answers["/api/me"] = (Data("oops".utf8), 200)
        await #expect(throws: AudiobookshelfError.unreadable) { try await AudiobookshelfReader.listener(of: Self.server, transport: transport) }
    }
}
