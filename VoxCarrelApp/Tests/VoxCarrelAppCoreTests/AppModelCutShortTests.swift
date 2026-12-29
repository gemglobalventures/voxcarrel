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

    /// What another Mac's work hides from one check is not told as new at the next.
    @Test func whatWasToldOnceStaysToldWhileAnotherMacWorks() async throws {
        let h = try await Harness.demo()
        let kept = h.root.appendingPathComponent("a.before-bookmend.m4b")
        let worker = try #require(h.model.worker)
        #expect(try await worker.tellOriginals([kept]) == [kept])
        #expect(try await worker.tellOriginals([kept]).isEmpty)

        let hidden = h.root.appendingPathComponent(".voxcarrel")
        try await worker.withService {
            $0.sharing = LibrarySharing(mac: "Bo", name: "Bo", isOnNetwork: { _ in true }, beat: 0.1, patience: 5)
        }
        let ann = LibraryWork(in: hidden, mac: "Ann", name: "Ann's Mac", every: 0.05)
        await h.model.checkLibraryNow()
        #expect(h.model.libraryCheck?.inUseBy == "Ann's Mac")
        withExtendedLifetime(ann) {}
        #expect(try await worker.tellOriginals([kept]).isEmpty)
    }

    /// Changes that could not be written once the drive was back are said to be waiting.
    @Test func aCatchUpThatFailsIsTold() async throws {
        let h = try await Harness.demo()
        let worker = try #require(h.model.worker)
        let id = try h.id("Salt Road")
        try await worker.withService {
            $0.sharing = LibrarySharing(mac: "Bo", name: "Bo", isOnNetwork: { _ in true }, beat: 0.1, patience: 5)
            try $0.store.dbQueue.write { try $0.execute(sql: "INSERT INTO heldEdit (bookId, since) VALUES (?, CURRENT_TIMESTAMP)", arguments: [id]) }
        }
        let ann = LibraryWork(in: h.root.appendingPathComponent(".voxcarrel"), mac: "Ann", name: "Ann's Mac", every: 0.05)
        h.model.heldEditCount = 1
        await h.model.catchUpHeldEdits(with: worker)
        #expect(h.model.alert?.contains("not in the files yet: ") == true && h.model.alert?.contains("Ann's Mac") == true)
        withExtendedLifetime(ann) {}
    }
}
