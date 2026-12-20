import Foundation

/// One thing that can be wrong with a book's file, as found by opening the file and
/// reading it. What each is called and what it breaks is said where it is shown.
public enum FileFault: String, Codable, Sendable, CaseIterable {
    // Any file.
    /// It cannot be opened and read as the kind of file its name says it is.
    case unreadable
    /// What it holds is no longer what it held when it came into the library.
    case changed

    // Audio.
    /// It says it holds more than is there: the end of the file is missing.
    case cutShort
    /// It holds no sound.
    case empty
    /// It is far smaller than sound of the length it states can be.
    case tooSmall
    /// A book in one file, with no chapters to move about in it by.
    case noChapters

    // EPUB.
    /// The archive, or something in it, is damaged, or the book's own list of what it
    /// holds cannot be read.
    case damaged
    /// It is put together in a way strict readers refuse.
    case packaging
    /// It holds files its own list does not name.
    case unlistedFiles
    /// Its list names files it does not hold.
    case missingFiles
    /// It has no contents list, or one that leads nowhere.
    case contents
    /// Its cover is declared wrongly.
    case cover
    /// Details every EPUB must state are missing.
    case details
    /// Pages that do not say how their letters are written down, and hold letters
    /// that need it said.
    case encoding
    /// Files declared as a kind they are not, or listed twice.
    case fileTypes
    /// It is protected against copying. Reported, and never a fault to be mended.
    case protected
    /// Its pages are laid out as pictures of pages. Reported, never mended.
    case fixedLayout

    /// True for what is said of a file without calling it faulty.
    public var isOnlyNoted: Bool { self == .protected || self == .fixedLayout }

    /// True for a fault that means the file may not open or play at all.
    public var isGrave: Bool {
        switch self {
        case .unreadable, .cutShort, .empty, .tooSmall, .damaged: true
        default: false
        }
    }

    /// True for a fault of an EPUB that readers and shops trip over, short of the
    /// file not opening.
    public var isEbookFault: Bool {
        switch self {
        case .packaging, .unlistedFiles, .missingFiles, .contents, .cover, .details, .encoding, .fileTypes: true
        default: false
        }
    }

    /// True for a fault `EpubRepair` can mend without changing what a reader sees.
    public var hasSafeRepair: Bool {
        switch self {
        case .packaging, .unlistedFiles, .missingFiles, .details, .fileTypes: true
        default: false
        }
    }
}

/// A fault found in a file, and what was seen: the names of the files concerned, or
/// the detail that is missing. Plain words, shown as they are.
public struct FileFinding: Codable, Equatable, Sendable {
    public var fault: FileFault
    public var detail: String?

    public init(_ fault: FileFault, _ detail: String? = nil) {
        self.fault = fault
        self.detail = detail
    }

    /// A fault this code does not know (written by a later version) is not read at all.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fault = try c.decode(FileFault.self, forKey: .fault)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
    }
}

/// What reading a file through found, with the size and date of the file as it was
/// then: so that the same file is not read through again at every check, and one
/// that has changed since is.
public struct FileChecked: Codable, Equatable, Sendable {
    public var size: Int64
    /// When the file was last modified, in seconds since the reference date.
    public var modified: Double
    public var findings: [FileFinding]

    public init(size: Int64, modified: Double, findings: [FileFinding]) {
        self.size = size
        self.modified = modified
        self.findings = findings
    }

    /// For the file at `url` as it is now; nil when it cannot be looked at.
    public init?(fileAt url: URL, findings: [FileFinding]) {
        guard let stamp = QuickFileStamp(of: url) else { return nil }
        self.init(size: stamp.size, modified: stamp.modified, findings: findings)
    }

    /// Findings a later version wrote and this one cannot read are left out, never
    /// allowed to make the rest unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decode(Int64.self, forKey: .size)
        modified = try c.decode(Double.self, forKey: .modified)
        var list = try c.nestedUnkeyedContainer(forKey: .findings)
        var read: [FileFinding] = []
        while !list.isAtEnd {
            if let finding = try? list.decode(FileFinding.self) { read.append(finding) } else { _ = try? list.decode(Skipped.self) }
        }
        findings = read
    }

    private struct Skipped: Decodable {}

    /// Whether the file at `url` is still the one that was read.
    public func describes(fileAt url: URL) -> Bool {
        guard let now = QuickFileStamp(of: url) else { return false }
        return now.size == size && abs(now.modified - modified) < 0.001
    }

    /// Whether what was found may be a false alarm of an earlier version: until 1.2 a
    /// file the book names by a link was said to be one it does not name. A book said
    /// to hold such files is read again each time; few do.
    var isOutOfDate: Bool { findings.contains { $0.fault == .unlistedFiles } }
}
