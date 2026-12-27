import CryptoKit
import Foundation
import PDFKit
import ZIPFoundation

/// What tells a book file from every other by what it holds, its tags aside: the
/// sound of an audiobook, the text of an ebook. Writing a title, an author, a genre or
/// a cover into a file leaves its content print as it was, so a file the library has
/// tagged is still known for the file it came from.
///
/// A print reads "kind:measure:digest". The first two parts (`ContentPrint.Key`) are
/// cheap to find and say which files could be the same at all; the digest is worked
/// out only for those.
public enum ContentPrint {
    /// The cheap part of a print, and how to finish it.
    public struct Key {
        /// "mp3:36043271", "m4b:1:35990012", "epub:14:820331", "pdf:212".
        public let prefix: String
        fileprivate let finish: () throws -> String?

        /// The whole print; nil when the file's contents could not be read through.
        public func full() -> String? {
            (try? reading()) ?? nil
        }

        /// The same, with the error of a read that failed.
        func reading() throws -> String? {
            try finish().map { "\(prefix):\($0)" }
        }
    }

    /// The whole print of a file; nil for a file this cannot be worked out for.
    public static func of(_ url: URL) -> String? {
        key(of: url)?.full()
    }

    /// The whole print of an audio file: nil only when the file is not put together as
    /// its name says. A read that fails is thrown, as it says nothing about the file.
    /// `format`: where the file's name does not say it, as on its way to another name.
    static func ofAudio(_ url: URL, as format: FileFormat? = nil) throws -> String? {
        switch format ?? FileFormat(url: url) {
        case .mp3: try mp3Key(url)?.reading()
        case .m4b, .m4a: try mp4Key(url)?.reading()
        default: nil
        }
    }

    /// The part of a print that says which files could be the same; nil for a format
    /// that has no tags to set aside (its bytes are its print: `BookScanner.fingerprint`),
    /// for a file that is not what its name says, and for one that cannot be read.
    public static func key(of url: URL) -> Key? {
        switch FileFormat(url: url) {
        case .mp3: (try? mp3Key(url)) ?? nil
        case .m4b, .m4a: (try? mp4Key(url)) ?? nil
        case .epub: epub(url)
        case .pdf: pdf(url)
        default: nil
        }
    }

    /// The prefix of a stored print: all of it but the digest.
    public static func prefix(of print: String) -> String? {
        guard let cut = print.lastIndex(of: ":") else { return nil }
        return String(print[..<cut])
    }

    // MARK: Stretches of a file

    /// As much of a stretch is read as tells it from any other: all of it up to this
    /// size, and beyond that its two ends.
    static let whole: UInt64 = 32 * 1024 * 1024
    static let edge: UInt64 = 4 * 1024 * 1024

    struct Stretch: Equatable {
        var start: UInt64
        var length: UInt64
    }

    /// Test seam: called before each read of a file with where it begins and how much
    /// is asked for. Throwing from it stands in for a read that fails.
    @TaskLocal static var willRead: ((_ offset: UInt64, _ count: Int) throws -> Void)?

    /// A digest of stretches of a file, each with its length; nil when the file ends
    /// before one of them does.
    static func digest(of url: URL, _ stretches: [Stretch]) throws -> String? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        func feed(from start: UInt64, count: UInt64) throws -> Bool {
            try readThrough(handle, Stretch(start: start, length: count)) { hasher.update(data: $0) }
        }
        for stretch in stretches {
            var length = stretch.length.littleEndian
            hasher.update(data: Data(bytes: &length, count: 8))
            if stretch.length <= whole {
                guard try feed(from: stretch.start, count: stretch.length) else { return nil }
            } else {
                guard try feed(from: stretch.start, count: edge),
                      try feed(from: stretch.start + stretch.length - edge, count: edge)
                else { return nil }
            }
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads a stretch in pieces; false when the file ends before it does.
    private static func readThrough(_ handle: FileHandle, _ stretch: Stretch, _ body: (Data) -> Void) throws -> Bool {
        try handle.seek(toOffset: stretch.start)
        var left = stretch.length
        while left > 0 {
            let count = Int(min(left, 1024 * 1024))
            try willRead?(stretch.start + stretch.length - left, count)
            // Each piece is let go of before the next is read.
            let got = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { return 0 }
                body(chunk)
                return chunk.count
            }
            guard got > 0 else { return false }
            left -= UInt64(got)
        }
        return true
    }

    /// Reads all of an audio file that its tags and its length are read from, and keeps
    /// nothing: all of an MP3, and all but the sound of an MPEG-4 file. Throws when
    /// any of it cannot be read now.
    static func readAllButSound(_ url: URL) throws {
        let sound = FileFormat(url: url) == .mp3 ? [] : try readingMP4Sound(url) ?? []
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var at: UInt64 = 0
        for next in sound + [Stretch(start: size, length: 0)] {
            if next.start > at { _ = try readThrough(handle, Stretch(start: at, length: next.start - at)) { _ in } }
            at = next.start + next.length
        }
    }

    /// Nil when the file ends before that many bytes.
    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data? {
        try willRead?(offset, count)
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
        return data
    }

    /// Whether nothing would be lost with an audio file while `other` is there: all of it
    /// is how `other` begins, or the sound of both is the same. Every byte is compared, and
    /// not only the ends of a long stretch, until one differs. The format is that of `other`.
    static func holdsAll(of copy: URL, in other: URL) throws -> Bool {
        guard let size = QuickFileStamp(of: copy)?.size, let whole = QuickFileStamp(of: other)?.size else { return false }
        let all = [Stretch(start: 0, length: UInt64(size))]
        if size <= whole, try sameBytes(all, of: copy, all, of: other) { return true }
        func sound(_ url: URL) throws -> [Stretch]? {
            FileFormat(url: other) == .mp3 ? try readingMP3Sound(url).map { [$0] } : try readingMP4Sound(url)
        }
        guard let first = try sound(copy), let second = try sound(other) else { return false }
        return try sameBytes(first, of: copy, second, of: other)
    }

    /// Whether two files hold the same bytes in these stretches. Every byte is compared.
    private static func sameBytes(_ first: [Stretch], of copy: URL, _ second: [Stretch], of other: URL) throws -> Bool {
        guard first.map(\.length) == second.map(\.length) else { return false }
        let one = try FileHandle(forReadingFrom: copy), two = try FileHandle(forReadingFrom: other)
        defer {
            try? one.close()
            try? two.close()
        }
        for (a, b) in zip(first, second) {
            var done: UInt64 = 0
            while done < a.length {
                let count = Int(min(a.length - done, 1024 * 1024))
                let equal = try autoreleasepool {
                    guard let left = try read(one, at: a.start + done, count: count) else { return false }
                    return try read(two, at: b.start + done, count: count) == left
                }
                guard equal else { return false }
                done += UInt64(count)
            }
        }
        return true
    }

    // MARK: The same sound

    /// Whether a changed copy of an audio file still has the sound of the file. Where the
    /// sound was moved along to make room for longer tags, every byte of it was written
    /// again, and every byte is compared; where it stayed in its place, its ends are.
    /// True for a file whose sound cannot be found, which says nothing of the copy.
    static func hasSameSound(_ copy: URL, as original: URL) throws -> Bool {
        func sound(_ url: URL) throws -> [Stretch]? {
            switch FileFormat(url: url) {
            case .mp3: tagHasNoSureEnd(url) ? nil : try readingMP3Sound(url).map { [$0] }
            case .m4b, .m4a: try readingMP4Sound(url)
            default: nil
            }
        }
        guard let was = try sound(original) else { return true }
        guard let now = try sound(copy), now.map(\.length) == was.map(\.length) else { return false }
        if now == was {
            guard let digest = try digest(of: original, was) else { return false }
            return try digest == Self.digest(of: copy, now)
        }
        return try sameBytes(was, of: original, now, of: copy)
    }

    /// Whether an MP3's tag may be after other bytes, where TagLib finds it and writes it
    /// again, or says no true size: what lies round it cannot then be told from the sound.
    private static func tagHasNoSureEnd(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), let head = try? handle.read(upToCount: 1024 * 1024) else { return false }
        try? handle.close()
        let mark = Data("ID3".utf8)
        // A tag whose size is not written as a tag's is, in sevens of bits, ends nobody knows where.
        guard !head.starts(with: mark) else { return head.dropFirst(6).prefix(4).contains { $0 >= 0x80 } }
        let startsWithSound = head.count > 1 && head[head.startIndex] == 0xFF && head[head.startIndex + 1] & 0xE0 == 0xE0
        return !startsWithSound || head.range(of: mark) != nil
    }

    // MARK: MP3

    /// The sound of an MP3: what lies between the tags at its start (ID3v2, however
    /// many) and the tags at its end (ID3v1, APE, and an ID3v2 written last).
    /// Nil when there is none. Throws when the file could not be read now.
    static func readingMP3Sound(_ url: URL) throws -> Stretch? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size > 0 else { return nil }
        var start: UInt64 = 0
        // Tags at the start.
        while start + 10 <= size, let head = try read(handle, at: start, count: 10), head.starts(with: [0x49, 0x44, 0x33]) {
            let bytes = [UInt8](head)
            guard bytes[6] < 0x80, bytes[7] < 0x80, bytes[8] < 0x80, bytes[9] < 0x80 else { break }
            let body = UInt64(bytes[6]) << 21 | UInt64(bytes[7]) << 14 | UInt64(bytes[8]) << 7 | UInt64(bytes[9])
            let footer: UInt64 = bytes[5] & 0x10 != 0 ? 10 : 0
            start += 10 + body + footer
        }
        guard start < size else { return nil }
        var end = size
        // Tags at the end, whichever order they were written in.
        var found = true
        while found {
            found = false
            if end >= start + 128, let tail = try read(handle, at: end - 128, count: 3), tail.elementsEqual([0x54, 0x41, 0x47]) {
                end -= 128
                found = true
            }
            if end >= start + 32, let foot = try read(handle, at: end - 32, count: 32),
               foot.prefix(8).elementsEqual(Array("APETAGEX".utf8)) {
                let bytes = [UInt8](foot)
                let body = UInt64(bytes[12]) | UInt64(bytes[13]) << 8 | UInt64(bytes[14]) << 16 | UInt64(bytes[15]) << 24
                let hasHeader = bytes[23] & 0x80 != 0
                let all = body + (hasHeader ? 32 : 0)
                if all >= 32, end >= start + all {
                    end -= all
                    found = true
                }
            }
            if end >= start + 10, let foot = try read(handle, at: end - 10, count: 10), foot.starts(with: [0x33, 0x44, 0x49]) {
                let bytes = [UInt8](foot)
                let body = UInt64(bytes[6]) << 21 | UInt64(bytes[7]) << 14 | UInt64(bytes[8]) << 7 | UInt64(bytes[9])
                if end >= start + body + 20 {
                    end -= body + 20
                    found = true
                }
            }
        }
        guard end > start else { return nil }
        return Stretch(start: start, length: end - start)
    }

    private static func mp3Key(_ url: URL) throws -> Key? {
        guard let sound = try readingMP3Sound(url) else { return nil }
        return Key(prefix: "mp3:\(sound.length)") { try digest(of: url, [sound]) }
    }

    // MARK: M4B and M4A

    /// The sound of an MPEG-4 file: the contents of its `mdat` boxes, in order.
    /// Nil when it is not put together as one, or its end is missing. Throws when the
    /// file could not be read now.
    static func readingMP4Sound(_ url: URL) throws -> [Stretch]? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size >= 8 else { return nil }
        var offset: UInt64 = 0
        var found: [Stretch] = []
        var sawFileType = false
        var boxes = 0
        while offset + 8 <= size {
            boxes += 1
            guard boxes < 10_000, let head = try read(handle, at: offset, count: 8) else { return nil }
            let bytes = [UInt8](head)
            var length = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            let kind = String(decoding: bytes[4..<8], as: UTF8.self)
            var headLength: UInt64 = 8
            if length == 1 {
                guard let wide = try read(handle, at: offset + 8, count: 8) else { return nil }
                length = [UInt8](wide).reduce(0) { $0 << 8 | UInt64($1) }
                headLength = 16
            } else if length == 0 {
                length = size - offset
            }
            guard length >= headLength, length <= size - offset else { return nil }
            if kind == "ftyp" { sawFileType = true }
            if kind == "mdat", length > headLength {
                found.append(Stretch(start: offset + headLength, length: length - headLength))
            }
            offset += length
        }
        return sawFileType && !found.isEmpty ? found : nil
    }

    private static func mp4Key(_ url: URL) throws -> Key? {
        guard let sound = try readingMP4Sound(url) else { return nil }
        let total = sound.reduce(UInt64(0)) { $0 + $1.length }
        return Key(prefix: "m4b:\(sound.count):\(total)") { try digest(of: url, sound) }
    }

    // MARK: EPUB

    /// Endings of what an EPUB holds besides its text: the pictures (the cover among
    /// them, which may be replaced) and what describes the book.
    private static let notText: Set<String> = ["opf", "jpg", "jpeg", "png", "gif", "svg", "webp", "ncx"]

    /// The text of an EPUB: its content files by name, each with the check sum and
    /// size the archive records for it. Nothing is unpacked.
    private static func epub(_ url: URL) -> Key? {
        guard let archive = try? Archive(url: url, accessMode: .read) else { return nil }
        var parts: [(path: String, sum: UInt32, size: UInt64)] = []
        var count = 0
        for entry in archive {
            count += 1
            guard count < 50_000 else { return nil }
            guard entry.type == .file else { continue }
            let path = entry.path
            let ending = (path as NSString).pathExtension.lowercased()
            if notText.contains(ending) || path == "mimetype" || path.hasPrefix("META-INF/") { continue }
            parts.append((path, entry.checksum, UInt64(entry.uncompressedSize)))
        }
        guard !parts.isEmpty else { return nil }
        parts.sort { $0.path < $1.path }
        guard let total = total(of: parts.map(\.size)) else { return nil }
        return Key(prefix: "epub:\(parts.count):\(total)") {
            var hasher = SHA256()
            for part in parts { hasher.update(data: Data("\(part.path)\u{0}\(part.sum)\u{0}\(part.size)\n".utf8)) }
            return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Nil when they add up to more than can be counted, as only made-up sizes do.
    static func total(of sizes: [UInt64]) -> UInt64? {
        var total: UInt64 = 0
        for size in sizes {
            let (sum, tooLarge) = total.addingReportingOverflow(size)
            if tooLarge { return nil }
            total = sum
        }
        return total
    }

    // MARK: PDF

    /// The least text the sampled pages must hold for a PDF to have a print: a
    /// scanned book has none, and two of those must never be taken for one.
    static let leastPDFText = 200

    /// The text of a PDF: its number of pages, and the words of its first three pages,
    /// its middle page and its last. Nil for a locked file and for one with too
    /// little text to tell it by.
    private static func pdf(_ url: URL) -> Key? {
        guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else { return nil }
        let pages = document.pageCount
        return Key(prefix: "pdf:\(pages)") {
            var wanted = Array(0..<min(3, pages))
            for index in [pages / 2, pages - 1] where !wanted.contains(index) { wanted.append(index) }
            var hasher = SHA256()
            var letters = 0
            for index in wanted {
                // Spaces and line ends are laid out again when the file is re-saved.
                let text = (document.page(at: index)?.string ?? "").filter { !$0.isWhitespace }
                letters += text.count
                hasher.update(data: Data("\(index)\u{0}\(text)\n".utf8))
            }
            guard letters >= leastPDFText else { return nil }
            return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        }
    }
}
