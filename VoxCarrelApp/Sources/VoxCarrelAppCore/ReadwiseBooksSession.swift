import Foundation
import Observation
import VoxCarrelCore

/// Bringing in Readwise Books: read from Readwise, shown as what would change, then
/// brought in as one operation that Undo takes back whole. Nothing changes until `confirm`.
@MainActor @Observable
public final class ReadwiseBooksSession {
    public enum Stage: Equatable {
        case reading
        case review(ReadwiseBooksReport)
        case working
        case done
        case failed(ReadwiseBooksProblem)
    }

    public private(set) var stage = Stage.reading
    /// Said under the review when something could not be done just then.
    public private(set) var notice: String?
    /// True while the review is being worked out again after an answer.
    public private(set) var isReworking = false

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let worker: LibraryWorker
    /// What Readwise answered: an answer of the owner's does not have it asked again.
    @ObservationIgnored private var read: ReadwiseBooksRead?
    /// By Readwise's book id: the book here, or nil to leave it out.
    @ObservationIgnored private var answers: [String: Int64?] = [:]
    /// The reading that is running, or the last that ran. Tests wait for it.
    @ObservationIgnored var reading: Task<Void, Never>?

    init(model: AppModel, worker: LibraryWorker) {
        self.model = model
        self.worker = worker
    }

    private var isOpen: Bool { model?.readwiseBooks === self }

    public var canBringIn: Bool {
        guard case .review(let report) = stage else { return false }
        return !isReworking && !report.changesNothing
    }

    func start() {
        guard let model else { return }
        stage = .reading
        notice = nil
        guard model.isReadwiseConnected else {
            stage = .failed(.notConnected)
            return
        }
        let worker = worker, transport = model.audibleTransport, wait = model.readwiseWait
        reading = Task { [weak self, weak model] in
            do {
                guard let read = try await model?.readingReadwise({ key in
                    try await ReadwiseBooksReader.read(key: key, transport: transport, wait: wait)
                }) else { return }
                guard let self, self.isOpen, !Task.isCancelled else { return }
                var report = try await worker.bringInReadwiseBooks(read, answers: self.answers, apply: false)
                guard self.isOpen, !Task.isCancelled else { return }
                // With nothing to bring in there is nothing to confirm: what was matched is
                // kept now, so that a reading taken away here later stays away.
                if report.changesNothing {
                    report = try await worker.bringInReadwiseBooks(read, answers: self.answers, apply: true)
                    guard self.isOpen, !Task.isCancelled else { return }
                }
                self.read = read
                self.stage = .review(report)
            } catch {
                guard !Task.isCancelled else { return }
                let problem: ReadwiseBooksProblem = switch error as? ReadwiseError {
                case .refused: model?.hasReadwiseToken == true ? .tokenRefused : .signedOut
                case .noBooks: .noBooks
                case .notReachable: .notReachable
                case .busy: .busy
                case .unreadable: .unreadable
                case nil: .other(UserMessage.text(for: error))
                }
                guard let self, self.isOpen else { return }
                self.stage = .failed(problem)
            }
        }
    }

    /// Asks Readwise again, in the same sheet.
    public func retry() {
        guard case .failed = stage, isOpen else { return }
        start()
    }

    /// Signs in from the sheet, then reads.
    public func signIn() async {
        guard case .failed = stage, isOpen, let model else { return }
        await model.connectReadwise()
        guard isOpen, case .failed = stage else { return }
        if model.isReadwiseConnected { start() }
    }

    /// Says which book here one there is (nil leaves it out), and works the review out
    /// again. Kept only when it is brought in.
    public func choose(_ bookId: Int64?, for readwiseId: String) async {
        guard case .review = stage, !isReworking, isOpen, let read else { return }
        var wanted = answers
        wanted.updateValue(bookId, forKey: readwiseId)
        notice = nil
        isReworking = true
        defer { isReworking = false }
        do {
            let report = try await worker.bringInReadwiseBooks(read, answers: wanted, apply: false)
            guard isOpen, case .review = stage else { return }
            answers = wanted
            stage = .review(report)
        } catch {
            notice = UserMessage.text(for: error)
        }
    }

    /// Brings it in, as one operation.
    public func confirm() async {
        guard case .review(let shown) = stage, canBringIn, isOpen, let model, let read else { return }
        stage = .working
        notice = nil
        let answers = answers
        var problem: String?
        var applied = false
        await model.perform(ReadwiseText.working) { worker in
            applied = true
            do {
                _ = try await worker.bringInReadwiseBooks(read, answers: answers, apply: true)
                model.noteReadwiseBooksBroughtIn()
            } catch {
                problem = UserMessage.text(for: error)
            }
        }
        guard isOpen else { return }
        if !applied {
            // The operation was refused, so nothing was changed: back to the review.
            notice = ReadingHistoryText.busy
            stage = .review(shown)
            return
        }
        stage = problem.map { .failed(.other($0)) } ?? .done
    }

    /// Closes the sheet. Not while it is being brought in.
    public func cancel() {
        guard let model, isOpen, stage != .working else { return }
        reading?.cancel()
        model.readwiseBooks = nil
        model.cancelReadwiseConnect()
    }
}

extension AppModel {
    /// Whether Bring In From Readwise Books can be opened now. With no account connected it
    /// opens all the same, and offers to sign in.
    public var canBringInReadwiseBooks: Bool {
        canBringInHeldList && windowSheet(progressDue: false) == nil && !readwiseIsConnecting
    }

    /// Opens the sheet and reads from Readwise. Nothing is changed until it is confirmed.
    public func beginReadwiseBooks() {
        guard canBringInReadwiseBooks, let worker else { return }
        let session = ReadwiseBooksSession(model: self, worker: worker)
        readwiseBooks = session
        session.start()
    }
}

/// The time spent with one book, as the inspector says it.
public struct BookTimeSpent: Equatable, Sendable {
    /// "7 h 40 min in 11 sessions".
    public var total: String
    /// "21 November to 3 December, from Readwise Books".
    public var when: String
}

extension AppModel {
    /// The time spent with the one inspected book; nil when it has no sessions.
    public var timeSpentOnSelected: BookTimeSpent? {
        guard case .one(let detail, _) = inspecting,
              let first = detail.sessions.map(\.start).min(), let last = detail.sessions.map(\.end).max()
        else { return nil }
        let from = ReadwiseBooksReport.dayText(first), to = ReadwiseBooksReport.dayText(last)
        return BookTimeSpent(
            total: ReadwiseText.timeSpent(seconds: detail.sessions.reduce(0) { $0 + $1.seconds }, sessions: detail.sessions.count),
            when: (from == to ? from : "\(from) to \(to)") + ", from Readwise Books")
    }
}
