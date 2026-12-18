import Foundation
import Testing
@testable import VoxCarrelCore

/// Quill's fact for a year: one of Gleeman's odd, true facts about the time listened.
@Suite struct QuillFactsTests {
    @Test func aYearWithHoursGetsAFactAboutThem() {
        // 2026 is the year of the Earth's journey; 142 hours carry you about 15 million km.
        #expect(QuillFacts.year(seconds: 142 * 3600, pages: 0, year: 2026)
            == "The Earth carried you 15,000,000 km around the Sun while you listened, and you didn't even notice.")
    }

    @Test func eachYearHasItsOwnKind() {
        let facts = Set((2026...2033).map { QuillFacts.year(seconds: 50 * 3600, pages: 0, year: $0) })
        #expect(facts.count == 8)
    }

    @Test func pagesAndNoHoursGetAFactAboutThePages() {
        #expect(QuillFacts.year(seconds: 0, pages: 1860, year: 2026)
            == "The 1,860 pages you read would make a stack of paper 9 cm high.")
    }

    @Test func nothingFinishedIsSaidPlainly() {
        #expect(QuillFacts.year(seconds: 0, pages: 0, year: 2026) == "Nothing finished yet. Quill is saving a fact for you.")
    }

    @Test func allYearsUsesTheSameFacts() {
        #expect(QuillFacts.year(seconds: 10 * 3600, pages: 0, year: nil).isEmpty == false)
    }
}
