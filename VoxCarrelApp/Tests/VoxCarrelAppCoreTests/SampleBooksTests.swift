@testable import DemoContent
import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures
@testable import VoxCarrelAppCore

/// A pack of sample books for a test: the two EPUBs of the fixtures and a list.
enum SamplePack {
    static let list = SampleBooks.List(
        books: [
            .init(file: "book3.epub", series: "Test Series", number: "1", read: "finished", rating: 4, tags: ["sea"]),
            .init(file: "book2.epub", read: "reading"),
        ],
        series: [.init(name: "Test Series", author: "First Author", titles: ["Original Title", "Second", "Third"])])

    /// The pack as a zip in a folder of its own. `list` nil leaves the list out.
    static func make(
        list: SampleBooks.List? = SamplePack.list, more: [(path: String, data: Data)] = []
    ) throws -> URL {
        let scratch = try makeTempDir()
        var files = try [MediaFixtures.makeEPUB3(in: scratch), MediaFixtures.makeEPUB2(in: scratch)].map {
            (path: $0.lastPathComponent, data: try Data(contentsOf: $0))
        }
        if let list { files.append((SampleBooks.listName, try JSONEncoder().encode(list))) }
        let pack = try makeTempDir().appendingPathComponent("pack.zip")
        // Any zip does: the two entries an EPUB opens with are not books, and are left.
        try MediaFixtures.makeEPUB(at: pack, files: files + more)
        return pack
    }
}

/// SB1–SB6: the demo library made of a pack of real books.
@Suite struct SampleBooksTests {
    // SB1: the pack's books are in the library with what its list says of them, and a
    // series checked against its list shows what is not here.
    @Test func SB1_theLibraryHasThePacksBooksAsTheListSays() throws {
        let folder = try makeTempDir().appendingPathComponent("Library")
        let pack = try SamplePack.make()
        try SampleBooks.makeLibrary(fromPack: pack, at: folder)

        let store = try LibraryStore(libraryRoot: folder)
        let books = try store.books()
        #expect(books.count == 2)
        let first = try #require(books.first { $0.title == "Original Title" })
        #expect(first.series == "Test Series" && first.seriesNumber == "1")
        #expect(first.readStatus == .finished && first.rating == 4)
        // What the file says of a series of its own is not kept.
        let second = try #require(books.first { $0.title == "Calibre Book" })
        #expect(second.series == nil && second.readStatus == .inProgress && second.rating == 0)
        let missing = try LibraryService(store: store).missingFromSeries()
        #expect(missing.map(\.entry.entry.preferred.title).sorted() == ["Second", "Third"])
        // The pack is read, not used up.
        #expect(FileManager.default.fileExists(atPath: pack.path))
    }

    // SB2: only the list and the EPUBs at the pack's top are taken.
    @Test func SB2_nothingElseInThePackIsTaken() throws {
        let folder = try makeTempDir().appendingPathComponent("Library")
        let epub = try Data(contentsOf: MediaFixtures.makeEPUB3(in: try makeTempDir(), name: "other.epub"))
        let pack = try SamplePack.make(more: [
            ("inner/other.epub", epub), ("../outside.epub", epub), (".hidden.epub", epub), ("notes.txt", Data("x".utf8)),
        ])
        let opened = try makeTempDir()
        _ = try SampleBooks.open(pack, into: opened)
        #expect(try FileManager.default.contentsOfDirectory(atPath: opened.path).sorted() == ["book2.epub", "book3.epub"])
        #expect(!FileManager.default.fileExists(atPath: opened.deletingLastPathComponent().appendingPathComponent("outside.epub").path))
        try SampleBooks.makeLibrary(fromPack: pack, at: folder)
        #expect(try LibraryStore(libraryRoot: folder).books().count == 2)
    }

    // SB3: a pack with no list, a list naming a book that is not there, and a file that
    // is no zip are each refused.
    @Test func SB3_aPackThatFallsShortIsRefused() throws {
        let noList = try SamplePack.make(list: nil)
        #expect(throws: DemoError.self) {
            try SampleBooks.makeLibrary(fromPack: noList, at: try makeTempDir().appendingPathComponent("Library"))
        }
        let gone = try SamplePack.make(list: SampleBooks.List(books: [.init(file: "gone.epub")]))
        #expect(throws: DemoError.self) {
            try SampleBooks.makeLibrary(fromPack: gone, at: try makeTempDir().appendingPathComponent("Library"))
        }
        let noZip = try makeTempDir().appendingPathComponent("pack.zip")
        try Data("not a zip".utf8).write(to: noZip)
        #expect(throws: DemoError.self) {
            try SampleBooks.makeLibrary(fromPack: noZip, at: try makeTempDir().appendingPathComponent("Library"))
        }
    }

    // SB4: the library is only ever made in a new or empty folder.
    @Test func SB4_aFolderThatHoldsSomethingIsLeftAlone() throws {
        let folder = try makeTempDir()
        try Data("mine".utf8).write(to: folder.appendingPathComponent("mine.txt"))
        #expect(throws: DemoError.self) { try SampleBooks.makeLibrary(fromPack: try SamplePack.make(), at: folder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["mine.txt"])
    }

    // SB5: what is fetched is used only when its sum is the one expected.
    @Test func SB5_aFetchedPackIsCheckedByItsSum() async throws {
        let pack = try SamplePack.make()
        let sum = try SampleBooks.sum(of: pack)
        #expect(sum.count == 64)
        let had = try #require(await SamplePackFetch.fetch(from: pack, sum: sum))
        #expect(try SampleBooks.sum(of: had) == sum && had != pack)
        #expect(await SamplePackFetch.fetch(from: pack, sum: String(repeating: "0", count: 64)) == nil)
        let nowhere = pack.deletingLastPathComponent().appendingPathComponent("gone.zip")
        #expect(await SamplePackFetch.fetch(from: nowhere, sum: sum) == nil)
    }

    // SB6: the pack the app asks for is one address, over https, with a whole sum.
    @Test func SB6_thePackIsAskedForInOnePlace() {
        #expect(SampleBooks.packURL.scheme == "https" && SampleBooks.packURL.host == "github.com")
        #expect(SampleBooks.packSum.count == 64 && SampleBooks.packSum.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }
}
