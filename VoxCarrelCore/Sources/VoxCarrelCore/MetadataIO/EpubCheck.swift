import Foundation
import ZIPFoundation

/// What is wrong with an EPUB, found by reading how it is put together: its archive,
/// its package file, its contents list and what its pages declare. The book's prose
/// is not judged, and nothing is changed.
public enum EpubCheck {
    /// Files that may be in an EPUB without being named in its list.
    static let unlistedAllowed: Set<String> = ["mimetype", "iTunesMetadata.plist", "iTunesArtwork", "com.apple.ibooks.display-options.xml"]
    /// How fonts are scrambled in books that are not protected: named in
    /// `encryption.xml`, and no bar to anything.
    static let fontScrambling: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
    /// The kind each ending is to be declared as. An ending not here is not judged.
    static let kinds: [String: Set<String>] = [
        "xhtml": ["application/xhtml+xml"], "html": ["application/xhtml+xml", "text/html"], "htm": ["application/xhtml+xml", "text/html"],
        "css": ["text/css"], "jpg": ["image/jpeg"], "jpeg": ["image/jpeg"], "png": ["image/png"], "gif": ["image/gif"],
        "svg": ["image/svg+xml"], "webp": ["image/webp"], "ncx": ["application/x-dtbncx+xml"],
    ]
    /// The most names given in one finding.
    static let namesShown = 5

    public static func findings(for url: URL) -> [FileFinding] {
        guard let archive = try? Archive(url: url, accessMode: .read) else {
            return [FileFinding(.damaged, "It is not an archive that can be opened.")]
        }
        var paths: [String: Entry] = [:]
        var junk: [String] = []
        for entry in archive where entry.type == .file {
            let path = entry.path
            if path.hasPrefix("__MACOSX/") || path.hasSuffix(".DS_Store") { junk.append(path) } else { paths[path] = entry }
        }

        var found: [FileFinding] = []
        // Damage first: nothing else can be trusted of a damaged archive.
        var damaged: [String] = []
        for entry in archive where entry.type == .file {
            let sum = try? archive.extract(entry, skipCRC32: false) { _ in }
            if sum != entry.checksum { damaged.append(entry.path) }
        }
        if !damaged.isEmpty { return [FileFinding(.damaged, named(damaged))] }

        // How it is packed.
        var packing: [String] = []
        if (try? EpubIO.checkMimetypeRule(url)) == nil { packing.append("the mimetype entry is not first and stored as it is") }
        if !junk.isEmpty { packing.append("it holds the Finder's own files") }
        if paths["META-INF/container.xml"] == nil {
            if paths.keys.contains(where: { $0.hasSuffix("/META-INF/container.xml") }) {
                return [FileFinding(.packaging, "The book is inside a folder inside the archive.")]
            }
            return [FileFinding(.damaged, "It has no META-INF/container.xml.")]
        }
        if !packing.isEmpty { found.append(FileFinding(.packaging, sentence(packing))) }

        guard let package = try? Package(archive: archive, paths: Set(paths.keys)) else {
            return found + [FileFinding(.damaged, "Its package file cannot be read.")]
        }

        // Protected, or pages laid out as pictures: said, and nothing else is.
        if paths["META-INF/rights.xml"] != nil || isProtected(archive) { return [FileFinding(.protected)] }
        if package.isFixedLayout { return found + [FileFinding(.fixedLayout)] }

        // What it lists against what it holds.
        let listed = Set(package.items.compactMap(\.path))
        let missing = package.items.filter { $0.path.map { paths[$0] == nil } ?? false }.map(\.href)
        if !missing.isEmpty { found.append(FileFinding(.missingFiles, named(missing))) }
        let unlisted = paths.keys.filter {
            !listed.contains($0) && !package.linked.contains($0) && $0 != package.path
                && !$0.hasPrefix("META-INF/") && !unlistedAllowed.contains($0)
        }.sorted()
        if !unlisted.isEmpty { found.append(FileFinding(.unlistedFiles, named(unlisted))) }

        // Kinds, and anything listed twice.
        var kindFaults: [String] = []
        var seenIds: Set<String> = [], seenPaths: Set<String> = []
        for item in package.items {
            if !item.id.isEmpty, !seenIds.insert(item.id).inserted { kindFaults.append("\(item.href) (its id is used twice)") }
            if let path = item.path, !seenPaths.insert(path).inserted { kindFaults.append("\(item.href) (listed twice)") }
            let ending = (item.href as NSString).pathExtension.lowercased()
            if let right = kinds[ending], !right.contains(item.kind.lowercased()) {
                kindFaults.append("\(item.href) (declared \(item.kind.isEmpty ? "as nothing" : item.kind))")
            }
        }
        if !kindFaults.isEmpty { found.append(FileFinding(.fileTypes, named(kindFaults))) }

        // Contents.
        if let fault = contentsFault(package, archive: archive, paths: paths) { found.append(FileFinding(.contents, fault)) }

        // Cover.
        var coverFaults: [String] = []
        let coverImages = package.items.filter { $0.properties.contains("cover-image") }
        if coverImages.count > 1 { coverFaults.append("two pictures are each declared the cover") }
        if let named = package.coverMeta {
            if let item = package.items.first(where: { $0.id == named }) {
                if let path = item.path, paths[path] == nil { coverFaults.append("the cover it names is not in the book") }
                else if !item.kind.lowercased().hasPrefix("image/") { coverFaults.append("what it names as the cover is not a picture") }
            } else {
                coverFaults.append("the cover it names is not in its list")
            }
        }
        if !coverFaults.isEmpty { found.append(FileFinding(.cover, sentence(coverFaults))) }

        // Details every EPUB must state.
        var lacking: [String] = []
        if package.titles.isEmpty { lacking.append("a title") }
        if package.languages.isEmpty { lacking.append("a language") }
        if package.identifiers.isEmpty {
            lacking.append("an identifier")
        } else if !package.identifiers.contains(where: { !$0.id.isEmpty && $0.id == package.uniqueIdentifier }) {
            lacking.append("an identifier marked as the book's own")
        }
        if package.isEPUB3, !package.hasModified { lacking.append("the date it was last changed") }
        if !lacking.isEmpty { found.append(FileFinding(.details, "It does not state " + list(lacking) + ".")) }

        // Pages that do not say how their letters are kept, and need to.
        var unsaid: [String] = []
        for item in package.items where item.kind.lowercased() == "application/xhtml+xml" {
            guard let path = item.path, let entry = paths[path], entry.uncompressedSize < 8 * 1024 * 1024 else { continue }
            var data = Data()
            guard (try? archive.extract(entry) { data.append($0) }) != nil else { continue }
            if needsEncodingSaid(data) { unsaid.append(item.href) }
        }
        if !unsaid.isEmpty { found.append(FileFinding(.encoding, named(unsaid))) }
        return found
    }

    // MARK: Pieces

    /// True when a page declares no encoding, has no mark of one at its start, and
    /// its bytes are not UTF-8, which is what a page that says nothing is taken to be:
    /// a reader can only guess, and may guess wrong.
    static func needsEncodingSaid(_ data: Data) -> Bool {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) || data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return false }
        guard data.contains(where: { $0 >= 0x80 }) else { return false }
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        if let declaration = head.range(of: "<?xml"), let end = head.range(of: "?>", range: declaration.upperBound..<head.endIndex),
           head[declaration.upperBound..<end.lowerBound].contains("encoding") { return false }
        if head.contains("charset=") { return false }
        return String(data: data, encoding: .utf8) == nil
    }

    /// True when something other than a font is scrambled.
    static func isProtected(_ archive: Archive) -> Bool {
        guard let entry = archive["META-INF/encryption.xml"] else { return false }
        var data = Data()
        guard (try? archive.extract(entry) { data.append($0) }) != nil, let document = try? XMLDocument(data: data),
              let methods = try? document.nodes(forXPath: "//*[local-name()='EncryptionMethod']/@Algorithm")
        else { return true }
        return methods.contains { !fontScrambling.contains($0.stringValue ?? "") }
    }

    /// What is wrong with the contents list, or nil.
    static func contentsFault(_ package: Package, archive: Archive, paths: [String: Entry]) -> String? {
        let nav = package.items.first { $0.properties.contains("nav") }
        let ncx = package.items.first { $0.kind.lowercased() == "application/x-dtbncx+xml" }
        if nav == nil, ncx == nil { return "It has no contents list." }
        var faults: [String] = []
        if package.isEPUB3, nav == nil { faults.append("it has only the older form of contents list") }
        if let ncx, package.spineContents != ncx.id {
            faults.append("its reading order does not name its contents list")
        }
        // Where the entries lead.
        var targets: [String] = []
        var folder = ""
        if let ncx, let path = ncx.path, let entry = paths[path], let document = xml(entry, in: archive) {
            folder = (path as NSString).deletingLastPathComponent
            targets = ((try? document.nodes(forXPath: "//*[local-name()='navPoint']/*[local-name()='content']/@src")) ?? []).compactMap(\.stringValue)
            if targets.isEmpty, nav == nil { return "Its contents list is empty." }
        } else if let nav, let path = nav.path, let entry = paths[path], let document = xml(entry, in: archive) {
            folder = (path as NSString).deletingLastPathComponent
            targets = ((try? document.nodes(forXPath: "//*[local-name()='nav']//*[local-name()='a']/@href")) ?? []).compactMap(\.stringValue)
            if targets.isEmpty { return "Its contents list is empty." }
        }
        var dead = 0
        for target in targets {
            let file = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard !file.isEmpty, !file.contains("://") else { continue }
            if let path = Package.resolve(file, from: folder), paths[path] == nil { dead += 1 }
        }
        if dead > 0 { faults.append(dead == 1 ? "one of its entries leads nowhere" : "\(dead) of its entries lead nowhere") }
        return faults.isEmpty ? nil : sentence(faults)
    }

    static func xml(_ entry: Entry, in archive: Archive) -> XMLDocument? {
        var data = Data()
        guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
        return try? XMLDocument(data: data)
    }

    // MARK: Wording

    static func named(_ names: [String]) -> String {
        let shown = names.prefix(namesShown).joined(separator: ", ")
        return names.count > namesShown ? "\(shown), and \(names.count - namesShown) more" : shown
    }

    static func list(_ things: [String]) -> String {
        switch things.count {
        case 0: ""
        case 1: things[0]
        default: things.dropLast().joined(separator: ", ") + " or " + things[things.count - 1]
        }
    }

    static func sentence(_ parts: [String]) -> String {
        let joined = parts.joined(separator: "; ")
        return joined.prefix(1).uppercased() + joined.dropFirst() + "."
    }

    // MARK: The package file, as far as checking needs it

    /// One file the book lists.
    struct Item {
        var id: String
        var href: String
        var kind: String
        var properties: Set<String>
        /// Where it is in the archive; nil for one kept elsewhere, or named so as to
        /// climb out of the book.
        var path: String?
    }

    struct Identifier {
        var id: String
        var text: String
    }

    struct Package {
        var path: String
        var version: String
        var uniqueIdentifier: String
        var items: [Item] = []
        /// The files of the book its links name (`Package.linked`).
        var linked: Set<String> = []
        var titles: [String] = []
        var languages: [String] = []
        var identifiers: [Identifier] = []
        var hasModified = false
        var isFixedLayout = false
        /// The id the old way of naming the cover gives.
        var coverMeta: String?
        /// The id the reading order names as the contents list.
        var spineContents: String?
        var isEPUB3: Bool { version.hasPrefix("3") }

        init(archive: Archive, paths: Set<String>) throws {
            guard let containerEntry = archive["META-INF/container.xml"], let container = EpubCheck.xml(containerEntry, in: archive),
                  let path = try container.nodes(forXPath: "//*[local-name()='rootfile']/@full-path").first?.stringValue,
                  let entry = archive[path]
            else { throw EpubError.missing("package") }
            self.path = path
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            let document = try XMLDocument(data: data)
            guard let root = document.rootElement() else { throw EpubError.invalid("package") }
            version = root.attribute(forName: "version")?.stringValue ?? "2.0"
            uniqueIdentifier = root.attribute(forName: "unique-identifier")?.stringValue ?? ""
            let folder = (path as NSString).deletingLastPathComponent
            func text(_ node: XMLNode) -> String { (node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            func attribute(_ element: XMLElement, _ name: String) -> String { element.attribute(forName: name)?.stringValue ?? "" }
            for case let element as XMLElement in try document.nodes(forXPath: "/*/*[local-name()='manifest']/*[local-name()='item']") {
                let href = attribute(element, "href")
                let remote = href.contains("://")
                items.append(Item(
                    id: attribute(element, "id"), href: href, kind: attribute(element, "media-type"),
                    properties: Set(attribute(element, "properties").split(separator: " ").map(String.init)),
                    path: remote ? nil : Package.resolve(href, from: folder)))
            }
            linked = Package.linked(in: root, from: folder)
            for case let element as XMLElement in try document.nodes(forXPath: "/*/*[local-name()='metadata']/*") {
                switch element.localName {
                case "title" where !text(element).isEmpty: titles.append(text(element))
                case "language" where !text(element).isEmpty: languages.append(text(element))
                case "identifier" where !text(element).isEmpty:
                    identifiers.append(Identifier(id: attribute(element, "id"), text: text(element)))
                case "meta":
                    if attribute(element, "property") == "dcterms:modified", !text(element).isEmpty { hasModified = true }
                    if attribute(element, "property") == "rendition:layout", text(element) == "pre-paginated" { isFixedLayout = true }
                    if attribute(element, "name") == "cover" {
                        coverMeta = attribute(element, "content")
                    }
                default: break
                }
            }
            if let spine = try document.nodes(forXPath: "/*/*[local-name()='spine']").first as? XMLElement {
                spineContents = spine.attribute(forName: "toc")?.stringValue
            }
        }

        /// The files a package names by a `link` and not in its list, such as a record
        /// of the book (`onix.xml` in those of Standard Ebooks). They are no part of
        /// what is read, and the rules of EPUB 3 have them left off the list.
        static func linked(in package: XMLElement, from folder: String) -> Set<String> {
            let links = (try? package.nodes(forXPath: ".//*[local-name()='link']/@href")) ?? []
            return Set(links.compactMap { link in
                let href = String((link.stringValue ?? "").prefix { $0 != "#" })
                return href.isEmpty || href.contains("://") ? nil : resolve(href, from: folder)
            })
        }

        /// The place in the archive a name leads to from a folder: percent signs read,
        /// "." and ".." followed. Nil when it would climb out of the archive.
        static func resolve(_ href: String, from folder: String) -> String? {
            let decoded = href.removingPercentEncoding ?? href
            var parts = folder.split(separator: "/").map(String.init)
            for piece in decoded.split(separator: "/") {
                switch piece {
                case ".": continue
                case "..":
                    if parts.isEmpty { return nil }
                    parts.removeLast()
                default: parts.append(String(piece))
                }
            }
            return parts.isEmpty ? nil : parts.joined(separator: "/")
        }
    }
}
