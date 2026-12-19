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
        } catch is PartsError {
            // A link or a hidden file among them, which BookMend does not take for a part.
            try files.forEach(AudioFileCheck.confirmCanBeRead)
            return []
        }
        guard found.contains(where: { $0.fault == .notHandled }) else { return fileFindings(found) }
        // A part that was passed over would be taken for a missing one.
        try files.forEach(AudioFileCheck.confirmCanBeRead)
        return fileFindings(found.filter { $0.fault != .partMissing })
    }

    /// What BookMend found, as findings of a file. A fault is matched by name; what
    /// BookMend does not handle is left out, as it says nothing of the file.
    public static func fileFindings(_ findings: [BookMend.Finding]) -> [FileFinding] {
        findings.compactMap { finding in
            guard finding.fault != .notHandled, let fault = FileFault(rawValue: finding.fault.rawValue) else { return nil }
            return FileFinding(
                fault: fault,
                detail: finding.detail,
                spans: finding.spans.isEmpty ? nil : finding.spans.map { FileSpan(start: $0.start, end: $0.end) },
                worthReplacing: finding.severity.map { $0 == .worthReplacing })
        }
    }
}
