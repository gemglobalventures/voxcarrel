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
    /// The first list's title when the readings are for someone else.
    public static func matchedTitle(for name: String) -> String { "Books you have, with readings to add for \(name)" }
    public static let personPicker = "For"
    public static let nothingNewTitle = "Already here, nothing to add"
    public static let notInLibraryTitle = "Not in your library"
    /// Said under the heading of the books the library does not have.
    public static let notInLibraryNote = "VoxCarrel keeps the books you have. These are left as they are."
    public static let leftOutTitle = "Left out"
    public static let nothingToDo = "Everything in this file is already here."
    /// Said when the file adds nothing to a book the library has, and has rows that are
    /// not in the library or are left out.
    public static let nothingToAdd = "Nothing in this file adds to a book you have."
    public static let noRows = "This file has no rows."

    /// The line said above the review when there is nothing to bring in; nil when there is.
    public static func nothingToBringIn(_ report: ReadingHistoryReport) -> String? {
        guard report.changesNothing else { return nil }
        let others = report.notInLibrary.count + report.notMatched.count + report.skipped.count
        if others == 0 { return report.nothingNew == 0 ? noRows : nothingToDo }
        return nothingToAdd
    }

    /// Whether the review lists its groups: when any of them has a line.
    public static func showsGroups(_ report: ReadingHistoryReport) -> Bool {
        !(report.matched.isEmpty && report.notInLibrary.isEmpty && report.notMatched.isEmpty && report.skipped.isEmpty)
    }
    public static let done = "Brought in. Edit ▸ Undo takes all of it back."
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
    /// Whose readings these are; nil for the owner.
    public private(set) var patronId: Int64?
    /// True while the review is being worked out again for the person just picked: the
    /// review shown is still the last person's, so it cannot be brought in.
    public private(set) var isReworking = false
    /// Whose review is shown; nil for the owner.
    @ObservationIgnored private var shownPatronId: Int64?

    /// Whether Bring In can be pressed: a review is shown, and it is the person's picked.
    public var canBringIn: Bool {
        guard case .review = stage else { return false }
        return !isReworking && patronId == shownPatronId
    }

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let worker: LibraryWorker
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var items: [ReadingHistoryItem] = []
    @ObservationIgnored private var unreadable: [Int] = []
    @ObservationIgnored private var readFrom: ReadingHistoryFile.Source?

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
            readFrom = read.source
            let report = try await worker.bringInReadingHistory(
                read.items, from: read.source, unreadable: read.unreadable, apply: false, for: patronId)
            guard model?.readingHistory === self else { return }
            shownPatronId = patronId
            stage = .review(report)
        } catch ReadingHistoryFile.Problem.notAList, ReadingHistoryFile.Problem.notAReadingHistory {
            guard model?.readingHistory === self else { return }
            stage = .failed(ReadingHistoryText.notAHistory)
        } catch {
            guard model?.readingHistory === self else { return }
            stage = .failed(UserMessage.text(for: error))
        }
    }

    /// Works the review out again for this person (nil is the owner). Only while reviewing.
    public func choose(patron id: Int64?) async {
        guard case .review = stage, let model, let readFrom, model.readingHistory === self, id != patronId else { return }
        patronId = id
        notice = nil
        isReworking = true
        do {
            let report = try await worker.bringInReadingHistory(
                items, from: readFrom, unreadable: unreadable, apply: false, for: id)
            guard model.readingHistory === self, patronId == id, case .review = stage else { return }
            shownPatronId = id
            stage = .review(report)
            isReworking = false
        } catch {
            guard model.readingHistory === self, patronId == id, case .review = stage else { return }
            // Back to the person whose review is shown, which may not be the one picked before.
            patronId = shownPatronId
            notice = UserMessage.text(for: error)
            isReworking = false
        }
    }

    /// Brings it in, as one operation.
    public func confirm() async {
        guard case .review(let shown) = stage, canBringIn, let model, model.readingHistory === self, let source
        else { return }
        stage = .working
        notice = nil
        let items = items, unreadable = unreadable, patronId = patronId
        var report = shown
        var problem: String?
        var applied = false
        await model.perform(ReadingHistoryText.working) { worker in
            applied = true
            do {
                report = try await worker.bringInReadingHistory(items, from: source, unreadable: unreadable, apply: true, for: patronId)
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
    }

    /// Closes the sheet. Not while the import is under way.
    public func cancel() {
        guard let model, model.readingHistory === self, stage != .working else { return }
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
