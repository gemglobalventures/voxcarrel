import Foundation
import Observation
import VoxCarrelCore

/// Every sentence said about bringing in a reading history.
public enum ReadingHistoryText {
    public static let menuTitle = "Import Reading History…"
    public static let panelMessage = "Choose the file you exported from Goodreads or StoryGraph. It is only read; nothing is sent anywhere."
    public static let heading = "Bring In Reading History"
    public static let reading = "Reading the file and working out what would change…"
    public static let working = "Bringing in the reading history…"
    public static let matchedTitle = "Books you have, with dates or ratings to add"
    public static let readNotOwnedTitle = "Read, not owned"
    public static let wishListTitle = "Wish list"
    public static let nothingNewTitle = "Already here, nothing to add"
    public static let leftOutTitle = "Left out"
    public static let nothingToDo = "Everything in this file is already here."
    public static let brought = "Brought in. Edit ▸ Undo takes all of it back."
    /// Said after bringing in books without files: where they went.
    public static let whereTheyAre =
        "Your books without files are under Read, Not Owned and Wish List. View ▸ Show Books Without Files lists them in All Books too."

    /// What is said once it has been brought in; where the books without files went, when
    /// some came in.
    public static func done(_ report: ReadingHistoryReport) -> String {
        report.newRead.isEmpty && report.newWished.isEmpty ? brought : brought + " " + whereTheyAre
    }
    public static let cancelTitle = "Cancel"
    public static let bringInTitle = "Bring In"
    public static let doneTitle = "Done"
    public static let busy = "VoxCarrel is busy with something else. Try again in a moment."
    public static let notAHistory = "That file is not a reading history. Export one from Goodreads or StoryGraph."
}

/// The import of a Goodreads or StoryGraph export: read, shown as what would change,
/// then brought in as one operation that Undo takes back whole. Nothing changes until
/// `confirm`.
@MainActor @Observable
public final class ReadingHistorySession {
    public enum Stage: Equatable {
        case reading
        case review(ReadingHistoryReport)
        case working
        case done(ReadingHistoryReport)
        case failed(String)
    }

    public private(set) var stage = Stage.reading
    /// Said under the review when Bring In could not begin because something else was going on.
    public private(set) var notice: String?
    /// Which service the file came from; nil when it is from neither.
    public let source: ReadingHistoryFile.Source?
    /// After bringing in: the books it just added that have no cover. Nothing is looked up
    /// for them until the button is clicked.
    public private(set) var coverBooks: [Int64] = []
    /// The look for their covers, once the button has been clicked.
    public private(set) var findCovers: FindCoversSession?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let worker: LibraryWorker
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var items: [ReadingHistoryItem] = []
    @ObservationIgnored private var unreadable: [Int] = []

    init(model: AppModel, worker: LibraryWorker, file: URL, source: ReadingHistoryFile.Source?) {
        self.model = model
        self.worker = worker
        self.file = file
        self.source = source
    }

    /// Reads the file and works out what bringing it in would do. Nothing is changed.
    func start() async {
        do {
            let read = try await worker.readingHistory(inFile: file)
            items = read.items
            unreadable = read.unreadable
            let report = try await worker.bringInReadingHistory(
                read.items, from: read.source, unreadable: read.unreadable, apply: false)
            guard model?.readingHistory === self else { return }
            stage = .review(report)
        } catch ReadingHistoryFile.Problem.notAList, ReadingHistoryFile.Problem.notAReadingHistory {
            guard model?.readingHistory === self else { return }
            stage = .failed(ReadingHistoryText.notAHistory)
        } catch {
            guard model?.readingHistory === self else { return }
            stage = .failed(UserMessage.text(for: error))
        }
    }

    /// Brings it in, as one operation.
    public func confirm() async {
        guard case .review(let shown) = stage, let model, model.readingHistory === self, let source else { return }
        stage = .working
        notice = nil
        let items = items, unreadable = unreadable
        var report = shown
        var problem: String?
        var applied = false
        await model.perform(ReadingHistoryText.working) { worker in
            applied = true
            do {
                report = try await worker.bringInReadingHistory(items, from: source, unreadable: unreadable, apply: true)
            } catch {
                problem = UserMessage.text(for: error)
            }
        }
        guard model.readingHistory === self else { return }
        if !applied {
            // The operation was refused, so nothing was changed: back to the review.
            notice = ReadingHistoryText.busy
            stage = .review(shown)
            return
        }
        stage = problem.map(Stage.failed) ?? .done(report)
        if problem == nil { coverBooks = await booksJustAdded(in: report) }
    }

    /// The books of the two lists whose title and authors a line of the report that brought
    /// a book in gives, and that have no cover.
    private func booksJustAdded(in report: ReadingHistoryReport) async -> [Int64] {
        let added = Set((report.newRead + report.newWished).map { Self.key($0.title, $0.authors) })
        guard !added.isEmpty else { return [] }
        var found: [Int64] = []
        for list in [SidebarItem.readNotOwned, .wishList] {
            for row in (try? await worker.rows(for: list, search: "")) ?? [] where row.coverURL == nil {
                if added.contains(Self.key(row.book.title, row.book.authors)) { found.append(row.id) }
            }
        }
        return found
    }

    private static func key(_ title: String, _ authors: [String]) -> String {
        ([title] + authors).joined(separator: "\u{1F}")
    }

    /// Looks for the covers of the books just added. Only the click on the button calls this.
    public func findCoversOfAddedBooks() async {
        guard findCovers == nil, !coverBooks.isEmpty, let model, model.readingHistory === self,
              let session = model.makeFindCovers(for: coverBooks)
        else { return }
        findCovers = session
        await session.start()
    }

    /// Closes the sheet. Not while the import is under way.
    public func cancel() {
        guard let model, model.readingHistory === self, stage != .working else { return }
        findCovers?.stop()
        model.readingHistory = nil
    }
}

extension AppModel {
    /// Opens the sheet for a file and has it read; the caller finishes by starting it.
    func openReadingHistory(_ file: URL) -> ReadingHistorySession? {
        guard canBringInHeldList, let worker else { return nil }
        let source = (try? Data(contentsOf: file)).flatMap { ReadingHistoryFile.source(of: $0) }
        let session = ReadingHistorySession(model: self, worker: worker, file: file, source: source)
        readingHistory = session
        return session
    }

    /// Reads a Goodreads or StoryGraph export and shows what bringing it in would
    /// change. Nothing is changed until the sheet is confirmed.
    public func beginReadingHistory(fromFile url: URL) async {
        await openReadingHistory(url)?.start()
    }
}
