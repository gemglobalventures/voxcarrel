import CryptoKit
import Foundation
import VoxCarrelCore
import VoxCarrelFixtures
import ZIPFoundation

/// A demo library of real books: a pack of public-domain ebooks, fetched once when the
/// demo is asked for, in place of the made-up ones. The pack is a zip of EPUB files and
/// one list, `sample-books.json`, that says what an owner would have done with them
/// since: the series they are in, what is read, and the series checked against a list.
public enum SampleBooks {
    /// Where the pack is fetched from.
    public static let packURL = URL(
        string: "https://github.com/gemglobalventures/voxcarrel/releases/download/samples/sample-books-1.zip")!
    /// The pack's SHA-256. A file with any other sum is not used.
    public static let packSum = "3f31d3d68f8bb73c5811a38cbba4073524da7add6846dde9cc3315b5caa6bb48"
    /// The list's name inside the pack.
    public static let listName = "sample-books.json"

    /// No pack is larger than this, zipped or opened; one that says it is, is not opened.
    static let mostBytes: UInt64 = 60_000_000
    static let mostFiles = 60

    /// What the pack's list holds.
    public struct List: Codable, Equatable, Sendable {
        public struct Entry: Codable, Equatable, Sendable {
            /// The EPUB's name in the pack.
            public var file: String
            public var series: String?
            public var number: String?
            /// "finished" or "reading"; anything else, or nothing, is unread.
            public var read: String?
            public var rating: Int?
            public var tags: [String]?

            public init(
                file: String, series: String? = nil, number: String? = nil, read: String? = nil, rating: Int? = nil,
                tags: [String]? = nil
            ) {
                self.file = file
                self.series = series
                self.number = number
                self.read = read
                self.rating = rating
                self.tags = tags
            }
        }

        /// A series as a list of all its books, in order, so that the ones not here show as missing.
        public struct Series: Codable, Equatable, Sendable {
            public var name: String
            public var author: String
            public var titles: [String]

            public init(name: String, author: String, titles: [String]) {
                self.name = name
                self.author = author
                self.titles = titles
            }
        }

        public var books: [Entry]
        public var series: [Series]

        public init(books: [Entry], series: [Series] = []) {
            self.books = books
            self.series = series
        }
    }

    /// The SHA-256 of a file, in lower-case hex.
    public static func sum(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty { hasher.update(data: part) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Makes a library of the pack's books in a new or empty folder. The pack is read and
    /// left as it is. Throws, with the folder as it found it or holding a part of the
    /// library, when the pack is not what it should be.
    public static func makeLibrary(fromPack pack: URL, at folder: URL) throws {
        try DemoContent.prepareEmptyFolder(folder)
        let fm = FileManager.default
        let scratch = try makeTempDir()
        defer { try? fm.removeItem(at: scratch) }
        let list = try open(pack, into: scratch)

        let store = try LibraryStore(libraryRoot: folder)
        let service = LibraryService(store: store)
        var entries: [String: List.Entry] = [:]
        for entry in list.books { entries[entry.file] = entry }
        let files = try list.books.map { entry -> URL in
            let file = scratch.appendingPathComponent(entry.file)
            guard fm.fileExists(atPath: file.path) else { throw DemoError.importFailed("\(entry.file) is not in the pack") }
            return file
        }
        let scan = service.scan(files)
        guard scan.skipped.isEmpty, scan.candidates.count == files.count else {
            throw DemoError.importFailed("\(scan.candidates.count) books were read from \(files.count) files")
        }
        // Each book's entry, by the title the scan read from its file.
        var marks: [String: List.Entry] = [:]
        let items = scan.candidates.map { candidate -> ImportItem in
            var candidate = candidate
            if let entry = candidate.files.lazy.compactMap({ entries[$0.url.lastPathComponent] }).first {
                marks[candidate.metadata.title] = entry
                if let series = entry.series {
                    candidate.metadata.series = series
                    candidate.metadata.seriesNumber = entry.number
                } else {
                    // The library's series are the list's alone: what a file says of its own is not kept.
                    candidate.metadata.series = nil
                    candidate.metadata.seriesNumber = nil
                }
            }
            return ImportItem(candidate: candidate)
        }
        let result = try service.importItems(items, options: ImportOptions(mode: .move))
        for (item, outcome) in zip(items, result.outcomes) {
            let title = item.candidate.metadata.title
            switch outcome {
            case .imported(_, let problems):
                if let problem = problems.first {
                    throw DemoError.importFailed("\(title): \(problem.file): \(problem.reason)")
                }
            case .needsAttention:
                throw DemoError.importFailed("\(title) could not be filed")
            case .failed(let reason):
                throw DemoError.importFailed("\(title): \(reason)")
            }
        }

        // What an owner would have done since: reading and rating.
        let books = try store.books()
        func ids(read: String) -> [Int64] {
            books.filter { marks[$0.title]?.read == read }.compactMap(\.id)
        }
        try service.setReadStatus(.finished, for: ids(read: "finished"))
        try service.setReadStatus(.inProgress, for: ids(read: "reading"))
        let edits = books.compactMap { book -> BookEdit? in
            guard let mark = marks[book.title], mark.rating != nil || mark.tags != nil else { return nil }
            var edit = BookEdit(book: book)
            if let tags = mark.tags { edit.tags = tags }
            if let rating = mark.rating { edit.rating = min(max(rating, 0), 5) }
            return edit
        }
        for outcome in try service.save(edits) {
            if case .failed(let bookId, let reason) = outcome {
                throw DemoError.importFailed("book \(bookId) could not be marked: \(reason)")
            }
        }

        // The series checked against a list of their books. The ids are the demo's own:
        // nothing was asked of anyone.
        for (index, series) in list.series.enumerated() {
            let id = "QDEMO\(index + 1)"
            let entries = series.titles.enumerated().map { place, title in
                WikidataSeriesBook(id: "\(id)B\(place + 1)", title: title, number: String(place + 1), authors: [series.author])
            }
            try service.saveSeriesList(
                WikidataSeries(id: id, title: series.name, about: nil, books: entries), forSeries: series.name, now: Date())
        }
    }

    /// Opens the pack into an empty folder and gives its list. Only the list and EPUB
    /// files lying at the pack's top are taken; anything else in it is left.
    static func open(_ pack: URL, into folder: URL) throws -> List {
        let archive: Archive
        do {
            archive = try Archive(url: pack, accessMode: .read)
        } catch {
            throw DemoError.importFailed("the pack could not be opened")
        }
        var files = 0
        var bytes: UInt64 = 0
        var list: List?
        for entry in archive where entry.type == .file {
            let name = entry.path
            guard !name.contains("/"), !name.contains("\\"), !name.hasPrefix(".") else { continue }
            let isList = name == listName
            guard isList || name.lowercased().hasSuffix(".epub") else { continue }
            files += 1
            bytes += entry.uncompressedSize
            guard files <= mostFiles, bytes <= mostBytes else { throw DemoError.importFailed("the pack is too large") }
            if isList {
                var data = Data()
                _ = try archive.extract(entry) { data.append($0) }
                list = try? JSONDecoder().decode(List.self, from: data)
            } else {
                _ = try archive.extract(entry, to: folder.appendingPathComponent(name))
            }
        }
        guard let list, !list.books.isEmpty else { throw DemoError.importFailed("the pack has no list of its books") }
        return list
    }
}
