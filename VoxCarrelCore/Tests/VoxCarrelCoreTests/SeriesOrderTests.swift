import Foundation
import Testing
@testable import VoxCarrelCore

/// One order for a series' books, on every screen and on a phone: plain numbers, then
/// collected volumes ("v2") by their number, then anything else as text ("1-3", an
/// omnibus, and words), then books with no number. As the app's list had it (BookSortTests).
@Suite struct SeriesOrderTests {
    /// Numbers as books give them, in the order they belong, with the titles that settle a tie.
    static let numbers: [(number: String?, title: String)] = [
        ("1", "B First"), ("1.5", "C Between"), (" 2", "D Second"), ("10", "E Tenth"),
        ("v1", "F Volume One"), ("v2", "G Volume Two"), ("1-3", "A Box Set"), ("Prequel", "H Before"), (nil, "I Unnumbered"),
    ]

    @Test func SO1_theRuleOrdersEveryKindOfNumber() {
        #expect(SeriesOrder.place("1-3") == 1 && SeriesOrder.place("v2") == 2 && SeriesOrder.place("Prequel") == nil)
        let shuffled: [(number: String?, title: String)] = Self.numbers.reversed()
        let ordered = shuffled.sorted { a, b in
            let order = SeriesOrder.compare(a.number, b.number)
            return order == .orderedSame ? a.title < b.title : order == .orderedAscending
        }
        #expect(ordered.map(\.title) == Self.numbers.map(\.title))
    }
}
