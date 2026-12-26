import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// What a mend would do, asked before it is offered.
@Suite struct MendPlanTests {
    typealias F = LibraryFixture
    let made = LibraryServiceMendTests()

    @Test func AM34c_thePlanNamesWhatWouldBeMendedAndChangesNothing() throws {
        let f = try F()
        let id = try made.book(f) {
            try made.chapters($0)
            try made.overstate($0)
            try MediaFixtures.moveIndexToEnd($0)
        }
        let file = try made.url(f, id), before = try made.sha(file), names = made.names(f)
        let plan = try f.service.mendPlan(fileId: try made.fileId(f, id))
        #expect(plan.mendable.isSuperset(of: [.indexAtEnd, .wrongLength, .chaptersBroken]) && plan.refused.isEmpty)
        let chapters = try #require(try f.service.plannedChapters(fileId: try made.fileId(f, id)))
        #expect(chapters.map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(try made.sha(file) == before && made.names(f) == names)

        // What was shown is what is written.
        #expect(try made.mend(f, [id], [.chapters]).refused.isEmpty)
        #expect(try FileMetadataIO().read(file).chapters.map(\.title) == chapters.map(\.title))
        #expect(try f.service.plannedChapters(fileId: try made.fileId(f, id)) == nil)
    }

    @Test func AM34h_thePlanSaysWhetherAChapterListIsLeft() throws {
        let f = try F()
        let both = try made.book(f, "Both") { try made.chapters($0) }
        #expect(try !f.service.mendPlan(fileId: try made.fileId(f, both)).leavesChapterList)
        let one = try made.book(f, "One") {
            try made.chapters($0)
            try MediaFixtures.spoilNeroChapters($0)
        }
        let plan = try f.service.mendPlan(fileId: try made.fileId(f, one))
        #expect(plan.mendable.contains(.chaptersBroken) && plan.leavesChapterList)
        #expect(plan.refused[.chaptersBroken] == "one of its chapter lists cannot be read")
        #expect(try f.service.plannedChapters(fileId: try made.fileId(f, one))?.isEmpty == false)
    }

    @Test func AM34d_thePlanTellsAFileOutOfReachFromABadOne() throws {
        let f = try F()
        let id = try made.book(f) { try MediaFixtures.moveIndexToEnd($0) }
        let file = try made.url(f, id), fileId = try made.fileId(f, id)
        try Data("no sound at all".utf8).write(to: file)
        let bad = try f.service.mendPlan(fileId: fileId)
        #expect(bad.mendable.isEmpty && bad.refused[.indexAtEnd] == AudioFaults.notMendedForReasonUnknown)
        try FileManager.default.removeItem(at: file)
        #expect { try f.service.mendPlan(fileId: fileId) } throws: { LibraryService.saysNotReadNow($0) }
    }

    @Test func AM56b_aBookKeptOutsideIsPlannedNothingFor() throws {
        let f = try F()
        let id = try made.book(f) { try MediaFixtures.moveIndexToEnd($0) }
        var book = try #require(try f.store.book(id: id))
        book.keptOutside = true
        try f.store.update(book)
        let plan = try f.service.mendPlan(fileId: try made.fileId(f, id))
        #expect(plan.mendable.isEmpty && plan.refused[.indexAtEnd] == MendReason.keptOutside)
        #expect(try f.service.plannedChapters(fileId: try made.fileId(f, id)) == nil)
    }

    /// Asked to fill a file with silence that was never listened to, the service says to listen first.
    @Test func AM36b_eachFileIsMendedInItsOwnWays() throws {
        let f = try F()
        let index = try made.book(f, "Index") { try MediaFixtures.moveIndexToEnd($0) }
        let sound = try made.heardBook(f, "Sound")
        let report = try f.service.mendAudio([
            (try made.fileId(f, index), [.index]), (try made.fileId(f, sound), [.silence]),
        ])
        #expect(report.refused.isEmpty && report.mended.map(\.kinds) == [[.index], [.silence]])
        #expect(try f.service.undoLabel() == "Mend 2 files")
    }

    @Test func AM35c_aRefusalIsInPlainWords() {
        for reason in ["the QuickTime list cannot be read", "there are too many chapters for the Nero list", "moov has no mvhd"] {
            let plain = AudioFaults.plainStructureRefusal(reason)
            for word in ["QuickTime", "Nero", "moov"] { #expect(!plain.contains(word)) }
        }
    }
}
