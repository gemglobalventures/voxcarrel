import BookMend
import Foundation

/// The files of a book were not compared as its parts: an earlier mend of them did not
/// finish, or left a record that makes no sense.
struct PartsNotCompared: Error {}

/// BookMend's findings as Check Files keeps them.
public enum AudioFaults {
    /// What is wrong with how an M4B or M4A is put together: its index, the length it
    /// states and its chapter lists. Nothing is decoded. An MP3 has no index or chapter list,
    /// and the length it states is `MP3Length`'s to check, which has its own repair: BookMend
    /// finds it too, and it would be said twice.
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
    /// in their order by name, all below `root`. An MP3 among them is not read through,
    /// unless the files are of more than one format and it does not state its length.
    ///
    /// BookMend counts the parts of each disc, and without the copies of any. Where the numbers
    /// run on from one disc to the next, or a copy has one of its own, as VoxCarrel writes them,
    /// it finds parts missing that are not: that is left out.
    ///
    /// - Throws: When a file could not be read now, or the files cannot be compared because an
    ///   earlier mend of them did not finish (`PartsNotCompared`).
    static func parts(
        root: URL, files: [URL], readNumber: TrackNumberReader = { TrackNumbers.read($0) }
    ) throws -> [FileFinding] {
        let found: [BookMend.Finding]
        do {
            found = try Parts.findings(for: BookMend.Book(root: root, files: files))
        } catch let error as PartsError {
            // A part that was read once and made no sense when it was read again to
            // compare its sound: it changed meanwhile.
            if case .unreadable = error { throw error }
            // A link or a hidden file among them, which BookMend does not take for a part.
            return []
        }
        // A part that makes no sense is passed over, and would be taken for a missing one.
        let notHandled = found.filter { $0.fault == .notHandled }
        let passedOver = notHandled.contains { $0.detail?.contains(Self.notRead) == true }
        // Said of the book and not of a part, it is all BookMend says: nothing was compared.
        if !notHandled.isEmpty, !passedOver { throw PartsNotCompared() }
        let missing = found.first { $0.fault == .partMissing }
        let mayBeWrong = missing?.detail?.contains(Self.ofADisc) == true
            || missing != nil && found.contains { $0.fault == .partDuplicated }
        let leavesOutMissing = try passedOver || mayBeWrong && numbersRunThrough(files, readNumber)
        return fileFindings(leavesOutMissing ? found.filter { $0.fault != .partMissing } : found)
    }

    /// Whether the track numbers of these files, whatever their discs, are 1 to the number of
    /// files, each once. Not where one of them says that there are more, or where they state
    /// different totals: those are of each disc, and so are the numbers.
    private static func numbersRunThrough(_ files: [URL], _ readNumber: TrackNumberReader) throws -> Bool {
        let numbers = try files.map { try trackNumber(of: $0, readNumber) }
        let totals = Set(numbers.compactMap(\.total))
        return numbers.compactMap(\.track).sorted() == Array(1...max(1, files.count))
            && totals.count <= 1 && totals.allSatisfy { $0 <= files.count }
    }

    /// The track and disc numbers in a file's tags.
    /// - Throws: When the file could not be read now, which is not the same as having none.
    static func trackNumber(of url: URL, _ readNumber: TrackNumberReader) throws -> TrackNumber {
        let number = readNumber(url)
        if number.track == nil {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
        }
        return number
    }

    /// What BookMend says in a missing part's finding when it counted the parts by disc.
    private static let ofADisc = " on disc "

    /// What BookMend says, after its path, of a part it could not make sense of.
    private static let notRead = " cannot be read ("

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
