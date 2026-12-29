import CryptoKit
import Foundation
import SystemConfiguration

/// Says, beside a library on a network drive, that this Mac is changing it: a small file that
/// is written again every few seconds for as long as this is kept, and goes with it.
///
/// Another Mac that opens the library would take work in progress for work that was cut short,
/// and put it "right". It looks for these first (`LibraryService.otherMacAtWork`).
final class LibraryWork {
    static let prefix = "working-"

    struct Note: Codable, Equatable {
        /// Which Mac it is, and what its owner calls it.
        var mac: String
        var name: String
        /// Another at each writing. The clocks of two Macs and a drive need not agree.
        var beat: Int

        /// Its name as it is shown: it comes from a file others can write.
        var shownName: String {
            let plain = name.unicodeScalars.filter { !$0.properties.generalCategory.isUnseen }
            let text = String(String.UnicodeScalarView(plain)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)
            return text.isEmpty ? "another Mac" : String(text)
        }
    }

    private let url: URL
    private let timer: DispatchSourceTimer

    init?(in folder: URL, mac: String, name: String, every seconds: Double) {
        url = folder.appendingPathComponent(Self.prefix + mac + ".json", isDirectory: false)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var note = Note(mac: mac, name: name, beat: Int.random(in: 0..<1_000_000))
        // Nothing is written through a link that stands there.
        guard let first = try? JSONEncoder().encode(note) else { return nil }
        if !Self.write(first, to: url, O_CREAT) {
            unlink(url.path)
            guard Self.write(first, to: url, O_CREAT) else { return nil }
        }
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "voxcarrel.library-work", qos: .utility))
        timer.schedule(deadline: .now() + seconds, repeating: seconds)
        timer.setEventHandler { [url] in
            note.beat += 1
            guard let data = try? JSONEncoder().encode(note) else { return }
            // Never made again: once it has been taken away the work is over.
            _ = Self.write(data, to: url)
        }
        timer.resume()
    }

    private static func write(_ data: Data, to url: URL, _ flags: Int32 = 0) -> Bool {
        let descriptor = open(url.path, O_WRONLY | O_TRUNC | O_CLOEXEC | O_NOFOLLOW | flags, 0o644)
        guard descriptor >= 0 else { return false }
        return (try? FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).write(contentsOf: data)) != nil
    }

    deinit {
        timer.cancel()
        unlink(url.path)
        _ = rmdir(url.deletingLastPathComponent().path)
    }

    /// Whether another Mac took this one's note away, having heard nothing for so long (it slept,
    /// or the drive did not answer) that it took the work for cut short.
    /// Once it was, it stays so: tags may have been left out because of it.
    private var hasGone = false
    var wasTakenAway: Bool {
        var info = stat()
        if !hasGone { hasGone = lstat(url.path, &info) != 0 && errno == ENOENT }
        return hasGone
    }

    static func notes(in folder: URL) -> [(url: URL, note: Note?)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(prefix) }.map {
            let url = folder.appendingPathComponent($0, isDirectory: false)
            return (url, read(url))
        }.filter { item in
            var info = stat()
            return lstat(item.url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
    }

    /// Nil while it is being written, too.
    static func read(_ url: URL) -> Note? {
        (try? Data(contentsOf: url, options: .uncached)).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
    }
}

private extension Unicode.GeneralCategory {
    /// Line breaks, and marks that turn the text after them round.
    var isUnseen: Bool {
        switch self {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }
}

/// How a library on a network drive is shared with other Macs. A test's way in.
struct LibrarySharing {
    /// Which Mac this is.
    var mac: String
    var name: String
    var isOnNetwork: (URL) -> Bool
    /// How often a Mac at work says so, and how long another waits to hear it, in seconds.
    var beat = 3.0
    var patience = 30.0

    static let thisMac: LibrarySharing = {
        var bytes = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 5, tv_nsec: 0)
        _ = gethostuuid(&bytes, &wait)
        // Only that two are the same or not matters, so the Mac's own number is not given away.
        let mac = SHA256.hash(data: Data("voxcarrel".utf8) + bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
        return LibrarySharing(
            mac: mac, name: SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "another Mac",
            isOnNetwork: { url in
                var info = statfs()
                return statfs(url.path, &info) == 0 && info.f_flags & UInt32(MNT_LOCAL) == 0
            })
    }()
}

extension LibraryService {
    /// Says to other Macs that this one is changing the library, for as long as what is
    /// returned is kept. Nil for a library on a disk of this Mac, which no other can open.
    func holdLibrary() -> LibraryWork? {
        if let work = currentWork { return work }
        guard sharing.isOnNetwork(layout.root) else { return nil }
        let work = LibraryWork(in: layout.hiddenFolder, mac: sharing.mac, name: sharing.name, every: sharing.beat)
        currentWork = work
        return work
    }

    /// Runs several operations one after another, telling other Macs once and not for each.
    public func holdingLibrary<T>(_ body: () throws -> T) rethrows -> T {
        let work = holdLibrary()
        defer { withExtendedLifetime(work) {} }
        return try body()
    }

    /// Begins an operation on files, once nothing refuses it: tells other Macs, makes sure none
    /// began at the same moment, and puts right what a save cut short has left.
    /// - Returns: What is to be kept until the operation is over.
    func startWork() throws -> LibraryWork? {
        let isFirst = currentWork == nil
        let work = holdLibrary()
        if isFirst, work != nil, let mac = otherMacAtWork() { throw LibraryError.libraryInUse(mac) }
        savesPutBackUntold += try recoverInterruptedSaves(tells: false).putBack
        return work
    }

    /// Throws when another Mac has taken this one's work for cut short, and may have put the
    /// files back already: nothing more may be moved, and the catalogue not written.
    func stopIfTakenOver() throws {
        if currentWork?.wasTakenAway == true { throw LibraryError.libraryInUse("another Mac") }
    }

    /// The name of another Mac that is changing the library now. One that has left its file and
    /// does not write it again has stopped: the file is taken away. Waits for up to `patience`
    /// where there is such a file, and not at all where there is none.
    func otherMacAtWork() -> String? {
        guard sharing.isOnNetwork(layout.root) else { return nil }
        let mine = LibraryWork.prefix + sharing.mac + ".json"
        var others = LibraryWork.notes(in: layout.hiddenFolder).filter { $0.url.lastPathComponent != mine }
        guard !others.isEmpty else { return nil }
        let end = Date().addingTimeInterval(sharing.patience)
        while Date() < end {
            Thread.sleep(forTimeInterval: min(0.5, sharing.beat / 2))
            for (index, other) in others.enumerated() {
                guard let now = LibraryWork.read(other.url) else { continue }
                if let before = other.note, now.beat != before.beat { return now.shownName }
                others[index].note = now
            }
            if others.allSatisfy({ FileStamp.fileNumber(at: $0.url) == nil }) { return nil }
        }
        // One that could never be read was cut short as it was first written.
        for other in others where LibraryWork.read(other.url) == other.note { unlink(other.url.path) }
        return nil
    }
}
