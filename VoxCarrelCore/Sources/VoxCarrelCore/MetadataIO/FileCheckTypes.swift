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
    /// Stretches of the sound are damaged: a player freezes or skips there.
    case soundDamaged
    /// The parts of the book are not all the same format.
    case mixedFormats
    /// The index is stored at the end of the file, so players are slow to open it.
    case indexAtEnd
    /// The length the file states does not match the sound.
    case wrongLength
    /// The file's chapter lists disagree with each other.
    case chaptersDisagree
    /// The chapters are broken: a player shows none, or the wrong ones.
    case chaptersBroken
    /// A part of a book in several files is not there.
    case partMissing
    /// A part of a book in several files is there twice.
    case partDuplicated
    /// The parts are in the wrong order.
    case partsOrder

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
    public var isOnlyNoted: Bool { self == .protected || self == .fixedLayout || self == .indexAtEnd }

    /// True for a fault of how the file is put together, which a mend can put right
    /// without touching the sound.
    public var isAudioStructure: Bool {
        switch self {
        case .indexAtEnd, .wrongLength, .chaptersDisagree, .chaptersBroken: true
        default: false
        }
    }

    /// True for a fault of how a book's files fit together as parts.
    public var isPartsFault: Bool {
        switch self {
        case .partMissing, .partDuplicated, .partsOrder: true
        default: false
        }
    }

    /// True for a fault found by comparing a book's files, which is kept on the first of them.
    var isFoundAcrossParts: Bool { isPartsFault || self == .mixedFormats }

    /// True for a fault of audio that BookMend can mend. A missing part cannot be.
    public var isMendable: Bool {
        switch self {
        case .soundDamaged, .mixedFormats, .indexAtEnd, .wrongLength, .chaptersDisagree, .chaptersBroken,
             .partDuplicated, .partsOrder: true
        default: false
        }
    }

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

/// A stretch of a book's sound, in seconds from its start.
public struct FileSpan: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    /// The pieces of the file that hold the stretch, as BookMend counts them: kept by a
    /// listen, so that its result can be made again. Nil elsewhere.
    public var packets: Range<Int>?

    public init(start: Double, end: Double, packets: Range<Int>? = nil) {
        self.start = start
        self.end = end
        self.packets = packets
    }
}

/// A fault found in a file, and what was seen: the names of the files concerned, or
/// the detail that is missing. Plain words, shown as they are.
public struct FileFinding: Codable, Equatable, Sendable {
    public var fault: FileFault
    public var detail: String?
    /// Where the sound is damaged; nil for a fault that has no times.
    public var spans: [FileSpan]?
    /// For damaged sound: whether so much is lost that another copy is better. Nil otherwise.
    public var worthReplacing: Bool?
    /// How many stretches are damaged, and how many seconds in all, where `spans` names
    /// only the first of them; nil where it names every one.
    public var allStretches: Int?
    public var allSeconds: Double?

    public init(_ fault: FileFault, _ detail: String? = nil) {
        self.fault = fault
        self.detail = detail
    }

    public init(fault: FileFault, detail: String? = nil, spans: [FileSpan]? = nil, worthReplacing: Bool? = nil) {
        self.fault = fault
        self.detail = detail
        self.spans = spans
        self.worthReplacing = worthReplacing
    }

    /// A fault this code does not know (written by a later version) is not read at all.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fault = try c.decode(FileFault.self, forKey: .fault)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        // A field that is missing or unreadable is nil, never a reason to drop the finding.
        spans = try? c.decodeIfPresent([FileSpan].self, forKey: .spans)
        worthReplacing = try? c.decodeIfPresent(Bool.self, forKey: .worthReplacing)
        allStretches = try? c.decodeIfPresent(Int.self, forKey: .allStretches)
        allSeconds = try? c.decodeIfPresent(Double.self, forKey: .allSeconds)
    }

    /// The findings of a stored list that this code can read; the others are passed over.
    static func readable(in list: inout any UnkeyedDecodingContainer) -> [FileFinding] {
        var read: [FileFinding] = []
        while !list.isAtEnd {
            if let finding = try? list.decode(FileFinding.self) { read.append(finding) } else { _ = try? list.decode(Skipped.self) }
        }
        return read
    }

    private struct Skipped: Decodable {}
}

/// What listening through an audio file found, with the size and date the file had then.
/// The stamp is its own, so that a quick check keeps what a listen took minutes to find.
/// Only a file that was listened to from start to end has one, and a file with nothing
/// wrong has one with no findings.
public struct FileListen: Codable, Equatable, Sendable {
    public var size: Int64
    /// When the file was last modified, in seconds since the reference date.
    public var modified: Double
    /// What was found, with at most `mostSpans` stretches each.
    public var findings: [FileFinding]
    /// Which pieces of the file are damaged, as BookMend counts them, neighbours together.
    /// Nil when there would be more than `mostRanges`.
    public var damagedPackets: [Range<Int>]?
    /// Why the damage cannot be replaced with silence; nil when it can, or there is none.
    public var silenceRefused: String?

    /// How many stretches of damage a finding keeps, and how many ranges of damaged
    /// pieces a listen does, so that a catalogue row stays small.
    public static let mostSpans = 100
    public static let mostRanges = 1000

    public init(
        size: Int64, modified: Double, findings: [FileFinding], damagedPackets: [Range<Int>]?, silenceRefused: String? = nil
    ) {
        self.size = size
        self.modified = modified
        self.findings = findings
        self.damagedPackets = damagedPackets
        self.silenceRefused = silenceRefused
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decode(Int64.self, forKey: .size)
        modified = try c.decode(Double.self, forKey: .modified)
        var list = try c.nestedUnkeyedContainer(forKey: .findings)
        findings = FileFinding.readable(in: &list)
        damagedPackets = try? c.decodeIfPresent([Range<Int>].self, forKey: .damagedPackets)
        silenceRefused = try? c.decodeIfPresent(String.self, forKey: .silenceRefused)
    }

    /// Whether the file at `url` is still the one that was listened to.
    public func describes(fileAt url: URL) -> Bool {
        QuickFileStamp(of: url).map(describes) ?? false
    }

    /// The same, for a file whose size and date have been looked at already.
    func describes(_ now: QuickFileStamp) -> Bool {
        now.isSame(size: size, modified: modified)
    }

    /// The same listen, for the file once its tags were written: what is written there is
    /// no sound. It goes over only when the file was the one listened to right before the
    /// write; otherwise it is left as it is, and describes the file no longer.
    func carried(over rewrite: FileRewrite) -> FileListen {
        guard describes(rewrite.before) else { return self }
        var listen = self
        listen.size = rewrite.after.size
        listen.modified = rewrite.after.modified
        return listen
    }
}

/// The size and date of a file right before VoxCarrel wrote into it, and right after.
struct FileRewrite: Equatable {
    var before: QuickFileStamp
    var after: QuickFileStamp

    /// Does `write`, which changes the file at `url`, and notes the file on either side of
    /// it: nothing else is done in between, so that a change made from outside is not
    /// taken for VoxCarrel's own. Nil when the file could not be looked at.
    static func noting<T>(_ url: URL, _ write: () throws -> T) rethrows -> (value: T, rewrite: FileRewrite?) {
        let before = QuickFileStamp(of: url)
        let value = try write()
        let after = QuickFileStamp(of: url)
        guard let before, let after else { return (value, nil) }
        return (value, FileRewrite(before: before, after: after))
    }
}

/// Damaged sound that was filled with silence: the book plays on, and the words are still
/// lost. It is no fault any longer, and stays with the file until another takes its place.
public struct FilledDamage: Codable, Equatable, Sendable {
    /// What was damaged: where, how much, and whether another copy is better.
    public var damage: FileFinding
    /// The content prints the file has had with that silence in it, newest first: what tells
    /// it from any other file, and from what it was before. At most `BookFile.mostEarlierPrints`.
    var prints: [String]

    init(damage: FileFinding, prints: [String] = []) {
        self.damage = damage
        self.prints = prints
    }

    /// The same, for the file once a mend or a re-encode gave it another print.
    func adding(_ print: String?) -> FilledDamage {
        guard let print, !print.isEmpty, !prints.contains(print) else { return self }
        return FilledDamage(damage: damage, prints: Array(([print] + prints).prefix(BookFile.mostEarlierPrints)))
    }
}

extension BookFile {
    /// The damage that was filled with silence in this file, as far as it is still true of the
    /// file now at its name: one with the size and date it was last known by, or with the
    /// silence in it. One put back from before it was filled has its damage again, and another
    /// file has none of it.
    ///
    /// - Parameters:
    ///   - stamp: The size and date of the file now; nil when they are not known.
    ///   - now: The content print of the file now; nil when it is not known.
    func filled(in stamp: QuickFileStamp?, print now: String?) -> FilledDamage? {
        guard let checked, let filled = checked.filled else { return nil }
        if let stamp, checked.describes(stamp) || checked.listen?.describes(stamp) == true { return filled }
        return now.map(filled.prints.contains) == true ? filled : nil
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
    /// Which audio checks made this stamp; nil for every stamp made before they were counted.
    public var audioChecks: Int?
    /// On a book's first audio file: what the book's files were when they were last
    /// compared as its parts (`LibraryService.partsKey`). Nil where they have not been.
    public var partsKey: String?
    /// The damage in the file's sound that was filled with silence; nil when none was.
    public internal(set) var filled: FilledDamage?
    /// The listen as it is stored, as text: every list of the library's books reads every
    /// file's row, and a listen is only taken apart when it is asked for.
    private var listenText: String?
    /// True where the listen found something, so that its findings are asked for only then.
    private var listenFound: Bool?

    private enum CodingKeys: String, CodingKey {
        case size, modified, findings, audioChecks, partsKey, filled, listenFound
        case listenText = "listen"
    }

    /// What listening through the file found; nil for one that has not been listened to.
    /// It has a stamp of its own (`FileListen`).
    public var listen: FileListen? {
        get { listenText.flatMap { try? JSONDecoder().decode(FileListen.self, from: Data($0.utf8)) } }
        set {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            listenText = newValue.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            listenFound = listenText != nil && newValue?.findings.isEmpty == false ? true : nil
        }
    }

    /// Everything known to be wrong with the file: what reading it found, then what
    /// listening to it found, nothing twice.
    public var allFindings: [FileFinding] {
        guard listenFound == true, let listen else { return findings }
        return findings + listen.findings.filter { !findings.contains($0) }
    }

    /// The audio checks as they are now. Raised when a check is added, so that a stamp
    /// made without it is read again.
    public static let currentAudioChecks = 1

    public init(size: Int64, modified: Double, findings: [FileFinding], audioChecks: Int? = nil, partsKey: String? = nil, listen: FileListen? = nil) {
        self.size = size
        self.modified = modified
        self.findings = findings
        self.audioChecks = audioChecks
        self.partsKey = partsKey
        self.listen = listen
    }

    /// What is known of a file once it has been listened to. One that has never been read
    /// is still to be: without `audioChecks` the next Check Files reads it.
    static func keeping(_ listen: FileListen, with known: FileChecked?) -> FileChecked {
        var checked = known ?? FileChecked(size: listen.size, modified: listen.modified, findings: [])
        checked.listen = listen
        return checked
    }

    /// For the file at `url` as it is now; nil when it cannot be looked at.
    public init?(fileAt url: URL, findings: [FileFinding], audioChecks: Int? = nil) {
        guard let stamp = QuickFileStamp(of: url) else { return nil }
        self.init(size: stamp.size, modified: stamp.modified, findings: findings, audioChecks: audioChecks)
    }

    /// Findings a later version wrote and this one cannot read are left out, never
    /// allowed to make the rest unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decode(Int64.self, forKey: .size)
        modified = try c.decode(Double.self, forKey: .modified)
        var list = try c.nestedUnkeyedContainer(forKey: .findings)
        findings = FileFinding.readable(in: &list)
        audioChecks = try c.decodeIfPresent(Int.self, forKey: .audioChecks)
        partsKey = try? c.decodeIfPresent(String.self, forKey: .partsKey)
        filled = try? c.decodeIfPresent(FilledDamage.self, forKey: .filled)
        listenText = try? c.decodeIfPresent(String.self, forKey: .listenText)
        listenFound = try? c.decodeIfPresent(Bool.self, forKey: .listenFound)
    }

    /// Whether the file at `url` is still the one that was read.
    public func describes(fileAt url: URL) -> Bool {
        guard let now = QuickFileStamp(of: url) else { return false }
        return describes(now)
    }

    /// The same, for a file whose size and date have been looked at already.
    func describes(_ now: QuickFileStamp) -> Bool {
        now.isSame(size: size, modified: modified)
    }

    /// What was known of a file before something that has been taken back byte for byte, for
    /// the file as it is now. What held for the file then holds again; what did not, as the
    /// file had changed since, keeps the size and date it was of.
    func again(_ rewrite: FileRewrite) -> FileChecked {
        var checked = self
        if describes(rewrite.before) {
            checked.size = rewrite.after.size
            checked.modified = rewrite.after.modified
        }
        if let listen { checked.listen = listen.carried(over: rewrite) }
        return checked
    }

    /// Puts what comparing the book's files found in place of what it found before.
    /// What was found in the file itself stays.
    mutating func setParts(_ found: [FileFinding], key: String?) {
        findings.removeAll { $0.fault.isFoundAcrossParts }
        findings += found
        partsKey = key
    }

    /// Whether anything that comparing the book's files found, or what they were then, is kept here.
    var holdsParts: Bool { partsKey != nil || findings.contains { $0.fault.isFoundAcrossParts } }

    /// Drops one thing that comparing the book's files found, and has them compared again.
    mutating func forgetParts(dropping fault: FileFault) {
        setParts(findings.filter { $0.fault.isFoundAcrossParts && $0.fault != fault }, key: nil)
    }

    /// Whether what was found may be a false alarm of an earlier version: until 1.2 a
    /// file the book names by a link was said to be one it does not name. A book said
    /// to hold such files is read again each time; few do.
    var isOutOfDate: Bool { findings.contains { $0.fault == .unlistedFiles } }
}
