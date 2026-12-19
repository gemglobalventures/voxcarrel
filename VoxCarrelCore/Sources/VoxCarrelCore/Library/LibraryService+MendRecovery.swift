import BookMend
import Foundation

/// The record of a mend in progress, kept in the operation's undo folder from before the
/// first file is touched until the catalogue is written.
struct MendIntent: Codable, Equatable {
    static let fileName = "mend.json"
    static let currentVersion = 1

    struct File: Codable, Equatable {
        /// Where the file is: relative to the library, or whole for a file outside it.
        var path: String
        /// What undoes its mend, in the same folder: there once the mend is ready to take
        /// the file's place.
        var undoFile: String
    }

    var version = MendIntent.currentVersion
    /// The operation's: the one the journal has once the catalogue is written.
    var token: String
    var files: [File]
}

/// What putting right a mend that was cut short came to.
public struct MendRecovery: Equatable, Sendable {
    /// True when at least one file was put back as it was before the mend. Said once.
    public var filesPutBack = false
    /// The files that can never be put back as they were: each has changed since it was
    /// mended, or what would undo its mend is unusable. Left as they are. Said once.
    public var filesLeft: [URL] = []
    /// The files that could not be reached, or not be changed, now.
    public var unresolved: [URL] = []
    /// Why the library could not be put right, as a sentence; nil when it was, or there was
    /// nothing to put right. While this is set the record of the mend is kept, and
    /// operations are refused.
    public var problem: String?

    public init(filesPutBack: Bool = false, filesLeft: [URL] = [], unresolved: [URL] = [], problem: String? = nil) {
        self.filesPutBack = filesPutBack
        self.filesLeft = filesLeft
        self.unresolved = unresolved
        self.problem = problem
    }
}

/// A stage of a mend, for tests (`LibraryService.mendCheckpoint`).
enum MendCheckpoint: Equatable {
    /// The record is written; no file has been touched.
    case recorded
    /// This many files have been mended.
    case mended(Int)
    /// The catalogue is written; the record is still there.
    case committed
}

extension LibraryService {
    /// Where the record of a mend in progress is kept.
    func mendIntentURL(_ token: String) -> URL {
        undoFolder(token).appendingPathComponent(MendIntent.fileName)
    }

    /// True unless it is certain that no record of a mend is in this operation's undo folder.
    func holdsMendIntent(_ token: String) -> Bool {
        var info = stat()
        return lstat(mendIntentURL(token).path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR)
    }

    /// The operations whose mend was cut short: their tokens. One look at each operation
    /// the journal holds, of which there are few.
    private var interruptedMends: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: layout.undoFolder.path)) ?? []).sorted()
            .filter(holdsMendIntent)
    }

    /// True while the record of an interrupted mend of audio files is there: files may be
    /// mended that the catalogue does not know of, and every operation that changes the
    /// library is refused until `recoverInterruptedMend` (or the launch check, which calls
    /// it) has put things right.
    public var hasInterruptedMend: Bool { !interruptedMends.isEmpty }

    // MARK: The record

    /// Writes the record, and has it and the folders it is in on the disk before this returns.
    func writeMendIntent(_ intent: MendIntent) throws {
        try writeIntent(try JSONEncoder().encode(intent), named: MendIntent.fileName, in: undoFolder(intent.token))
        for folder in [layout.undoFolder, layout.hiddenFolder] {
            let descriptor = open(folder.path, O_RDONLY)
            guard descriptor >= 0 else { continue }
            if fcntl(descriptor, F_FULLFSYNC) != 0 { _ = fsync(descriptor) }
            close(descriptor)
        }
    }

    func removeMendIntent(token: String) {
        removeIntent(named: MendIntent.fileName, in: undoFolder(token))
    }

    // MARK: Putting an interrupted mend right

    /// Puts right a mend of audio files that was cut short by a crash or a loss of power.
    /// To be called when a library is opened, before anything else is done with it; the
    /// launch check (`reconcile`) calls it. Does nothing when no mend was interrupted.
    ///
    /// When the catalogue had been written the mend stands, and only its record is
    /// removed: the journal has the operation, and Undo puts it back. Otherwise the
    /// catalogue is as it was before, and every file that was mended is put back byte for
    /// byte, as Undo does it (`undoMend`). One that can never be put back is left as it is
    /// and named in `filesLeft`.
    ///
    /// If a file cannot be reached, or not be changed, now, the others are put back, the
    /// record is kept, and `unresolved` and `problem` say what is wrong: the next call
    /// tries again, and until one succeeds every operation that changes the library
    /// throws `LibraryError.mendInterrupted`.
    ///
    /// - Throws: Only when the journal cannot be read. Nothing has then been changed.
    @discardableResult
    public func recoverInterruptedMend() throws -> MendRecovery {
        let tokens = interruptedMends
        guard !tokens.isEmpty else { return MendRecovery() }
        struct Token: Decodable { var token: String }
        let recorded = Set(try store.batches().compactMap { batch in
            batch.snapshot.flatMap { try? JSONDecoder().decode(Token.self, from: $0) }?.token
        })
        var recovery = MendRecovery()
        for token in tokens {
            if recorded.contains(token) {
                removeMendIntent(token: token)
                continue
            }
            guard let data = try? Data(contentsOf: mendIntentURL(token)),
                  let intent = try? JSONDecoder().decode(MendIntent.self, from: data),
                  intent.version <= MendIntent.currentVersion, intent.token == token
            else {
                recovery.problem = recovery.problem
                    ?? "Mending audio files was interrupted, and the record of it cannot be read (\(mendIntentURL(token).path))"
                continue
            }
            var waiting = false
            for file in intent.files {
                var info = stat()
                // With nothing written to undo it, the file was never touched.
                if lstat(undoFolder(token).appendingPathComponent(file.undoFile).path, &info) != 0, errno == ENOENT { continue }
                let url = recordURL(file.path)
                do {
                    switch try undoMend(url, undoFile: file.undoFile, token: token) {
                    case .undone(let now):
                        if now { recovery.filesPutBack = true }
                        continue
                    case .left(.notThere):
                        // It may come back, and what would undo its mend is kept till then.
                        recovery.problem = recovery.problem ?? Self.mendNotPutBack(
                            url, "the file could not be found")
                    case .left:
                        recovery.filesLeft.append(url)
                        continue
                    }
                } catch {
                    recovery.problem = recovery.problem ?? Self.mendNotPutBack(url, Self.describeMend(error))
                }
                recovery.unresolved.append(url)
                waiting = true
            }
            guard !waiting else { continue }
            removeUndoData(token: token)
            // Should the folder have stayed, the record of work that is done must not.
            removeMendIntent(token: token)
        }
        return recovery
    }

    private static func mendNotPutBack(_ url: URL, _ reason: String) -> String {
        "Mending audio files was interrupted, and \"\(url.lastPathComponent)\" could not be put back as it was yet: \(reason)"
    }

    /// Gives up on putting right a mend that was cut short: for when
    /// `recoverInterruptedMend` cannot, and the owner would sooner keep the files as they
    /// are than leave the library refusing every change.
    ///
    /// Removes the record of the interrupted mend. No file is touched, and the catalogue
    /// is left as it is: a file that was mended stays mended, and Undo does not know of it.
    ///
    /// Does nothing when no mend is recorded as interrupted.
    /// - Throws: `LibraryError.mendInterrupted` when a record could not be removed.
    public func discardInterruptedMend() throws {
        for token in interruptedMends { removeMendIntent(token: token) }
        if hasInterruptedMend { throw LibraryError.mendInterrupted }
    }
}
