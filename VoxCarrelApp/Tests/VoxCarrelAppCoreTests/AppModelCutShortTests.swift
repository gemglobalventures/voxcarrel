import Foundation
import Testing
import VoxCarrelFixtures

@testable import VoxCarrelAppCore
@testable import VoxCarrelCore

/// What the launch check says of a save that was cut short, and of another Mac at work.
@MainActor
@Suite struct AppModelCutShortTests {
    struct Stopped: Error {}

    @Test func aSaveThatWasCutShortIsPutBackAndTold() async throws {
        let library = try MergeLibrary()
        _ = try library.ownersCase()
        let service = LibraryService(store: try LibraryStore(libraryRoot: library.root))
        service.stopBeforeCommit = { throw Stopped() }
        #expect(throws: Stopped.self) { try service.renamePerson(.authors, from: "James Dalton", to: "Jim Dalton") }

        let h = try Harness(root: library.root)
        #expect(h.libraryFiles() != AppModelMergeRecoveryTests.before)
        await h.model.start()
        #expect(h.libraryFiles() == AppModelMergeRecoveryTests.before)
        let count = try #require(h.model.libraryCheck?.savePutBack)
        #expect(count > 0)
        let summary = try #require(h.model.libraryCheckSummary)
        #expect(summary.recoveredLayout?.hasPrefix("A change to ") == true)
        #expect(summary.recoveredLayout?.contains("the change was not made") == true)
        #expect(summary.intro == LibraryCheckSummary.filesPutBack && summary.missing == nil && summary.layoutProblem == nil)
        #expect(!h.model.layoutChangeIsUnresolved && h.model.canImport)
    }

    @Test func whatIsStillWaitingIsNotSaidToBeDone() {
        #expect(CatalogueText.caughtUp(HeldEditsResult(caughtUp: 0, problems: ["“One” is still waiting."])) == "“One” is still waiting.")
        #expect(CatalogueText.caughtUp(HeldEditsResult(caughtUp: 1, problems: [])).hasPrefix("The changes made to 1 book"))
    }
}
