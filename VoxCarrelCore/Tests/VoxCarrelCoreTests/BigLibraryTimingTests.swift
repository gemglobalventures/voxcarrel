import Foundation
import Testing
@testable import VoxCarrelCore

/// How long what is done once for each book of a batch takes in a library the size
/// a long-time listener has (`BigLibrary`). A step that reads the whole library is
/// fine once; done for each book, it multiplies.
@Suite(.serialized)
struct BigLibraryTimingTests {
    /// An import of a thousand books asks, for each, whether its folder is another
    /// book's: the library's folders are read once for all of them.
    @Test(.timeLimit(.minutes(1)))
    func BL1_aThousandFolderChecksReadTheFoldersOnce() throws {
        let f = try LibraryFixture()
        try BigLibrary.fill(f.store)
        let asked = (0..<1_000).map { index in
            (folder: "New Author \(index)/New Title \(index)", than: Int64?.none, kind: BookKind.audiobook)
        } + [(folder: "Author 7/Title 7", than: nil, kind: .audiobook)]
        let clock = ContinuousClock()
        var answers: [Bool] = []
        let took = clock.measure { answers = f.service.areFoldersOfAnotherBook(asked) }
        #expect(answers.count == 1_001)
        #expect(answers.dropLast().allSatisfy { !$0 })
        #expect(answers.last == true)
        #expect(took < .seconds(5))
    }
}
