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
}
