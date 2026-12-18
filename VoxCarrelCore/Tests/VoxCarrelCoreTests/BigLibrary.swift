import Foundation
@testable import VoxCarrelCore

/// A library the size a long-time listener has, for the tests that say how long
/// something takes: what runs once per book, per request or per keystroke must not
/// read all of it each time.
enum BigLibrary {
    static let books = 5_000
    static let filesEach = 10

    /// Fills `store` with `books` books of `filesEach` audio files each, filed as
    /// "Author n/Title n". Only the catalogue is written: the files are not made.
    @discardableResult
    static func fill(_ store: LibraryStore, books: Int = books, filesEach: Int = filesEach) throws -> [Book] {
        try store.insert((0..<books).map { index in
            let author = "Author \(index % 800)"
            let folder = "\(author)/Title \(index)"
            var book = Book(metadata: BookMetadata(title: "Title \(index)", authors: [author]))
            book.folderPath = folder
            let files = (0..<filesEach).map {
                BookFile(path: "\(folder)/Part \($0 + 1).mp3", format: .mp3, role: .audio, position: $0)
            }
            return (book, files)
        })
    }

    /// As `fill`, with the first `seriesCount` × `each` books in series of `each` books
    /// ("Series s", numbered 1 to `each`, ASIN "B0S<s>N<n>", the first one finished),
    /// and a stored list for each series naming two more books the library lacks.
    /// The rest have no series, so the lists' missing titles are looked for among them.
    @discardableResult
    static func fillWithSeries(_ f: LibraryFixture, seriesCount: Int = 500, each: Int = 6) throws -> [Book] {
        let books = try f.store.insert((0..<Self.books).map { index in
            let series = index / each
            let author = index < seriesCount * each ? "Series Author \(series)" : "Author \(index % 800)"
            var book = Book(metadata: BookMetadata(title: "Title \(index)", authors: [author]))
            if index < seriesCount * each {
                book.series = "Series \(series)"
                book.seriesNumber = "\(index % each + 1)"
                book.asin = "B0S\(series)N\(index % each + 1)"
                if index % each == 0 { book.readStatus = .finished }
            }
            book.folderPath = "\(author)/Title \(index)"
            return (book, [BookFile(path: "\(author)/Title \(index)/Part 1.mp3", format: .mp3, role: .audio, position: 0)])
        })
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for series in 0..<seriesCount {
            let editions = (1...(each + 2)).map { number in
                SeriesEdition(
                    id: "B0S\(series)N\(number)", title: number <= each ? "Title \(series * each + number - 1)" : "Lacked \(series) \(number)",
                    number: "\(number)", sort: Double(number), authors: ["Series Author \(series)"])
            }
            try f.service.saveSeriesList(
                AudibleSeriesList(ref: AudibleSeriesRef(id: "SER\(series)", title: "Series \(series)", number: nil, store: .uk), editions: editions),
                forSeries: "Series \(series)", now: now)
        }
        return books
    }
}
