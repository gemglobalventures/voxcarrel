import Foundation
import Observation
import VoxCarrelCore

/// Every sentence said about finding covers.
public enum FindCoversText {
    public static let buttonTitle = "Find Covers…"
    public static let stopTitle = "Stop"
    /// Said beside the button: what is sent, and to whom. The two sources are those a
    /// lookup asks by default (`LibraryWorker.coverSources`).
    public static let beside = "Looks each book up by title, author and ISBN at Open Library and Audible. Nothing else is sent."

    /// "Looking for covers: 12 of 40, 9 found"
    public static func running(done: Int, of total: Int, found: Int) -> String {
        "Looking for covers: \(done) of \(total), \(found) found"
    }

    /// "9 covers found. 31 books keep their drawn cover."
    public static func finished(found: Int, of total: Int) -> String {
        let kept = total - found
        return "\(found) \(found == 1 ? "cover" : "covers") found. "
            + "\(kept) \(kept == 1 ? "book keeps its" : "books keep their") drawn cover."
    }
}

/// Looks up covers for books that have none, one book at a time, and keeps what it finds.
/// Nothing is asked of anyone until `start`, which only a click makes. A book that has a
/// cover is never asked about, and a cover is stored only where there is none
/// (`LibraryWorker.setCoverIfNone`).
@MainActor @Observable
public final class FindCoversSession {
    public enum Phase: Equatable {
        case ready, running, finished
    }

    public private(set) var phase = Phase.ready
    /// How many books have been looked up, of how many, and how many covers were found.
    public private(set) var progress: (done: Int, of: Int, found: Int) = (0, 0, 0)

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let bookIds: [Int64]
    @ObservationIgnored private let lookup: @Sendable (BookRow) async -> CoverImage?
    @ObservationIgnored private var wasStopped = false

    /// `lookup`: what finds the cover of one book; the real one asks the network, so tests
    /// give their own.
    init(model: AppModel, bookIds: [Int64], lookup: @escaping @Sendable (BookRow) async -> CoverImage?) {
        self.model = model
        self.bookIds = bookIds
        self.lookup = lookup
    }

    /// Looks the books that have no cover up, one at a time, and keeps each cover found.
    public func start() async {
        guard phase == .ready, let worker = model?.worker else { return }
        phase = .running
        let rows = ((try? await worker.rows(forBookIds: bookIds)) ?? []).filter { $0.coverURL == nil }
        progress = (0, rows.count, 0)
        for row in rows {
            if wasStopped || Task.isCancelled { break }
            if let cover = await lookup(row), (try? await worker.setCoverIfNone(cover, for: row.id)) == true {
                progress.found += 1
            }
            progress.done += 1
        }
        phase = .finished
        await model?.reloadAll()
    }

    /// Stops after the book being looked up; what was found is kept.
    public func stop() {
        guard phase == .running else { return }
        wasStopped = true
    }

    public var canStop: Bool {
        phase == .running && !wasStopped
    }

    /// While running, and after: the sentence for it; nil before.
    public var text: String? {
        switch phase {
        case .ready: nil
        case .running: FindCoversText.running(done: progress.done, of: progress.of, found: progress.found)
        case .finished: FindCoversText.finished(found: progress.found, of: progress.of)
        }
    }
}

extension AppModel {
    /// A session that looks covers up for these books: over the network, unless `lookup`
    /// is given (tests give one). Nothing is asked until it is started.
    func makeFindCovers(
        for bookIds: [Int64], lookup: (@Sendable (BookRow) async -> CoverImage?)? = nil
    ) -> FindCoversSession? {
        guard let worker else { return nil }
        return FindCoversSession(model: self, bookIds: bookIds, lookup: lookup ?? { await worker.foundCover(for: $0) })
    }

    /// The books of the list shown that have no cover, when it is one of the two lists of
    /// books that are not owned; empty for any other list.
    public var booksToFindCoversFor: [Int64] {
        guard sidebarSelection.listsBooksWithoutFiles else { return [] }
        return rows.filter { $0.coverURL == nil && !$0.isMissing }.map(\.id)
    }

    /// Looks covers up for the books of the list shown that have none. Only the click on
    /// the button calls this.
    public func beginFindCoversForList() async {
        guard findCovers?.phase != .running, let session = makeFindCovers(for: booksToFindCoversFor) else { return }
        findCovers = session
        await session.start()
    }
}
