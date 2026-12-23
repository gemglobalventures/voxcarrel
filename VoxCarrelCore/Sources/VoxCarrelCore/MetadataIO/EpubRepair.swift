import Foundation
import ZIPFoundation

/// Mends what can be mended in an EPUB without changing anything a reader sees: how it
/// is packed, what its own list names, the kinds it declares, the details every EPUB
/// must state. No page, picture or style is touched: each is carried over byte for byte.
///
/// The change is made on a copy, the copy is checked from scratch, and only then put
/// in the file's place (`SafeFileUpdate`).
public enum EpubRepair {
    public enum Failure: Error, Equatable {
        /// Nothing found in the file is among what this mends.
        case nothingToMend
        /// The file is damaged, protected or laid out as fixed pages: left alone.
        case leftAlone
        /// The mended copy was not as it should be, and was thrown away. The file is
        /// as it was.
        case notAsExpected(String)
    }

    public struct Outcome: Equatable, Sendable {
        /// What was found before and is no longer.
        public var mended: [FileFinding]
        /// What is still found.
        public var remaining: [FileFinding]
    }

    /// The kind each ending is declared as when this declares it.
    static let kind: [String: String] = [
        "xhtml": "application/xhtml+xml", "html": "application/xhtml+xml", "htm": "application/xhtml+xml",
        "css": "text/css", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif",
        "svg": "image/svg+xml", "webp": "image/webp", "ncx": "application/x-dtbncx+xml",
        "ttf": "font/ttf", "otf": "font/otf", "woff": "font/woff", "woff2": "font/woff2",
    ]

    /// Whether anything found is among what `repair` mends.
    public static func canMend(_ findings: [FileFinding]) -> Bool {
        !findings.contains { $0.fault == .damaged || $0.fault.isOnlyNoted } && findings.contains { mends($0) }
    }

    /// Whether a finding is one `repair` does something about. Of each kind of fault
    /// some part is left alone: a book inside a folder inside the archive, a language
    /// or a title (the owner's to give), files of a kind no book lists.
    static func mends(_ finding: FileFinding) -> Bool {
        let detail = finding.detail ?? ""
        switch finding.fault {
        case .contents: return detail.contains("does not name its contents list")
        case .packaging: return !detail.contains("inside a folder")
        case .details: return detail.contains("identifier") || detail.contains("date it was last changed")
        case .fileTypes: return detail.contains("(declared") || detail.contains("(listed twice)")
        case .unlistedFiles:
            return detail.contains(" more") || detail.components(separatedBy: ", ").contains {
                kind[($0 as NSString).pathExtension.lowercased()] != nil
            }
        default: return finding.fault.hasSafeRepair
        }
    }

    @discardableResult
    public static func repair(_ url: URL) throws -> Outcome {
        let before = EpubCheck.findings(for: url)
        guard !before.contains(where: { $0.fault == .damaged || $0.fault.isOnlyNoted }) else { throw Failure.leftAlone }
        guard canMend(before) else { throw Failure.nothingToMend }
        let was = try contents(of: url)
        let read = try EpubIO.read(url)
        var after: [FileFinding] = []
        try SafeFileUpdate.update(url) { copy in
            try rebuild(copy)
        } verify: { copy in
            do { try EpubIO.validate(copy) } catch { throw Failure.notAsExpected("it does not open as an EPUB") }
            after = EpubCheck.findings(for: copy)
            let known = Set(before.map(\.fault))
            if let new = after.first(where: { !known.contains($0.fault) }) {
                throw Failure.notAsExpected("it has a fault the file did not have: \(new.fault.rawValue)")
            }
            // Every page, picture and style is there, and is what it was.
            let now = try contents(of: copy)
            guard now.entries == was.entries else { throw Failure.notAsExpected("what the book holds is not what it held") }
            let reread = try EpubIO.read(copy)
            guard reread.metadata == read.metadata, reread.cover == read.cover else {
                throw Failure.notAsExpected("its details or its cover are not what they were")
            }
        }
        let left = Set(after.map(\.fault))
        return Outcome(mended: before.filter { !left.contains($0.fault) }, remaining: after)
    }

    // MARK: What a book holds

    struct Held: Equatable {
        var sum: UInt32
        var size: UInt64
    }

    /// Every file of the book but the ones a repair may rewrite or drop (the mimetype
    /// entry, the package file, the Finder's own), each with its check sum and size.
    static func contents(of url: URL) throws -> (entries: [String: Held], package: String) {
        let archive = try Archive(url: url, accessMode: .read)
        let package = try EpubIO.Package(archive: archive).opfPath
        var entries: [String: Held] = [:]
        for entry in archive where entry.type == .file {
            let path = entry.path
            if path == "mimetype" || path == package || isJunk(path) { continue }
            entries[path] = Held(sum: entry.checksum, size: UInt64(entry.uncompressedSize))
        }
        return (entries, package)
    }

    static func isJunk(_ path: String) -> Bool {
        path.hasPrefix("__MACOSX/") || path.hasSuffix(".DS_Store")
    }

    // MARK: The mending

    /// Writes the book again at `copy`: the mimetype entry first and stored, the
    /// Finder's files left out, the package file mended, everything else as it was.
    static func rebuild(_ copy: URL) throws {
        let fresh = copy.deletingLastPathComponent().appendingPathComponent(".voxcarrel-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: fresh) }
        do {
            let source = try Archive(url: copy, accessMode: .read)
            let package = try EpubIO.Package(archive: source)
            guard !package.hasInternalDTDSubset else { throw Failure.leftAlone }
            var paths: Set<String> = []
            for entry in source where entry.type == .file && !isJunk(entry.path) { paths.insert(entry.path) }
            mend(package, paths: paths)
            let packageData = package.serialized()

            let target = try Archive(url: fresh, accessMode: .create)
            func add(_ path: String, _ data: Data, _ method: CompressionMethod) throws {
                try target.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: method) { position, size in
                    data.subdata(in: Int(position)..<Int(position) + size)
                }
            }
            try add("mimetype", Data("application/epub+zip".utf8), .none)
            for entry in source where entry.type == .file {
                let path = entry.path
                if path == "mimetype" || isJunk(path) { continue }
                if path == package.opfPath {
                    try add(path, packageData, .deflate)
                    continue
                }
                var data = Data()
                _ = try source.extract(entry) { data.append($0) }
                try add(path, data, .deflate)
            }
        }
        _ = try FileManager.default.replaceItemAt(copy, withItemAt: fresh)
    }

    /// The package file put right, as far as that is safe.
    static func mend(_ package: EpubIO.Package, paths: Set<String>) {
        let manifest = package.manifest
        let spine = package.root.child("spine")
        func items() -> [XMLElement] { manifest.childElements.filter { $0.localName == "item" } }
        func place(_ item: XMLElement) -> String? {
            guard let href = item.attr("href"), !href.contains("://") else { return nil }
            return package.archivePath(forHref: href)
        }
        func isRead(_ id: String?) -> Bool {
            guard let id, let spine else { return false }
            return spine.childElements.contains { $0.attr("idref") == id }
        }

        // Named in the list and not in the book: taken off the list, and out of the
        // reading order, where a reader would have found nothing.
        for item in items() {
            guard let href = item.attr("href"), !href.contains("://") else { continue }
            guard let path = package.archivePath(forHref: href), paths.contains(path) else {
                if let id = item.attr("id"), let spine {
                    for reference in spine.childElements where reference.attr("idref") == id { package.remove(reference) }
                }
                package.remove(item)
                continue
            }
        }

        // Listed twice: the second listing goes, unless the reading order uses it.
        var seen: Set<String> = []
        for item in items() {
            guard let path = place(item) else { continue }
            if !seen.insert(path).inserted, !isRead(item.attr("id")) { package.remove(item) }
        }

        // Declared as a kind it is not.
        for item in items() {
            let ending = ((item.attr("href") ?? "") as NSString).pathExtension.lowercased()
            guard let allowed = EpubCheck.kinds[ending], let right = kind[ending] else { continue }
            if !allowed.contains((item.attr("media-type") ?? "").lowercased()) { item.setAttr("media-type", right) }
        }

        // In the book and not on the list: listed, when it is of a kind a book holds
        // and not one a link names, which belongs off the list.
        let listed = Set(items().compactMap(place))
        var ids = Set(items().compactMap { $0.attr("id") })
        let folder = (package.opfPath as NSString).deletingLastPathComponent
        var number = 1
        let linked = EpubCheck.Package.linked(in: package.root, from: folder)
        for path in paths.sorted() where !listed.contains(path) && !linked.contains(path) {
            guard path != package.opfPath, path != "mimetype", !path.hasPrefix("META-INF/"),
                  let right = kind[(path as NSString).pathExtension.lowercased()], let href = relative(path, from: folder)
            else { continue }
            while ids.contains("added-\(number)") { number += 1 }
            let id = "added-\(number)"
            ids.insert(id)
            let item = XMLElement(name: items().first?.name ?? package.qualified("item", in: manifest), uri: EpubIO.opf)
            item.setAttr("id", id)
            item.setAttr("href", href)
            item.setAttr("media-type", right)
            package.append(item, to: manifest)
        }

        // The reading order names the older contents list, when there is one.
        if let spine, let ncx = items().first(where: { ($0.attr("media-type") ?? "").lowercased() == "application/x-dtbncx+xml" }),
           let id = ncx.attr("id"), spine.attr("toc") != id {
            spine.setAttr("toc", id)
        }

        // An identifier, marked as the book's own; and for an EPUB 3 the date it was
        // last changed. A language and a title are the owner's to give.
        let identifiers = package.dcElements("identifier").filter { !($0.stringValue ?? "").trimmed.isEmpty }
        let marked = package.root.attr("unique-identifier") ?? ""
        if identifiers.isEmpty {
            let made = package.makeDC("identifier", "urn:uuid:\(UUID().uuidString.lowercased())")
            made.setAttr("id", "book-id")
            package.append(made)
            package.root.setAttr("unique-identifier", "book-id")
        } else if marked.isEmpty || !identifiers.contains(where: { $0.attr("id") == marked }) {
            if let own = identifiers.first(where: { !($0.attr("id") ?? "").isEmpty }), let id = own.attr("id") {
                package.root.setAttr("unique-identifier", id)
            } else {
                identifiers[0].setAttr("id", "book-id")
                package.root.setAttr("unique-identifier", "book-id")
            }
        }
        if package.isEPUB3, !package.metas.contains(where: { $0.attr("property") == "dcterms:modified" && !($0.stringValue ?? "").trimmed.isEmpty }) {
            let stamp = ISO8601DateFormatter().string(from: Date())
            package.append(package.makeMeta(["property": "dcterms:modified"], text: stamp))
        }
    }

    /// How a place in the archive is named from a folder in it, with what a name may
    /// not hold written as percent signs. Nil when the name cannot be made.
    static func relative(_ path: String, from folder: String) -> String? {
        let target = path.split(separator: "/").map(String.init)
        let base = folder.split(separator: "/").map(String.init)
        var shared = 0
        while shared < base.count, shared < target.count - 1, base[shared] == target[shared] { shared += 1 }
        let pieces = Array(repeating: "..", count: base.count - shared) + target[shared...]
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "#?%")
        let written = pieces.compactMap { $0 == ".." ? $0 : $0.addingPercentEncoding(withAllowedCharacters: allowed) }
        return written.count == pieces.count ? written.joined(separator: "/") : nil
    }
}
