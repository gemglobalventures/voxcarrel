import BookMend
import Foundation

/// BookMend's findings as Check Files keeps them.
public enum AudioFaults {
    /// What is wrong with how an M4B or M4A is put together: its index, the length it
    /// states and its chapter lists. Nothing is decoded. An MP3 has none of these.
    ///
    /// A file BookMend cannot make sense of gives nothing, as the other readers of
    /// Check Files already say that it is bad.
    /// - Throws: When the file could not be read now.
    public static func quick(_ url: URL) throws -> [FileFinding] {
        guard [.m4b, .m4a].contains(FileFormat(url: url)) else { return [] }
        do {
            return fileFindings(try QuickCheck.findings(for: url))
        } catch is MP4Error {
            return []
        } catch is MP3Error {
            return []
        }
    }

    /// What is wrong with how the files of one book fit together as its parts: `files`
    /// in their order by name, all below `root`. An MP3 among them is read through.
    ///
    /// - Throws: When a file could not be read now.
    static func parts(root: URL, files: [URL]) throws -> [FileFinding] {
        let found: [BookMend.Finding]
        do {
            found = try Parts.findings(for: BookMend.Book(root: root, files: files))
        } catch let error as PartsError {
            // A part that was read once and could not be read again to compare its sound.
            if case .unreadable = error { throw error }
            // A link or a hidden file among them, which BookMend does not take for a part.
            return []
        }
        // Tags that could not be read are taken for none: with the last file still
        // there, the drive did not go away before its tags were read.
        if let last = files.last { try AudioFileCheck.confirmCanBeRead(last) }
        let passedOver = found.filter { $0.fault == .notHandled && $0.detail?.contains(Self.notRead) == true }
        guard !passedOver.isEmpty else { return fileFindings(found) }
        // BookMend gives why only as text, so each is read again: an error that is not
        // of the file itself is thrown on.
        for finding in passedOver {
            let file = files.first { file in
                let path = file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                return finding.detail?.hasPrefix(path + Self.notRead) == true
            }
            guard let file, try !makesSense(file) else {
                // It can be read after all, so it was out of reach for a moment.
                throw CocoaError(.fileReadUnknown)
            }
        }
        // A part that was passed over would be taken for a missing one.
        return fileFindings(found.filter { $0.fault != .partMissing })
    }

    /// What BookMend says, after its path, of a part it could not read.
    private static let notRead = " cannot be read ("

    /// Whether BookMend can read an audio file. Throws when the file could not be read now.
    private static func makesSense(_ url: URL) throws -> Bool {
        do {
            if FileFormat(url: url) == .mp3 { _ = try MP3Audio(url) } else { _ = try MP4Audio(url) }
            return true
        } catch is MP4Error {
            return false
        } catch is MP3Error {
            return false
        }
    }

    /// What BookMend found, as findings of a file. A fault is matched by name; what
    /// BookMend does not handle is left out, as it says nothing of the file. Its details
    /// are put into plain words (`plainDetail`).
    public static func fileFindings(_ findings: [BookMend.Finding]) -> [FileFinding] {
        // Both lists are there when they are compared, or when each is found broken.
        let hasTwoLists = findings.contains { $0.fault == .chaptersDisagree }
            || findings.filter { $0.fault == .chaptersBroken }.count > 1
        var out: [FileFinding] = []
        for finding in findings {
            guard finding.fault != .notHandled, let fault = FileFault(rawValue: finding.fault.rawValue) else { continue }
            let made = FileFinding(
                fault: fault,
                detail: finding.detail.flatMap { plainDetail($0, of: fault, hasTwoLists: hasTwoLists) },
                spans: finding.spans.isEmpty ? nil : finding.spans.map { FileSpan(start: $0.start, end: $0.end) },
                worthReplacing: finding.severity.map { $0 == .worthReplacing })
            // The same thing wrong with both chapter lists is said once.
            if fault != .chaptersBroken || !out.contains(made) { out.append(made) }
        }
        return out
    }
}
