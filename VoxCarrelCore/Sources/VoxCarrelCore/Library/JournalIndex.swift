import Foundation

/// What each batch of the journal involves, read once: the books its undo data names,
/// and its moves by the name of the file moved and its folder. Kept while the journal holds the same
/// batches; a batch is never changed once written.
struct JournalIndex {
    /// The batches indexed, newest first.
    let stamps: [BatchStamp]
    /// By batch id, the books its undo data names.
    let books: [Int64: Set<Int64>]
    /// By the file's name (`name(_:)`), each end of each move, with its batch.
    let movesByName: [String: [(batch: Int64, path: String)]]

    init(stamps: [BatchStamp], batches: [OperationBatch]) {
        self.stamps = stamps
        var books: [Int64: Set<Int64>] = [:]
        var moves: [String: [(batch: Int64, path: String)]] = [:]
        for batch in batches {
            if let data = batch.snapshot, let snapshot = OperationSnapshot.usable(from: data) {
                var ids = Set(snapshot.books.map(\.bookId))
                ids.formUnion(snapshot.layoutChange?.books.map(\.bookId) ?? [])
                ids.formUnion(snapshot.merge?.removed.compactMap(\.book.id) ?? [])
                books[batch.id] = ids
            }
            for move in batch.moves {
                for path in [move.from, move.to] { moves[Self.name(path), default: []].append((batch.id, path)) }
            }
        }
        self.books = books
        self.movesByName = moves
    }

    /// A file's name as moves are found by: its folder's name and its own, however
    /// capitalised and however an accent is written. Many books name their files alike
    /// ("Part 1.mp3"); few name their folders alike as well. Two paths that are the same
    /// file have the same, unless a link stands in for the file or its folder.
    static func name(_ path: String) -> String {
        path.split(separator: "/").suffix(2).joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
    }
}
