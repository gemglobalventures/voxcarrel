import BookMend
import Foundation

/// The record of a mend in progress, kept in the operation's undo folder from before the
/// first file is touched until the catalogue is written.
struct MendIntent: Codable, Equatable {
    static let fileName = "mend.json"
    static let currentVersion = 1

    struct File: Codable, Equatable {
        /// Where the file is, relative to the library: none outside it is ever mended.
        var path: String
        /// What undoes its mend, in the same folder: there once the mend is ready to take
        /// the file's place.
        var undoFile: String
        /// Its size and date before the first file was touched.
        var size: Int64?
        var modified: Double?
    }

    /// A folder with files that are to be mended.
    struct Folder: Codable, Equatable {
        /// Relative to the library.
        var path: String
        /// The working copies of BookMend's that were in it already: not this mend's.
        var copies: [String]
        /// The audio files that were in it, but for hidden ones. Without them nothing is
        /// cleared away there.
        var audio: [String]?
    }

    var version = MendIntent.currentVersion
    /// The operation's: the one the journal has once the catalogue is written.
    var token: String
    var files: [File]
    /// Those whose names could be read. Nothing is cleared away in any other.
    var folders: [Folder]?
}

/// What putting right a mend that was cut short came to.
public struct MendRecovery: Equatable, Sendable {
    /// True when at least one file was put back as it was before the mend. Said once.
    public var filesPutBack = false
    /// The files that can never be put back as they were: each has changed since it was
    /// mended, what would undo its mend is gone or unusable, or the record names a place
    /// outside the library. Left as they are. Said once.
    public var filesLeft: [URL] = []
    /// The files that could not be reached, or not be changed, now.
    public var unresolved: [URL] = []
    /// Why the library could not be put right, as a sentence; nil when it was, or there was
    /// nothing to put right. While this is set the record of the mend is kept, and
    /// operations are refused.
    public var problem: String?
    /// How many working copies of the interrupted mend were deleted, for want of a Trash.
    public var removedCopies = 0
    /// How many were moved to the Trash.
    public var copiesTrashed = 0
    /// Those that were left, as one may be the only copy of a file.
    public var copiesLeft: [URL] = []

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

    /// True unless it is certain that no record of a mend is in this operation's undo folder:
    /// for whoever is about to remove that folder (`discardUndoData`).
    func holdsMendIntent(_ token: String) -> Bool {
        var info = stat()
        return lstat(mendIntentURL(token).path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR)
    }

    /// The operations whose mend was cut short: their tokens. One look at each operation
    /// the journal holds, of which there are few. Only a record that is seen counts: a
    /// folder that cannot be searched is no sign of a mend.
    private var interruptedMends: [String] {
        let seen = seenMendIntents
        guard !seen.isEmpty else { return [] }
        let settled = settledMends
        return seen.filter { !settled.contains($0) }
    }

    private var seenMendIntents: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: layout.undoFolder.path)) ?? []).sorted().filter {
            var info = stat()
            return lstat(mendIntentURL($0).path, &info) == 0
        }
    }

    /// The interrupted mends that were put right, or given up on, and whose record could
    /// not be removed.
    var settledMends: Set<String> {
        Set(((try? store.note(Self.settledMendsNote)) ?? nil)?.split(separator: " ").map(String.init) ?? [])
    }

    private static let settledMendsNote = "settledMends"

    /// Removes the record of a mend that is done with. Where it cannot be removed (its
    /// folder is not to be written to, say) the catalogue notes that it counts no longer.
    private func settleMend(token: String) throws {
        removeMendIntent(token: token)
        let seen = seenMendIntents
        guard seen.contains(token) else { return }
        let settled = settledMends.union([token]).intersection(seen)
        try store.setNote(Self.settledMendsNote, to: settled.sorted().joined(separator: " "))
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

    /// Notes that the mend comes to a file now, and has that on the disk before this returns.
    /// One line for each file, beside the record and removed with it.
    func noteMendBegun(_ undoFile: String, token: String) throws {
        let folder = undoFolder(token)
        let line = Array((undoFile + "\n").utf8)
        let descriptor = open(mendBegunURL(token).path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard write(descriptor, line, line.count) == line.count,
              fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // And the folder's own entry for it.
        let above = open(folder.path, O_RDONLY)
        if above >= 0 {
            _ = fsync(above)
            close(above)
        }
    }

    private func mendBegunURL(_ token: String) -> URL {
        undoFolder(token).appendingPathComponent(MendIntent.fileName + ".begun")
    }

    /// The undo files of those the mend came to; nil when that cannot be read.
    private func begunMends(_ token: String) -> Set<String>? {
        do {
            let text = String(decoding: try Data(contentsOf: mendBegunURL(token)), as: UTF8.self)
            return Set(text.split(separator: "\n").map(String.init))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
    }

    func removeMendIntent(token: String) {
        removeIntent(named: MendIntent.fileName, in: undoFolder(token))
    }

    /// Ends a mend that left nothing to undo. The record goes first: without it what is
    /// left of the undo data means nothing, while a record whose undo files are gone
    /// would name files as mended.
    func removeMendData(token: String) {
        removeMendIntent(token: token)
        removeUndoData(token: token)
    }

    /// The folders of `files`, each looked at once, with the working copies and the audio
    /// files in them now.
    func mendFolders(of files: [MendIntent.File]) -> [MendIntent.Folder] {
        Set(files.map { Self.folderPath($0.path) }).sorted().compactMap { path in
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: recordURL(path, isDirectory: true).path) else { return nil }
            return .init(
                path: path, copies: names.filter(Self.isBookMendCopy),
                audio: names.filter {
                    !$0.hasPrefix(".") && FileFormat(url: URL(fileURLWithPath: $0, isDirectory: false))?.defaultRole == .audio
                })
        }
    }

    private static func folderPath(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    /// Whether a recorded path is a place inside the library once every link on the way is
    /// followed. A whole path never is: a file inside is recorded by its place there. True
    /// too where that cannot be told now: nothing there can be read or changed either.
    func isInsideLibrary(_ path: String) -> Bool {
        let parts = (path as NSString).pathComponents
        guard !parts.isEmpty, !path.hasPrefix("/"), !parts.contains(".."), !path.utf8.contains(0) else { return false }
        func real(_ url: URL) -> String? {
            guard let found = realpath(url.path, nil) else { return nil }
            defer { free(found) }
            return String(cString: found)
        }
        guard let root = real(layout.root) else { return true }
        // What is not there is judged by the nearest folder above it that is.
        var url = recordURL(path)
        for _ in parts {
            if let place = real(url) { return place.hasPrefix(root + "/") }
            guard errno == ENOENT || errno == ENOTDIR else { return true }
            url.deleteLastPathComponent()
        }
        return true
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
    /// and named in `filesLeft`. So is one the record places outside the library, which no
    /// mend touches: it is not looked at.
    ///
    /// Once every file is dealt with the working copies the mend left go too, but only where
    /// none of them can be the only copy of a file (`clearCopies`).
    ///
    /// If a file cannot be reached, or not be changed, now, the others are put back, the
    /// record is kept, and `unresolved` and `problem` say what is wrong: the next call
    /// tries again, and until one succeeds every operation that changes the library
    /// throws `LibraryError.mendInterrupted`.
    ///
    /// - Throws: Only when the catalogue cannot be read or written.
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
                try settleMend(token: token)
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
            var inside: [MendIntent.File] = [], whole: [MendIntent.File] = []
            let begun = begunMends(token)
            for file in intent.files {
                let url = recordURL(file.path)
                guard isInsideLibrary(file.path) else {
                    recovery.filesLeft.append(url)
                    continue
                }
                inside.append(file)
                var info = stat()
                if Self.isUndoFileName(file.undoFile),
                   lstat(undoFolder(token).appendingPathComponent(file.undoFile).path, &info) != 0, errno == ENOENT {
                    // With nothing written to undo it, the file was never touched; but
                    // what was written can have gone. One the mend never came to was
                    // changed by something else.
                    if isNoted(file, at: url) {
                        whole.append(file)
                    } else if file.size != nil, begun?.contains(file.undoFile) ?? true, QuickFileStamp(of: url) != nil {
                        recovery.filesLeft.append(url)
                    }
                    continue
                }
                do {
                    switch try undoMend(url, undoFile: file.undoFile, token: token) {
                    case .undone(let now):
                        if now { recovery.filesPutBack = true }
                        whole.append(file)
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
            clearCopies(of: intent, inside: inside, whole: whole, into: &recovery)
            // The record first, as in `removeMendData`.
            try settleMend(token: token)
            removeUndoData(token: token)
        }
        return recovery
    }

    /// Whether the file at its name is the one that was there before the mend.
    private func isNoted(_ file: MendIntent.File, at url: URL) -> Bool {
        var info = stat()
        guard let size = file.size, let modified = file.modified,
              lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG
        else { return false }
        return QuickFileStamp(of: url)?.isSame(size: size, modified: modified) ?? false
    }

    /// Clears away the working copies an interrupted mend made: to the Trash, or for good
    /// where the volume has none. `inside`: the files of the record that are in the library.
    ///
    /// A copy does not say which file it was made from, and it can be that file's only copy:
    /// BookMend leaves one when it could not give a file its name, and may have been at work
    /// on other files of the folder since. So those of one type in one folder go only where
    /// every file of that type the mend was to touch there is in `whole`, and every other
    /// one that was there when the mend began, or that the catalogue has there, still is.
    /// The rest are left, and named in `copiesLeft`. One that was there before the mend is
    /// not this mend's. The record has their names, as a copy can bear the dates of the file
    /// it was made from.
    private func clearCopies(
        of intent: MendIntent, inside: [MendIntent.File], whole: [MendIntent.File], into recovery: inout MendRecovery
    ) {
        func type(_ name: String) -> String {
            let named = name.hasSuffix(".rebuild") ? (name as NSString).deletingPathExtension : name
            return (named as NSString).pathExtension.lowercased()
        }
        let wholePaths = Set(whole.map(\.path))
        let files = Dictionary(grouping: inside) { Self.folderPath($0.path) }
        // Read once, and only when there is a copy to clear.
        var catalogued: [String: [URL]]??
        let root = Self.comparablePath(layout.root).precomposedStringWithCanonicalMapping
        for folder in intent.folders ?? [] {
            guard let here = files[folder.path] else { continue }
            let url = recordURL(folder.path, isDirectory: true), before = Set(folder.copies)
            let types = Set(here.map { type($0.path) })
            let copies = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted().filter {
                Self.isBookMendCopy($0) && !before.contains($0)
                    && types.contains(type($0))
            }
            guard !copies.isEmpty else { continue }
            let known = catalogued ?? (try? cataloguedAudio(in: files.keys, root: root))
            catalogued = .some(known)
            var kept = Set(here.filter { !wholePaths.contains($0.path) }.map { type($0.path) })
            if let audio = folder.audio, let known {
                let others = audio.map { url.appendingPathComponent($0, isDirectory: false) }
                    + (known[Self.folderKey(folder.path, in: root)] ?? [])
                let gone = others.filter { file in
                    willAskDisk?(file.path)
                    return !Self.isFile(at: file)
                }
                kept.formUnion(gone.map { type($0.lastPathComponent) })
            } else {
                kept = types
            }
            for name in copies {
                let copy = url.appendingPathComponent(name, isDirectory: false)
                guard !kept.contains(type(name)), Self.isFile(at: copy) else {
                    recovery.copiesLeft.append(copy)
                    continue
                }
                do {
                    try trashItem(copy)
                    recovery.copiesTrashed += 1
                } catch CocoaError.featureUnsupported {
                    // The volume has no Trash.
                    if unlink(copy.path) == 0 { recovery.removedCopies += 1 } else { recovery.copiesLeft.append(copy) }
                } catch {
                    recovery.copiesLeft.append(copy)
                }
            }
        }
    }

    /// Whether a file, and not a link or a folder, is at a place.
    static func isFile(at url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// The audio files the catalogue has in these folders, of every book, by the folder they
    /// are in. The disk is asked nothing of any other: a library can have thousands, and on a
    /// network drive each question is a wait.
    private func cataloguedAudio(in folders: some Sequence<String>, root: String) throws -> [String: [URL]] {
        let wanted = Set(folders.map { Self.folderKey($0, in: root) })
        let names = Set(wanted.map { ($0 as NSString).lastPathComponent })
        var found: [String: [URL]] = [:]
        var outside: [String: String] = [:]
        for path in try store.audioFilePaths() {
            let folder = Self.folderPath(path)
            var key = Self.folderKey(folder, in: root)
            if path.hasPrefix("/") {
                // A file recorded by its whole path may be in the library all the same, by way
                // of a link above its folder: only one whose folder has the name of one of
                // these is asked about. One on a drive that does not answer is not.
                let name = (folder as NSString).lastPathComponent.lowercased().precomposedStringWithCanonicalMapping
                guard names.contains(name) else { continue }
                if outside[folder] == nil {
                    willAskDisk?(folder)
                    let place = URL(fileURLWithPath: folder, isDirectory: true)
                    outside[folder] = DriveProbe.shared.answers(place) ? Self.comparablePath(place) : folder
                }
                key = (outside[folder] ?? folder).precomposedStringWithCanonicalMapping
            }
            if wanted.contains(key) { found[key, default: []].append(recordURL(path)) }
        }
        return found
    }

    /// A folder of the library as one string, however its name is spelt.
    private static func folderKey(_ path: String, in root: String) -> String {
        let place = path.lowercased().precomposedStringWithCanonicalMapping
        return path.isEmpty ? root : root + "/" + place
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
    /// Does nothing when no mend is recorded as interrupted. A record that cannot be
    /// removed counts no longer all the same (`settleMend`).
    /// - Throws: Only when the catalogue cannot be written.
    public func discardInterruptedMend() throws {
        for token in interruptedMends { try settleMend(token: token) }
    }
}
