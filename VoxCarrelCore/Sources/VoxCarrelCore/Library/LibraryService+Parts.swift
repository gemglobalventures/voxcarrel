import CryptoKit
import Foundation

/// The audio files of a book as its parts: where they are, and their order by name.
struct PartsLayout {
    /// The deepest folder that holds all the files. Other books may have files in it.
    let root: URL
    /// The book's audio files, in the order of their paths below `root`, numbers in
    /// the names counted as numbers.
    let files: [BookFile]
    /// Where each of `files` is.
    let urls: [URL]
    /// The path of each of `files` below `root`.
    let paths: [String]
}

extension LibraryService {
    /// Whether Check Files compares a book's audio files as its parts: there are two or more.
    static func partsAreCompared(_ audio: [BookFile]) -> Bool { audio.count >= 2 }

    /// The root and the order of a book's audio files; `files` may hold its others too.
    /// Nil for a book with no audio. Worked out from the paths alone.
    func partsLayout(of files: [BookFile]) -> PartsLayout? {
        let parts = files.filter { $0.role == .audio }.map { file in
            let url = store.url(for: file).standardizedFileURL
            return (file: file, url: url, names: url.pathComponents)
        }
        guard var folder = parts.first?.names.dropLast() else { return nil }
        for part in parts.dropFirst() {
            let shared = zip(folder, part.names.dropLast()).prefix { $0 == $1 }.count
            folder = folder.prefix(shared)
        }
        let sorted = parts.map { (file: $0.file, url: $0.url, path: $0.names.dropFirst(folder.count).joined(separator: "/")) }
            .sorted { a, b in
                let order = a.path.localizedStandardCompare(b.path)
                return order == .orderedSame ? a.path < b.path : order == .orderedAscending
            }
        return PartsLayout(
            root: URL(fileURLWithPath: NSString.path(withComponents: Array(folder)), isDirectory: true),
            files: sorted.map(\.file), urls: sorted.map(\.url), paths: sorted.map(\.path))
    }

    /// What is wrong with how the audio files of one book fit together: a part missing,
    /// there twice or out of order, or sound that is not all one format. Only the
    /// book's own files are looked at, whatever else is in their folder. Nothing for a
    /// book with fewer than two.
    ///
    /// - Throws: When a file could not be read now, or the files cannot be compared
    ///   (`PartsNotCompared`).
    public func partsFindings(_ files: [BookFile]) throws -> [FileFinding] {
        guard let layout = partsLayout(of: files), layout.files.count >= 2 else { return [] }
        return try readParts(layout.root, layout.urls)
    }

    /// What a book's audio files are, in short: it changes when one is added, removed,
    /// renamed or changed, and not when the whole book is moved. It changes with the
    /// checks too, so that a new one reaches books compared before it. Nil when one of them
    /// cannot be looked at.
    ///
    /// - Parameters:
    ///   - checks: Which checks compare the files.
    ///   - stamp: The size and date of a file, for a caller that has them.
    func partsKey(
        _ layout: PartsLayout, checks: Int = FileChecked.currentAudioChecks, stamp: ((BookFile) -> QuickFileStamp?)? = nil
    ) -> String? {
        var hasher = SHA256()
        hasher.update(data: Data("\(checks)\u{0}".utf8))
        for (index, file) in layout.files.enumerated() {
            guard let now = stamp.map({ $0(file) }) ?? QuickFileStamp(of: layout.urls[index]) else { return nil }
            // To the millisecond, which is as near as two dates of a file are compared.
            let modified = (now.modified * 1000).rounded()
            hasher.update(data: Data("\(layout.paths[index])\u{0}\(now.size)\u{0}\(modified)\u{0}".utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Has the next Check Files compare a book's files again: they are not what they were in
    /// what `fault` is about, so nothing more is said of that. The rest of what comparing them
    /// found stays until then.
    static func forgetComparison(of rows: inout [BookFile], dropping fault: FileFault) {
        for index in rows.indices { rows[index].checked?.forgetParts(dropping: fault) }
    }

    /// Compares a book's files as its parts where they are not what they were when last
    /// compared, and keeps what is found on the first of them.
    ///
    /// - Parameters:
    ///   - audio: The book's audio files, by position.
    ///   - known: What is known now of each. With one out of reach nothing is done.
    /// - Returns: The files whose record is another now, each with it.
    func settleParts(
        of audio: [BookFile], known: [Int64: FileChecked], again: Bool, willRead: (String) -> Void
    ) throws -> [Int64: FileChecked] {
        let ids = audio.compactMap(\.id)
        guard let holder = ids.first, var first = known[holder], ids.count == audio.count,
              ids.allSatisfy({ known[$0] != nil })
        else { return [:] }
        var changed: [Int64: FileChecked] = [:]
        // One that was first before and is not now.
        for id in ids.dropFirst() {
            guard var other = known[id], other.holdsParts else { continue }
            other.setParts([], key: nil)
            changed[id] = other
        }
        guard Self.partsAreCompared(audio), let layout = partsLayout(of: audio) else {
            // One file is left of a book that had more.
            if first.partsKey != nil {
                first.setParts([], key: nil)
                changed[holder] = first
            }
            return changed
        }
        let key = partsKey(layout) { file in
            file.id.flatMap { known[$0] }.map { QuickFileStamp(size: $0.size, modified: $0.modified) }
        }
        if again || key != first.partsKey {
            willRead(layout.root.lastPathComponent)
            first.setParts(try partsFindings(audio), key: key)
            changed[holder] = first
        }
        return changed
    }
}
