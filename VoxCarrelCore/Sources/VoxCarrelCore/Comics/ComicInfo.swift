import Foundation

/// What a comic says of itself in the `ComicInfo.xml` inside its archive: the file
/// comic readers and taggers agree on. Every field is as the file has it; nothing here
/// decides what the library makes of them.
public struct ComicInfo: Equatable, Sendable {
    public var series: String?
    /// The issue's number, as text: "3", "3.5", "½", "Annual 1".
    public var number: String?
    public var title: String?
    /// The run of the series the issue is of: a small number, or, as many taggers
    /// write it, the year the run began.
    public var volume: Int?
    public var year: Int?
    public var writers: [String] = []
    public var publisher: String?
    public var summary: String?
    public var language: String?
    public var genres: [String] = []
    /// What kind of publication it is, where said: "TPB", "One-Shot", "Annual".
    public var format: String?
    /// The barcode or ISBN, where said.
    public var gtin: String?

    public init() {}

    /// The name of the file inside an archive, compared without regard to case.
    public static let fileName = "ComicInfo.xml"
    /// More than this is no details file: it is not read.
    static let maxBytes = 2_000_000

    /// Reads the details from the file's bytes; nil when they are not a `ComicInfo`
    /// document or say nothing at all.
    public init?(xml data: Data) {
        guard data.count <= Self.maxBytes,
              let document = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
              let root = document.rootElement(), root.localName?.lowercased() == "comicinfo"
        else { return nil }
        func text(_ name: String) -> String? {
            let found = root.elements(forName: name).first?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return found?.isEmpty == false ? found : nil
        }
        func number(_ name: String) -> Int? {
            text(name).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
        }
        func list(_ name: String) -> [String] {
            var seen = Set<String>()
            return (text(name) ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
        series = text("Series")
        self.number = text("Number")
        title = text("Title")
        volume = number("Volume")
        year = number("Year").flatMap { (1000...9999).contains($0) ? $0 : nil }
        writers = list("Writer")
        publisher = text("Publisher")
        summary = text("Summary")
        language = text("LanguageISO")
        genres = list("Genre")
        format = text("Format")
        gtin = text("GTIN")
        if self == ComicInfo() { return nil }
    }

    /// True for a collected volume, by what the file calls its format: a trade
    /// paperback, a hardcover, a graphic novel, an omnibus. Its number is then the
    /// number of a volume, not of an issue.
    public var isCollected: Bool {
        guard let format = format?.lowercased() else { return false }
        let words = ["tpb", "trade", "hc", "hardcover", "graphic novel", "gn", "omnibus", "collect", "compendium", "tankobon", "tankōbon", "volume"]
        return words.contains { word in
            word.count <= 3
                ? format.split(whereSeparator: { !$0.isLetter }).contains { $0 == word }
                : format.contains(word)
        }
    }

    /// True when the volume is the year a run began, not the number of a run.
    public var volumeIsAYear: Bool {
        volume.map { (1900...2999).contains($0) } ?? false
    }

    /// The ISBN in the barcode field, where it is one: thirteen digits beginning 978
    /// or 979, or ten characters of an older ISBN.
    public var isbn: String? {
        guard let gtin else { return nil }
        let plain = gtin.filter { $0.isNumber || $0 == "X" || $0 == "x" }
        if plain.count == 13, plain.hasPrefix("978") || plain.hasPrefix("979"), plain.allSatisfy(\.isNumber) {
            return plain
        }
        if plain.count == 10, plain.dropLast().allSatisfy(\.isNumber) { return plain.uppercased() }
        return nil
    }
}
