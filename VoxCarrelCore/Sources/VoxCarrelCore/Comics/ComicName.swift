import Foundation

/// What a comic's file name says, for a comic with no details inside it: the series,
/// the issue's number, the volume and the year, as the names comic tools write have
/// them. "Saga 003 (2012)", "Saga #3", "Batgirl Vol.2000 #57 (December, 2004)",
/// "Y - The Last Man v01", "Akira v02 (2010) (Digital)".
public struct ComicName: Equatable, Sendable {
    public var series: String
    /// The issue's number without the zeros it was padded with: "3", "3.5".
    public var number: String?
    public var volume: Int?
    public var year: Int?

    /// Reads a file's name, without its ending.
    public init(_ name: String) {
        var rest = name.replacingOccurrences(of: "_", with: " ")
        var year: Int?
        // What is in brackets says the year, or something about the scan; none of it is
        // part of the series' name.
        for match in Self.matches(#"[\(\[]([^\)\]]*)[\)\]]"#, in: rest).reversed() {
            let inside = String(rest[match.range(at: 1, in: rest)])
            if year == nil, let found = Self.matches(#"(?<!\d)(1[89]\d\d|2\d\d\d)(?!\d)"#, in: inside).last {
                year = Int(inside[found.range(at: 1, in: inside)])
            }
            rest.removeSubrange(match.range(at: 0, in: rest))
        }
        var volume: Int?
        if let match = Self.matches(#"(?i)(?<![a-z])(?:vol(?:ume)?\.?|v)\s*(\d{1,4})(?!\d)"#, in: rest).last {
            volume = Int(rest[match.range(at: 1, in: rest)])
            rest.removeSubrange(match.range(at: 0, in: rest))
        }
        var number: String?
        // "#3" anywhere, else a number that ends the name.
        let marked = Self.matches(#"#\s*(\d+(?:\.\d+)?)"#, in: rest).last
        if let match = marked ?? Self.matches(#"(?<![\d.])(\d{1,4}(?:\.\d+)?)\s*$"#, in: Self.trimmed(rest)).last {
            let source = marked == nil ? Self.trimmed(rest) : rest
            number = Self.plain(String(source[match.range(at: 1, in: source)]))
            rest = String(source[source.startIndex..<match.range(at: 0, in: source).lowerBound])
        }
        let series = Self.trimmed(rest)
        // A name that is nothing but a number is a title, not an issue of nothing.
        if series.isEmpty {
            self.series = Self.trimmed(name)
            self.number = nil
        } else {
            self.series = series
            self.number = number
        }
        self.volume = volume
        self.year = year
    }

    /// A number without leading zeros: "003" is "3", "010.5" is "10.5", "0" stays "0".
    /// Text with nothing before or after its point ("." and the like) is left as it is.
    static func plain(_ number: String) -> String {
        guard number.contains(where: { $0 != "." }) else { return number }
        let parts = number.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let whole = String(parts[0].drop { $0 == "0" })
        return (whole.isEmpty ? "0" : whole) + (parts.count > 1 && !parts[1].isEmpty ? "." + parts[1] : "")
    }

    /// What a collected volume's number is kept as, to tell it from an issue's: "v2".
    public static func volumeNumber(_ number: String) -> String { "v" + plain(number) }

    /// The number of a volume kept as "v2"; nil for an issue's number.
    public static func volume(in number: String) -> String? {
        let text = number.trimmingCharacters(in: .whitespaces)
        guard let first = text.first, first == "v" || first == "V" else { return nil }
        let rest = String(text.dropFirst())
        let whole = rest.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        return !whole.isEmpty && whole.allSatisfy({ $0.isASCII && $0.isNumber }) ? rest : nil
    }

    /// A volume's number as comic tools write it in a file's name: "v02".
    public static func paddedVolume(_ volume: String) -> String {
        let parts = volume.split(separator: ".", maxSplits: 1).map(String.init)
        guard let whole = parts.first, whole.count < 2 else { return "v" + volume }
        return "v0" + volume
    }

    /// A whole number padded to three digits, as comic tools write it; anything else as it is.
    public static func padded(_ number: String) -> String {
        let parts = number.split(separator: ".", maxSplits: 1).map(String.init)
        guard let whole = parts.first, !whole.isEmpty, whole.allSatisfy({ $0.isASCII && $0.isNumber }), whole.count < 3 else { return number }
        return String(repeating: "0", count: 3 - whole.count) + number
    }

    private static func trimmed(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: " -–—,.#"))
        return out
    }

    private struct Match {
        let result: NSTextCheckingResult
        func range(at index: Int, in text: String) -> Range<String.Index> {
            Range(result.range(at: index), in: text) ?? text.startIndex..<text.startIndex
        }
    }

    private static func matches(_ pattern: String, in text: String) -> [Match] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(Match.init)
    }
}
