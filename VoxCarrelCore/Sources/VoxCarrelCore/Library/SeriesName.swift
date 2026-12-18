import Foundation
import GRDB

/// Which series a book is in, decided one way everywhere: the name trimmed, its spaces
/// made single, and case and accents set aside. "The Expanse" and "the expanse " are one
/// series in the sidebar, in Up Next, in Statistics and on a phone.
public enum SeriesName {
    /// The name as it is shown: trimmed, with single spaces.
    public static func tidy(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// What two names of one series have in common; nil for no name or a blank one.
    public static func key(_ name: String?) -> String? {
        guard let name else { return nil }
        let tidy = tidy(name)
        guard !tidy.isEmpty else { return nil }
        return tidy.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    /// Whether two names are of one series.
    public static func same(_ one: String?, _ other: String?) -> Bool {
        guard let one = key(one) else { return false }
        return one == key(other)
    }

    /// Of the names a series' books give it, the one shown: the one most of them have,
    /// and of those the first in alphabetical order.
    public static func shown(_ names: [String: Int]) -> String? {
        names.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }.map { tidy($0.key) }
    }

    /// `seriesKey(name)` in the catalogue's SQL, the same as `key(_:)`.
    static let sqlFunction = DatabaseFunction("seriesKey", argumentCount: 1, pure: true) { values in
        key(String.fromDatabaseValue(values[0])) as String?
    }
}
