import BookMend
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// A file manager that stops moving files: as when the app is killed, or the drive goes, as
/// nothing can be put back then either.
private final class MovesEnd: FileManager, @unchecked Sendable {
    /// How many moves are still made; nil for all.
    var left: Int?
    var onMove: (() -> Void)?

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        onMove?()
        if let left {
            guard left > 0 else { throw CocoaError(.fileWriteUnknown) }
            self.left = left - 1
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}

/// Putting the parts of a book in order when it is cut short: the rows would be on the wrong
/// parts, with no Undo and nothing that looks missing.
@Suite struct PartsOrderRecoveryTests {
    typealias F = LibraryFixture
    struct Stopped: Error {}

    let parts = PartsOrderTests()

    /// What must be as it was, whatever happened in between.
    struct State: Equatable {
        var ids: [Int64], sounds: [String?], names: [String], tracks: [String?], tree: [String], label: String?
    }

    func state(_ f: F, _ id: Int64) throws -> State {
        State(
            ids: try parts.ids(f, id), sounds: try parts.sounds(f, id), names: try parts.names(f, id),
            tracks: try parts.tracks(f, id), tree: f.libraryTree(), label: try f.service.undoLabel())
    }

    /// The library as it is when it is opened anew.
    func reopened(_ f: F) -> LibraryService {
        LibraryService(store: f.store, metadataIO: FileMetadataIO(), organiser: Organiser())
    }

    func stop(_ f: F, _ id: Int64, at stage: PartsOrderCheckpoint) {
        f.service.partsOrderCheckpoint = { if $0 == stage { throw Stopped() } }
        #expect(throws: Stopped.self) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        f.service.partsOrderCheckpoint = nil
    }

    /// Nothing is left of it, and the library can be worked in.
    func isSettled(_ f: F, _ id: Int64) throws {
        let again = try reopened(f).reconcile()
        #expect(again.partsOrderPutBack == nil && again.partsOrderProblem == nil && again.strandedFiles.isEmpty)
        #expect(!f.service.hasInterruptedPartsOrder && !f.hiddenTree().contains { $0.contains("parts-order") })
        #expect(parts.isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
    }

    // PO1: the other Mac took this one for dead, and put the parts back. They are not
    // exchanged again when it wakes, wherever it was.
    @Test(arguments: [PartsOrderCheckpoint.moved, .tagged(1), .written])
    func PO1_partsAnotherMacPutBackStayWhereTheyAre(stage: PartsOrderCheckpoint) throws {
        let f = try F()
        func sharing(_ mac: String) -> LibrarySharing {
            LibrarySharing(mac: mac, name: mac, isOnNetwork: { _ in true }, beat: 0.1, patience: 1)
        }
        f.service.sharing = sharing("Ann")
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        let other = reopened(f)
        other.sharing = sharing("Bo")
        f.service.partsOrderCheckpoint = {
            guard $0 == stage else { return }
            try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent("working-Ann.json"))
            #expect(try other.reconcile().partsOrderPutBack == "Parts")
        }
        #expect(throws: LibraryError.libraryInUse("another Mac")) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        f.service.partsOrderCheckpoint = nil
        #expect(try state(f, id) == was)
        try isSettled(f, id)
    }

    // PO2: the same for a mend, which is not said to be there still.
    @Test func PO2_aMendAnotherMacPutBackIsNotSaidToBeThere() throws {
        let f = try F()
        func sharing(_ mac: String) -> LibrarySharing {
            LibrarySharing(mac: mac, name: mac, isOnNetwork: { _ in true }, beat: 0.1, patience: 1)
        }
        f.service.sharing = sharing("Ann")
        let file = try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))
        try MediaFixtures.moveIndexToEnd(file)
        let id = try f.importNew([file], F.meta("One", "Ann Lee"))
        let row = try #require(try f.store.files(bookId: id).first), fileId = try #require(row.id)
        let was = try Data(contentsOf: f.store.url(for: row))
        let other = reopened(f)
        other.sharing = sharing("Bo")
        f.service.beforeCommit = {
            try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent("working-Ann.json"))
            #expect(try other.reconcile().recoveredMend)
        }
        #expect(throws: LibraryError.libraryInUse("another Mac")) { try f.service.mendAudio([(fileId, [.index])], progress: { _ in }, isCancelled: { false }) }
        #expect(try Data(contentsOf: f.store.url(for: row)) == was)
    }

    // PO3: how far a book was read is not taken back by work that began before.
    @Test func PO3_aStatusSetMeanwhileStays() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Won"
        let other = reopened(f)
        f.service.beforeCommit = { try other.setReadStatus(.finished, for: [id]) }
        _ = try f.service.save([edit])
        f.service.beforeCommit = nil
        let book = try #require(try f.store.book(id: id))
        #expect(book.title == "Won" && book.readStatus == .finished && book.dateFinished != nil)
        try f.service.undoLast()
        #expect(try f.store.book(id: id)?.title == "One")
    }

    // PO5: what the other Mac has begun since is its own: its record stays.
    @Test func PO5_theOthersOwnRecordStays() throws {
        let f = try F()
        func sharing(_ mac: String) -> LibrarySharing {
            LibrarySharing(mac: mac, name: mac, isOnNetwork: { _ in true }, beat: 0.1, patience: 1)
        }
        f.service.sharing = sharing("Ann")
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        let other = reopened(f)
        other.sharing = sharing("Bo")
        f.service.partsOrderCheckpoint = {
            guard $0 == .written else { return }
            try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent("working-Ann.json"))
            #expect(try other.reconcile().partsOrderPutBack == "Parts")
            try other.writePartsOrderIntent(PartsOrderIntent(token: "Bo", bookId: id, files: []))
        }
        #expect(throws: LibraryError.libraryInUse("another Mac")) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        #expect(other.readPartsOrderIntent()?.token == "Bo")
        other.removePartsOrderIntent()
        #expect(try state(f, id) == was)
    }

    // PO6: a record that is not to be found is no sign that the files are back.
    @Test func PO6_withoutItsRecordTheFilesStillGoBack() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        f.service.beforeCommit = {
            f.service.removePartsOrderIntent()
            throw Stopped()
        }
        #expect(throws: Stopped.self) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        f.service.beforeCommit = nil
        #expect(try state(f, id) == was)
    }

    // PO4: several operations in a row tell other Macs once.
    @Test func PO4_severalOperationsAreOneWork() throws {
        let f = try F()
        f.service.sharing = LibrarySharing(mac: "Ann", name: "Ann", isOnNetwork: { _ in true }, beat: 0.1, patience: 1)
        let ids = try ["One", "Two"].map { try f.importNew([try f.makeEPUB("\($0).epub")], F.meta($0, "Ann Lee")) }
        try f.service.holdingLibrary {
            let work = try #require(f.service.currentWork)
            for id in ids {
                try f.service.removeBook(id: id, moveFilesToTrash: false)
                #expect(f.service.currentWork === work && !work.wasTakenAway)
            }
        }
        #expect(f.service.currentWork == nil && !f.hiddenTree().contains { $0.contains("working-") })
    }

    @Test(arguments: [PartsOrderCheckpoint.recorded, .moved, .tagged(1), .tagged(2), .tagged(3), .written])
    func AM69_anOrderCutShortIsTakenBackWhenTheLibraryIsOpened(stage: PartsOrderCheckpoint) throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        try f.service.listenThrough(bookId: id)
        let was = try state(f, id)
        stop(f, id, at: stage)
        #expect(f.service.hasInterruptedPartsOrder)
        #expect(throws: LibraryError.partsOrderInterrupted) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        #expect(throws: LibraryError.partsOrderInterrupted) { try f.service.undoLast() }
        // A print worked out now would be another part's.
        try f.store.dbQueue.write { try $0.execute(sql: "UPDATE bookFile SET contentPrint = NULL") }
        #expect(try f.service.fillInContentPrints() == 0)

        let report = try reopened(f).reconcile()
        #expect(report.partsOrderPutBack == "Parts" && report.partsOrderProblem == nil)
        #expect(report.booksWithMissingFiles.isEmpty && report.strandedFiles.isEmpty)
        #expect(try state(f, id) == was)
        // What was heard is still known of each.
        for row in try parts.rows(f, id) { #expect(row.checked?.listen?.describes(fileAt: f.store.url(for: row)) == true) }
        try isSettled(f, id)
    }

    /// Three files that each have another's name: six renames, and each is a place to stop.
    @Test(arguments: 1...5) func AM69b_soIsOneStoppedBetweenTwoRenames(made: Int) throws {
        let files = MovesEnd()
        let f = try F(organiser: Organiser(fileManager: files))
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        files.left = made
        #expect(parts.reason(try f.service.putPartsInOrder(bookId: id, order: .tracks)) != nil)
        #expect(f.service.hasInterruptedPartsOrder)
        #expect(f.libraryTree().contains { $0.contains(".voxcarrel-moving-") })

        let report = try reopened(f).reconcile()
        #expect(report.partsOrderPutBack == "Parts" && report.strandedFiles.isEmpty)
        #expect(try state(f, id) == was)
        files.left = nil
        try isSettled(f, id)
    }

    @Test func AM69c_anOrderWhoseCatalogueWasWrittenStands() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        stop(f, id, at: .committed)
        let done = try state(f, id)
        #expect(done.sounds == [was.sounds[1], was.sounds[2], was.sounds[0]])
        let report = try reopened(f).reconcile()
        #expect(report.partsOrderPutBack == nil && report.partsOrderProblem == nil)
        #expect(try state(f, id) == done && !f.service.hasInterruptedPartsOrder)
        try f.service.undoLast()
        #expect(try state(f, id).sounds == was.sounds && state(f, id).tracks == was.tracks)
    }

    @Test func AM69d_aDriveThatGoesBeforeTheCatalogueIsWritten() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        let away = f.base.appendingPathComponent("Away")
        f.service.beforeCommit = {
            try FileManager.default.moveItem(at: f.root, to: away)
            throw Boom()
        }
        #expect(throws: Boom.self) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        f.service.beforeCommit = nil
        try? FileManager.default.removeItem(at: f.root)
        try FileManager.default.moveItem(at: away, to: f.root)
        #expect(f.service.hasInterruptedPartsOrder)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try state(f, id) == was)
        try isSettled(f, id)
    }

    /// The catalogue cannot be written, and nor can the files go back: the drive is still there.
    @Test func AM69o_filesThatCouldNotGoBackAtOnceGoBackLater() throws {
        let files = MovesEnd()
        let f = try F(organiser: Organiser(fileManager: files))
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let was = try state(f, id)
        f.service.beforeCommit = {
            files.left = 1
            throw Boom()
        }
        #expect(throws: (any Error).self) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        f.service.beforeCommit = nil
        #expect(f.service.hasInterruptedPartsOrder)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try state(f, id) == was)
        files.left = nil
        try isSettled(f, id)
    }

    /// The other book of the same save is written, or is not: the parts are still out of place.
    @Test(arguments: [true, false]) func AM69p_anotherBookOfTheSaveDoesNotEndTheRecord(commits: Bool) throws {
        let files = MovesEnd()
        let f = try F(organiser: Organiser(fileManager: files))
        let id = try parts.filed(f, tracks: ["3", "1", "2"]), other = try parts.filed(f, "Other", tracks: ["1", "2"])
        let was = try state(f, id)
        var order = BookEdit(book: try #require(try f.store.book(id: id)))
        order.audioOrder = was.ids.reversed()
        var rating = BookEdit(book: try #require(try f.store.book(id: other)))
        rating.rating = 4
        files.left = 1
        if commits {
            _ = try f.service.save([order, rating])
            #expect(try f.store.book(id: other)?.rating == 4)
        } else {
            f.service.beforeCommit = { throw Boom() }
            #expect(throws: (any Error).self) { try f.service.save([order, rating]) }
            f.service.beforeCommit = nil
        }
        #expect(f.service.hasInterruptedPartsOrder)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try parts.sounds(f, id) == was.sounds && parts.tracks(f, id) == was.tracks && f.libraryTree() == was.tree)
        #expect(try (f.store.book(id: other)?.rating == 4) == commits)
    }

    @Test func AM69e_whereItIsNotCertainNothingIsMovedAndTheBookIsNamed() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["2", "1"])
        stop(f, id, at: .moved)
        let files = try parts.rows(f, id).map { f.store.url(for: $0) }
        // Another program wrote another sound into one of them meanwhile.
        try FileManager.default.removeItem(at: files[0])
        try MediaFixtures.makeAAC(at: files[0], seconds: 4)
        let (held, tree) = (try files.map { try Data(contentsOf: $0) }, f.libraryTree())
        let service = reopened(f)
        for _ in 1...2 {
            let report = try service.reconcile()
            let problem = try #require(report.partsOrderProblem)
            #expect(problem.contains("\"Parts\"") && problem.contains("no file was moved") && problem.contains("01 - Parts.m4a"))
            #expect(report.partsOrderPutBack == nil && report.partsOrderFiles.map(\.lastPathComponent) == files.map(\.lastPathComponent))
            #expect(try files.map { try Data(contentsOf: $0) } == held && f.libraryTree() == tree)
            #expect(service.hasInterruptedPartsOrder)
        }
        try service.discardInterruptedPartsOrder()
        #expect(try files.map { try Data(contentsOf: $0) } == held && !service.hasInterruptedPartsOrder)
        #expect(try service.reconcile().partsOrderProblem == nil)
    }

    /// Size and date say nothing of which is which here, and the sound does.
    @Test(arguments: [PartsOrderCheckpoint.moved, .written])
    func AM69f_filesOfOneSizeAndDateAreKnownByTheirSound(stage: PartsOrderCheckpoint) throws {
        let f = try F()
        let sound = try MediaFixtures.makeSilentMP3(seconds: 2)
        var sources: [URL] = []
        for byte in 1...2 {
            var data = sound
            data[data.count / 2] = UInt8(byte)
            let url = f.inbox.appendingPathComponent("\(byte).mp3")
            try data.write(to: url)
            sources.append(url)
        }
        let id = try f.importNew(sources, F.meta("Parts", "An Author"))
        let files = try parts.rows(f, id).map { f.store.url(for: $0) }
        for (index, url) in files.enumerated() {
            try f.io.write(try f.io.read(url).metadata, part: PartPosition(index: 2 - index, count: 2), to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
        }
        #expect(FileStamp(fileAt: files[0]) == FileStamp(fileAt: files[1]))
        let was = try state(f, id)
        #expect(Set(was.sounds).count == 2)
        stop(f, id, at: stage)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try state(f, id) == was)
    }

    /// A mend can be undone only while the file is byte for byte what it left.
    @Test func AM69g_aFileKeptWholeComesBackWholeAndItsMendCanBeUndone() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["2", "1"])
        for row in try parts.rows(f, id) { try MediaFixtures.moveIndexToEnd(f.store.url(for: row)) }
        try f.service.checkFiles()
        let before = try parts.rows(f, id).map { try Data(contentsOf: f.store.url(for: $0)) }
        _ = try f.service.mendAudio(fileIds: try parts.ids(f, id), kinds: [.index])
        let mended = try parts.rows(f, id).map { try Data(contentsOf: f.store.url(for: $0)) }
        #expect(mended[0] != before[0] && mended[1] != before[1])
        stop(f, id, at: .written)
        f.service.discardUndoData(except: nil)
        #expect(f.hiddenTree().filter { $0.hasSuffix(".orig") }.count >= 2)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try parts.rows(f, id).map { try Data(contentsOf: f.store.url(for: $0)) } == mended)
        try f.service.undoLast()
        #expect(try parts.rows(f, id).map { try Data(contentsOf: f.store.url(for: $0)) } == before)
    }

    @Test func AM69h_aRecordIsMadeForAnOrderAndNoOtherSaveAndNoneIsLeft() throws {
        let files = MovesEnd()
        let f = try F(organiser: Organiser(fileManager: files))
        let id = try parts.filed(f, tracks: ["2", "1"])
        var seen: [Bool] = []
        files.onMove = { seen.append(f.service.hasInterruptedPartsOrder) }
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Renamed"
        #expect(parts.isSaved(try f.service.save([edit])))
        #expect(!seen.isEmpty && !seen.contains(true))
        for (row, track) in zip(try parts.rows(f, id), ["2", "1"]) { try parts.made.setTrack(track, in: f.store.url(for: row)) }
        seen = []
        #expect(parts.isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(!seen.isEmpty && !seen.contains(false) && !f.service.hasInterruptedPartsOrder)
    }

    /// Putting it right is stopped too, with files written and under a temporary name.
    @Test(arguments: 0...3) func AM69i_whatPutsItRightCanBeCutShortToo(made: Int) throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["2", "1"])
        let was = try state(f, id)
        stop(f, id, at: .written)
        let files = MovesEnd()
        files.left = made
        let report = try LibraryService(store: f.store, metadataIO: FileMetadataIO(), organiser: Organiser(fileManager: files)).reconcile()
        #expect(report.partsOrderPutBack == nil && report.partsOrderProblem?.contains("\"Parts\"") == true)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try state(f, id) == was)
    }

    @Test func AM69j_aRecordThatCannotBeReadStopsEverythingUntilItIsGivenUp() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["2", "1"])
        let was = try state(f, id)
        let record = f.lib(".voxcarrel/parts-order.json")
        try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: record)
        #expect(try f.service.reconcile().partsOrderProblem?.contains("parts-order.json") == true)
        #expect(throws: LibraryError.partsOrderInterrupted) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        try f.service.discardInterruptedPartsOrder()
        #expect(try state(f, id) == was)
        try isSettled(f, id)
    }

    /// A file whose print was not known yet is known by it all the same.
    @Test func AM69k_aPrintThatWasNotKnownIsReadBeforeAFileIsTouched() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["2", "1"])
        let was = try state(f, id)
        try f.store.dbQueue.write { try $0.execute(sql: "UPDATE bookFile SET contentPrint = NULL") }
        stop(f, id, at: .written)
        #expect(try reopened(f).reconcile().partsOrderPutBack == "Parts")
        #expect(try state(f, id) == was)
    }
}
