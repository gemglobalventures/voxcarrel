import CryptoKit
import Foundation
import VoxCarrelCore

/// The last reading of Hardcover as it is kept on this Mac, so that a book still says how
/// it stands there after the app is started again, without Hardcover being asked.
struct HardcoverKept: Codable, Equatable {
    /// The folder of the library whose books these were matched to.
    var root: String
    /// How many books the Hardcover library held.
    var books: Int
    var at: Date
    var matched: [Matched]

    struct Matched: Codable, Equatable {
        var bookId: Int64
        var theirs: HardcoverOwnedBook
    }

    /// `Hardcover` in the app's own folder on this Mac.
    static let standardFolder = CatalogueHome.standardFolder.deletingLastPathComponent()
        .appendingPathComponent("Hardcover", isDirectory: true)

    /// The file for the library in `root`: named from the folder's path, which it does not spell out.
    static func file(for root: URL, in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8))
        let name = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("reading-\(name).json")
    }
}

extension AppModel {
    /// Writes down what was just read, for the library that is open. Kept for the owner
    /// alone; a reading that cannot be kept is only not there next time.
    func keepHardcoverReading() {
        guard let root = libraryRoot, let last = hardcoverLastRead else { return }
        let kept = HardcoverKept(
            root: root.standardizedFileURL.path, books: last.books, at: last.at,
            matched: hardcoverByBook.map { HardcoverKept.Matched(bookId: $0.key, theirs: $0.value) })
        let manager = FileManager.default
        guard let data = try? JSONEncoder().encode(kept),
              (try? manager.createDirectory(
                at: hardcoverReadFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
        else { return }
        let file = HardcoverKept.file(for: root, in: hardcoverReadFolder)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Shows again what was last read for the library that is open, while an account is
    /// connected. Hardcover is not asked.
    func restoreHardcoverReading() {
        guard isHardcoverConnected, let root = libraryRoot,
              let data = try? Data(contentsOf: HardcoverKept.file(for: root, in: hardcoverReadFolder)),
              let kept = try? JSONDecoder().decode(HardcoverKept.self, from: data),
              kept.root == root.standardizedFileURL.path
        else { return }
        hardcoverByBook = Dictionary(kept.matched.map { ($0.bookId, $0.theirs) }, uniquingKeysWith: { first, _ in first })
        hardcoverLastRead = (kept.books, kept.at)
    }

    /// Removes every reading that was kept: nothing of an account stays once it is disconnected.
    func forgetHardcoverReadings() {
        try? FileManager.default.removeItem(at: hardcoverReadFolder)
    }
}
