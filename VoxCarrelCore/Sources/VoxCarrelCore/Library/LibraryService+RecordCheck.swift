import Foundation
import GRDB

/// The records of work in progress are files in the library's folder. On a shared drive others
/// can write there, so a record is held to what this library could have written: it names files
/// in the library, or files the catalogue has. One that does not is not acted on.
///
/// A folder of the library can be a link its owner made to another drive. Files are moved
/// through such a link only where the book was beyond it already, or the catalogue has others there.
extension LibraryService {
    private enum Place: Equatable {
        case inside
        /// Beyond this folder of the library, which is a link that leads out of it.
        case beyond(link: String)
        case elsewhere
    }

    /// Where paths relative to the library lead, by how they are written and by the folders on
    /// the way. What is at a path itself can be a link, which is moved as a link.
    private struct Places {
        let service: LibraryService
        var known: [String: Place] = [:]

        mutating func of(_ path: String) -> Place {
            let parts = (path as NSString).pathComponents
            guard !parts.isEmpty, parts != ["."], !path.hasPrefix("/"), !parts.contains(".."), !path.utf8.contains(0) else {
                return .elsewhere
            }
            let folder = (path as NSString).deletingLastPathComponent
            if folder.isEmpty { return .inside }
            if let place = known[folder] { return place }
            var place = Place.inside
            if !service.isInsideLibrary(folder) {
                place = .elsewhere
                var way = ""
                for part in (folder as NSString).pathComponents {
                    way = (way as NSString).appendingPathComponent(part)
                    var info = stat()
                    if lstat(service.recordURL(way).path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                        place = .beyond(link: way)
                        break
                    }
                }
            }
            known[folder] = place
            return place
        }

        /// Whether a file that was at `from` could have been given the place `to`.
        mutating func canHold(_ to: String, from: String) -> Bool {
            switch of(to) {
            case .inside: true
            case .beyond(let link): of(from) == .beyond(link: link) || service.hasFiles(beyond: link)
            case .elsewhere: false
            }
        }
    }

    /// Whether files the catalogue has in this folder are there: someone else's link, put where
    /// an author's folder was, does not lead to them.
    private func hasFiles(beyond folder: String) -> Bool {
        // Of all that begins with "folder/", as "0" comes right after "/".
        let paths = try? store.dbQueue.read {
            try String.fetchAll($0, sql: "SELECT path FROM bookFile WHERE path > ? AND path < ? LIMIT 50", arguments: [folder + "/", folder + "0"])
        }
        return paths?.contains { FileStamp.fileNumber(at: recordURL($0)) != nil } == true
    }

    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    /// Whether a file kept to undo an operation is there: a plain one, in the operation's own
    /// folder and not in one that a link leads to.
    func isKept(_ name: String, token: String) -> Bool {
        guard Self.isUndoFileName(name), Self.isUndoFileName(token), !leadsAway(undoFolder(token)) else { return false }
        var info = stat()
        return lstat(undoFolder(token).appendingPathComponent(name, isDirectory: false).path, &info) == 0
            && info.st_mode & S_IFMT == S_IFREG
    }

    /// Whether this folder, or the one it is in, is a link.
    func leadsAway(_ folder: URL) -> Bool {
        Self.isLink(folder) || Self.isLink(folder.deletingLastPathComponent())
    }

    /// Whether a merge of this library's could have written this record.
    func isOwn(_ intent: MergeIntent) throws -> Bool {
        guard Self.isUndoFileName(intent.token), intent.written.allSatisfy({ Self.isUndoFileName($0.original) }) else { return false }
        var places = Places(service: self)
        let origins = intent.moves.map(\.from) + intent.written.map(\.origin)
        if !origins.allSatisfy({ places.of($0) == .inside }) {
            // Files kept outside the library, or beyond a link, are in the catalogue.
            var known = Set<String>()
            for id in [intent.keptId] + intent.removedIds {
                known.formUnion(try store.files(bookId: id).flatMap { [$0.path, recordPath(store.url(for: $0))] })
            }
            guard origins.allSatisfy({ places.of($0) == .inside || known.contains($0) }) else { return false }
        }
        return intent.moves.allSatisfy { places.canHold($0.to, from: $0.from) }
            && intent.written.allSatisfy { $0.path == $0.origin || places.canHold($0.path, from: $0.origin) }
            && intent.madeFolders.allSatisfy { places.of($0) != .elsewhere }
    }

    /// The same for a change of folder layout. Where the folders were is looked up in the
    /// catalogue by what puts them back.
    func isOwn(_ intent: LayoutIntent) -> Bool {
        var places = Places(service: self)
        return intent.moves.allSatisfy { places.of($0.from) != .elsewhere && places.canHold($0.to, from: $0.from) }
            && intent.madeFolders.allSatisfy { places.of($0) != .elsewhere }
    }

    /// The same for the files of a save, or of an order of parts. Where they were is looked up
    /// in the catalogue too.
    func areOwn(_ files: [PartsOrderIntent.File]) -> Bool {
        var places = Places(service: self)
        return files.allSatisfy { $0.from == $0.to || places.canHold($0.to, from: $0.from) }
    }

    /// Why a record is not acted on.
    static func notOwn(_ url: URL) -> String {
        "the record of it does not fit this library, so nothing was moved (\(url.path))"
    }
}
