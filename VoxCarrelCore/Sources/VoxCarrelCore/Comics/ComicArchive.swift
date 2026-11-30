import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Reads what a comic archive holds without changing it: the names of its pages, its
/// first page, and its `ComicInfo.xml`. A CBZ is a zip and is opened here; a CBR (rar)
/// or CB7 (7-zip), or a file that is one of those under another ending, is read with
/// the `bsdtar` every Mac has. Nothing is ever written to an archive.
public struct ComicArchive: Sendable {
    public enum Problem: Error, Equatable, Sendable {
        /// The file could not be opened as any archive this Mac can read.
        case unreadable
    }

    /// What was found inside.
    public struct Contents: Equatable, Sendable {
        public var info: ComicInfo?
        /// The first page, as a picture a cover can be made of.
        public var cover: CoverImage?
        public var pageCount: Int
    }

    /// The endings of the pictures that are pages.
    static let pageEndings: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "avif", "bmp", "tif", "tiff", "jxl"]
    /// A first page larger than this is not taken as a cover.
    static let maxCoverBytes = 60_000_000
    static let tool = URL(fileURLWithPath: "/usr/bin/bsdtar")

    /// How long the outside tool is given for one archive.
    let limit: TimeInterval

    public init(limit: TimeInterval = 30) {
        self.limit = limit
    }

    public func read(_ url: URL) throws -> Contents {
        if let contents = try? readZip(url) { return contents }
        return try readWithTool(url)
    }

    // MARK: Choosing among the names

    /// The pages among an archive's entries, in reading order: pictures, not hidden
    /// files nor what macOS adds to a zip, sorted as Finder sorts names.
    static func pages(among names: [String]) -> [String] {
        names.filter { name in
            let parts = name.split(separator: "/").map(String.init)
            guard let last = parts.last, !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" })
            else { return false }
            return pageEndings.contains((last as NSString).pathExtension.lowercased())
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The details file among an archive's entries: the one nearest the top.
    static func infoEntry(among names: [String]) -> String? {
        names.filter { ($0 as NSString).lastPathComponent.lowercased() == ComicInfo.fileName.lowercased() }
            .min { $0.split(separator: "/").count < $1.split(separator: "/").count }
    }

    /// A page as a cover: as it is when it is a JPEG or a PNG, and otherwise made into
    /// a JPEG, so that every cover is of a kind everything else here can show.
    static func cover(from data: Data) -> CoverImage? {
        guard let mime = CoverImage.sniffedMIME(data) else { return nil }
        if mime == "image/jpeg" || mime == "image/png" { return CoverImage(data: data, mime: mime) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return CoverImage(data: out as Data, mime: "image/jpeg")
    }

    // MARK: A zip

    private func readZip(_ url: URL) throws -> Contents {
        let archive = try Archive(url: url, accessMode: .read)
        var sizes: [String: UInt64] = [:]
        for entry in archive where entry.type == .file { sizes[entry.path] = entry.uncompressedSize }
        let names = Array(sizes.keys)
        func data(_ name: String, atMost limit: Int) -> Data? {
            guard let entry = archive[name], let size = sizes[name], size <= UInt64(limit) else { return nil }
            var out = Data()
            guard (try? archive.extract(entry) { out.append($0) }) != nil else { return nil }
            return out
        }
        let pages = Self.pages(among: names)
        return Contents(
            info: Self.infoEntry(among: names).flatMap { data($0, atMost: ComicInfo.maxBytes) }.flatMap(ComicInfo.init(xml:)),
            cover: pages.first.flatMap { data($0, atMost: Self.maxCoverBytes) }.flatMap(Self.cover(from:)),
            pageCount: pages.count)
    }

    // MARK: Any other archive

    private func readWithTool(_ url: URL) throws -> Contents {
        guard let listing = run(["-tf", url.path], atMost: 20_000_000),
              let text = String(data: listing, encoding: .utf8) ?? String(data: listing, encoding: .isoLatin1)
        else { throw Problem.unreadable }
        let names = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasSuffix("/") }
        guard !names.isEmpty else { throw Problem.unreadable }
        func data(_ name: String, atMost limit: Int) -> Data? {
            run(["-xOf", url.path, "--", Self.asPattern(name)], atMost: limit)
        }
        let pages = Self.pages(among: names)
        return Contents(
            info: Self.infoEntry(among: names).flatMap { data($0, atMost: ComicInfo.maxBytes) }.flatMap(ComicInfo.init(xml:)),
            cover: pages.first.flatMap { data($0, atMost: Self.maxCoverBytes) }.flatMap(Self.cover(from:)),
            pageCount: pages.count)
    }

    /// An entry's name as the tool wants it asked for: the tool reads what it is given
    /// as a pattern, so the characters a pattern is made of are marked as themselves.
    static func asPattern(_ name: String) -> String {
        var out = ""
        for character in name {
            if "\\*?[]".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }

    /// What the tool writes for these arguments; nil when it fails, takes too long or
    /// writes more than `atMost` bytes. Its output goes to a file, not a pipe: a pipe
    /// nobody is reading fills up and stops the program writing to it.
    private func run(_ arguments: [String], atMost: Int) -> Data? {
        guard FileManager.default.isExecutableFile(atPath: Self.tool.path) else { return nil }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("voxcarrel-comic-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: kept.path, contents: nil),
              let output = try? FileHandle(forWritingTo: kept)
        else { return nil }
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: kept)
        }
        let process = Process()
        process.executableURL = Self.tool
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(limit)
        while process.isRunning {
            let written = (try? kept.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if Date() > deadline || written > atMost {
                process.terminate()
                process.waitUntilExit()
                return nil
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard process.terminationStatus == 0, let data = try? Data(contentsOf: kept), data.count <= atMost else { return nil }
        return data
    }
}
