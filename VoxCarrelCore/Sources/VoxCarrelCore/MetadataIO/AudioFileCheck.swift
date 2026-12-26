import Foundation

/// What is wrong with an audio file, found by opening it and looking at how it is put
/// together. Nothing is decoded and nothing is changed.
public enum AudioFileCheck {
    /// A single file shorter than this is not expected to have chapters.
    static let leastSecondsForChapters = 30.0 * 60
    /// Sound kept at fewer bits a second than this is not sound: speech at its most
    /// squeezed takes several times as many.
    static let leastBitsASecond = 2000.0

    /// - Parameters:
    ///   - aloneInBook: True when this is the book's only audio file, so that it is
    ///     the one place chapters could be.
    ///   - arrivedWith: The content print taken of the file before (`BookFile.contentPrint`);
    ///     nil or empty when there is none to compare with.
    /// - Throws: When the file could not be read now (its drive went away, say): nothing
    ///   is known of it then. A file that can be read and is bad is a finding.
    public static func findings(
        for url: URL, aloneInBook: Bool, arrivedWith print: String?, reader: FileMetadataIO = FileMetadataIO()
    ) throws -> [FileFinding] {
        let format = FileFormat(url: url)
        guard let stamp = QuickFileStamp(of: url) else {
            try confirmCanBeRead(url)
            return [FileFinding(.unreadable)]
        }
        if stamp.size == 0 { return [FileFinding(.empty)] }

        // How it is put together, before anything is asked of the tag reader: a file
        // with its end missing is often still read by it.
        switch format {
        case .m4b, .m4a:
            guard try ContentPrint.readingMP4Sound(url) != nil else {
                return [FileFinding(try hasMP4Start(url) ? .cutShort : .unreadable)]
            }
        case .mp3:
            guard try ContentPrint.readingMP3Sound(url) != nil else { return [FileFinding(.empty)] }
        default:
            break
        }
        // The tag reader says only that it failed, not whether a read did. So all that it
        // reads is read here before the file is blamed, and it is asked once more: a
        // drive may have been gone for a moment only.
        var read = try? reader.read(url)
        if read == nil {
            try ContentPrint.readAllButSound(url)
            read = try? reader.read(url)
        }
        guard let contents = read else { return [FileFinding(.unreadable)] }

        var found: [FileFinding] = []
        let seconds = contents.metadata.durationSeconds ?? 0
        if seconds <= 0 {
            found.append(FileFinding(.empty))
        } else if seconds > 60, Double(stamp.size) * 8 / seconds < leastBitsASecond {
            found.append(FileFinding(.tooSmall))
        }
        if format == .m4b, aloneInBook, seconds >= leastSecondsForChapters, contents.chapters.isEmpty {
            found.append(FileFinding(.noChapters))
        }
        found += try AudioFaults.quick(url)
        if let print, !print.isEmpty, !found.contains(where: { $0.fault.isGrave }) {
            if let now = try ContentPrint.ofAudio(url) {
                if now != print { found.append(FileFinding(.changed)) }
            } else {
                found.append(FileFinding(.unreadable))
            }
        }
        return found
    }

    /// Throws when a file cannot be opened and its start read now.
    static func confirmCanBeRead(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        _ = try handle.read(upToCount: 8)
    }

    /// Whether a file begins as an MPEG-4 file does: so that one that cannot be walked
    /// to its end is known for a file cut short, not for something else altogether.
    static func hasMP4Start(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: 8), head.count == 8 else { return false }
        return String(decoding: head[4..<8], as: UTF8.self) == "ftyp"
    }
}
