import Testing
@testable import VoxCarrelCore

/// The title a lookup searches with: words that only say which edition it is are left out,
/// since Audible and Open Library find nothing for "The Housemaid's Secret (Unabridged)".
@Suite struct LookupQueryTitleTests {
    @Test(arguments: [
        ("The Housemaid's Secret (Unabridged)", "The Housemaid's Secret"),
        ("The Housemaid's Secret [Unabridged]", "The Housemaid's Secret"),
        ("Salt Road (Abridged)", "Salt Road"),
        ("Salt Road - Unabridged", "Salt Road"),
        ("Salt Road, Unabridged", "Salt Road"),
        ("Salt Road (Unabridged) [Audiobook]", "Salt Road"),
        ("  Salt Road (unabridged)  ", "Salt Road"),
    ])
    func editionWordsAtTheEndAreLeftOut(title: String, searched: String) {
        #expect(LookupQuery.searchTitle(title) == searched)
    }

    @Test(arguments: [
        "Salt Road",
        // Only at the end, and never the whole title.
        "Unabridged",
        "(Unabridged)",
        "The Unabridged Life of Ines Calloway",
        "Salt Road (Book 2)",
        "",
    ])
    func otherTitlesAreKept(title: String) {
        #expect(LookupQuery.searchTitle(title) == title.trimmingCharacters(in: .whitespaces))
    }
}
