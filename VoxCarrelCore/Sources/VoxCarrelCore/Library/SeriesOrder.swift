import Foundation

/// The order of a series' books, the same on every screen and on a phone.
///
/// 1. Plain numbers, by number: "2.5" is between 2 and 3.
/// 2. Collected volumes ("v2"), by their number, after the plain numbers.
/// 3. Anything else, as text read with its numbers: "1-3" (an omnibus), "Prequel".
/// 4. No number.
///
/// Where a book is for what comes next (`place`) is another question: there "1-3"
/// is at 1.
///
/// Books at one place are left for the caller to settle, by title.
public enum SeriesOrder {
    /// A place in a series as a number: "3" is 3, "2.5" is 2.5, "1-3" is 1, a collected
    /// volume "v2" is 2. Nil for no number, or a number that is a word.
    public static func place(_ number: String?) -> Double? {
        guard var text = number?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let volume = ComicName.volume(in: text) { text = volume }
        if let value = Double(text), value.isFinite { return value }
        let lead = text.prefix { $0.isNumber || $0 == "." }
        return Double(lead).flatMap { $0.isFinite ? $0 : nil }
    }

    public static func compare(_ a: String?, _ b: String?) -> ComparisonResult {
        let (x, y) = (rank(a), rank(b))
        if x.group != y.group { return x.group < y.group ? .orderedAscending : .orderedDescending }
        if x.place != y.place { return x.place < y.place ? .orderedAscending : .orderedDescending }
        return x.text.compare(y.text, options: [.caseInsensitive, .numeric])
    }

    /// Whether `a` comes before `b`; nil when they are at one place.
    public static func precedes(_ a: String?, _ b: String?) -> Bool? {
        switch compare(a, b) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: nil
        }
    }

    private static func rank(_ number: String?) -> (group: Int, place: Double, text: String) {
        guard let text = number?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return (3, 0, "") }
        if let value = Double(text), value.isFinite { return (0, value, "") }
        if ComicName.volume(in: text) != nil, let place = place(text) { return (1, place, "") }
        return (2, 0, text)
    }
}
