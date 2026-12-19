import BookMend
import Foundation

/// What mending the index, the length and the chapters of one file would do, with nothing changed.
public struct MendPlan: Equatable, Sendable {
    /// The faults that would be put right.
    public var mendable: Set<FileFault> = []
    /// Those that are there and would be left, each with why, in plain words. A fault can be
    /// here and in `mendable` too, when only one of two chapter lists can be mended.
    public var refused: [FileFault: String] = [:]
    /// Whether one of the file's chapter lists would be left as it is while the other is
    /// written: a player that reads that one goes on showing its chapters.
    public var leavesChapterList: Bool {
        let faults: [FileFault] = [.chaptersDisagree, .chaptersBroken]
        return faults.contains(where: mendable.contains) && faults.contains { refused[$0] != nil }
    }

    public init() {}
}

extension LibraryService {
    /// What `mendAudio` would do about how a file is put together. Only its index is read.
    ///
    /// - Throws: When the file could not be read now.
    public func mendPlan(fileId: Int64) throws -> MendPlan {
        var plan = MendPlan()
        guard let url = try structureToMend(fileId) else {
            for fault in FileFault.allCases where fault.isAudioStructure { plan.refused[fault] = MendReason.keptOutside }
            return plan
        }
        let outcome: MendOutcome
        do {
            outcome = try Mender.mend(url, only: [.index, .length, .chapters], dryRun: true, undoFile: Self.noUndoFile())
        } catch where !Self.isReadFailure(error) {
            for fault in FileFault.allCases where fault.isAudioStructure {
                plan.refused[fault] = AudioFaults.notMendedForReasonUnknown
            }
            return plan
        }
        plan.mendable = Set(outcome.mended.compactMap { FileFault(rawValue: $0.rawValue) })
        for (fault, why) in outcome.refused {
            let plain = AudioFaults.plainStructureRefusal(why)
            // Said of the whole file.
            let faults = fault == .notHandled
                ? FileFault.allCases.filter(\.isAudioStructure) : [FileFault(rawValue: fault.rawValue)].compactMap { $0 }
            for fault in faults where plan.refused[fault] == nil { plan.refused[fault] = plain }
        }
        return plan
    }

    /// The chapters a mend of a file's chapters would write; nil when there are none to write.
    ///
    /// - Throws: When the file could not be read now, or makes no sense.
    public func plannedChapters(fileId: Int64) throws -> [Chapter]? {
        guard let url = try structureToMend(fileId) else { return nil }
        do {
            return try Mender.plannedChapters(for: url)?.map { Chapter(start: $0.start, title: $0.title) }
        } catch {
            throw Self.plainMendError(error)
        }
    }

    /// Where a file is whose structure may be mended; nil for one that is not VoxCarrel's to change.
    private func structureToMend(_ fileId: Int64) throws -> URL? {
        guard let file = try store.file(id: fileId), let bookId = file.bookId else { throw LibraryError.fileNotFound(fileId) }
        guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
        let url = store.url(for: file)
        return book.keptOutside || !isInsideLibrary(recordPath(url)) ? nil : url
    }

    /// A name that is not there, for a dry run: without one BookMend looks for an undo file beside the book.
    static func noUndoFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("voxcarrel-\(UUID().uuidString).bookmend-undo.json")
    }

    /// Whether an error says that a file could not be read now, and nothing of the file itself.
    public static func saysNotReadNow(_ error: Error) -> Bool { isReadFailure(error) }
}
