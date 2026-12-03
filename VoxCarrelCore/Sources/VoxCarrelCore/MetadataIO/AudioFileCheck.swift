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
    public static func findings(
        for url: URL, aloneInBook: Bool, arrivedWith print: String?, reader: FileMetadataIO = FileMetadataIO()
    ) -> [FileFinding] {
        let format = FileFormat(url: url)
        guard let stamp = QuickFileStamp(of: url) else { return [FileFinding(.unreadable)] }
        if stamp.size == 0 { return [FileFinding(.empty)] }

        // How it is put together, before anything is asked of the tag reader: a file
        // with its end missing is often still read by it.
        switch format {
        case .m4b, .m4a:
            guard ContentPrint.mp4Sound(url) != nil else {
                return [FileFinding(hasMP4Start(url) ? .cutShort : .unreadable)]
            }
        case .mp3:
            guard ContentPrint.mp3Sound(url) != nil else { return [FileFinding(.empty)] }
        default:
            break
        }
        guard let contents = try? reader.read(url) else { return [FileFinding(.unreadable)] }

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
        if let print, !print.isEmpty, found.isEmpty || found == [FileFinding(.noChapters)] {
            if let now = ContentPrint.of(url) {
                if now != print { found.append(FileFinding(.changed)) }
            } else {
                found.append(FileFinding(.unreadable))
            }
        }
        return found
    }

    /// Whether a file begins as an MPEG-4 file does: so that one that cannot be walked
    /// to its end is known for a file cut short, not for something else altogether.
    static func hasMP4Start(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 8), head.count == 8 else { return false }
        return String(decoding: head[4..<8], as: UTF8.self) == "ftyp"
    }
}
