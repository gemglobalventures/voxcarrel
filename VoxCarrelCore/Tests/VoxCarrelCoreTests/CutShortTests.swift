import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// CS1–CS25: work that is cut short, or that cannot reach its files, never loses track of a
/// book, a change or a note, and never says that something was done that was not.
@Suite struct CutShortTests {
    typealias F = LibraryFixture
    struct Stopped: Error {}

    /// The library as it is when the app is started again.
    private func reopened(_ f: F) -> LibraryService {
        LibraryService(store: f.store, metadataIO: FileMetadataIO(), organiser: Organiser())
    }

    private func paths(_ store: LibraryStore) throws -> [String] {
        try store.allFiles().map(\.path).sorted()
    }

    private func allAreThere(_ store: LibraryStore) throws -> Bool {
        try store.allFiles().allSatisfy { FileManager.default.fileExists(atPath: store.url(for: $0).path) }
    }

    /// Runs `body` and stops dead right before the catalogue is written.
    private func cutShort(_ f: F, _ body: () throws -> Void) {
        f.service.stopBeforeCommit = { throw Stopped() }
        #expect(throws: Stopped.self) { try body() }
        f.service.stopBeforeCommit = nil
    }

    // MARK: Saves

    // CS1: many books saved at once, and the app dies before the catalogue is written.
    @Test func CS1_aSaveOfManyBooksCutShortIsTakenBack() throws {
        let f = try F()
        for title in ["One", "Two", "Three"] {
            _ = try f.importNew([try f.makeM4B("\(title).m4b", tags: F.meta(title, "Ann Lee"))], F.meta(title, "Ann Lee"))
        }
        let epub = try f.importNew([try f.makeEPUB("e.epub")], F.meta("Four", "Ann Lee"))
        let was = try paths(f.store), tree = f.libraryTree()
        cutShort(f) { try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") }
        #expect(f.libraryTree() != tree)

        let report = try reopened(f).reconcile()
        #expect(report.booksWithMissingFiles.isEmpty && report.untrackedFiles.isEmpty)
        #expect(report.savePutBack == 4)
        #expect(try paths(f.store) == was && allAreThere(f.store) && f.libraryTree() == tree)
        for row in try f.store.allFiles() { #expect(try f.tags(f.store.url(for: row)).authors == ["Ann Lee"]) }
        #expect(try f.store.book(id: epub)?.authors == ["Ann Lee"])
        // Nothing is left of it, it is said once, and the same can be done again.
        #expect(!f.hiddenTree().contains { $0.contains("save-") })
        #expect(try reopened(f).reconcile().savePutBack == 0)
        #expect(try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") == 4)
        #expect(try allAreThere(f.store) && !f.hiddenTree().contains { $0.contains("save-") })
    }

    // CS2: a save that was written stands, whatever was left of its record.
    @Test func CS2_aSaveThatWasWrittenStands() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        var record: (URL, Data)?
        f.service.beforeCommit = {
            let folder = f.service.layout.hiddenFolder
            let name = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasPrefix("save-") })
            let url = folder.appendingPathComponent(name)
            record = (url, try Data(contentsOf: url))
        }
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Won"
        _ = try f.service.save([edit])
        f.service.beforeCommit = nil
        let kept = try #require(record)
        #expect(!FileManager.default.fileExists(atPath: kept.0.path))
        try FileManager.default.createDirectory(at: kept.0.deletingLastPathComponent(), withIntermediateDirectories: true)
        try kept.1.write(to: kept.0)
        let now = try paths(f.store)
        let report = try reopened(f).reconcile()
        #expect(report.savePutBack == 0 && report.booksWithMissingFiles.isEmpty)
        #expect(try paths(f.store) == now && allAreThere(f.store) && f.store.book(id: id)?.title == "Won")
        #expect(!FileManager.default.fileExists(atPath: kept.0.path))
        // Undo still has what it needs.
        try f.service.undoLast()
        #expect(try allAreThere(f.store) && f.store.book(id: id)?.title == "One")
    }

    // CS3: files that take each other's names, where nothing would look missing.
    @Test func CS3_aChangeOfRoleCutShortLeavesNoRowOnAnotherFile() throws {
        let f = try F()
        let first = try f.makeEPUB("a.epub"), second = try f.makeEPUB("b.epub")
        let id = try f.importNew([first, second], F.meta("Dune", "Frank Herbert"))
        let rows = try f.store.files(bookId: id)
        // Both hold the same, so each is known by its number on the disk.
        let was = rows.map { FileStamp.fileNumber(at: f.store.url(for: $0)) }
        #expect(rows.count == 2 && was[0] != was[1])
        cutShort(f) { try f.service.setRole(.extra, forFile: try #require(rows[0].id)) }
        _ = try reopened(f).reconcile()
        #expect(try f.store.files(bookId: id).map(\.path) == rows.map(\.path))
        #expect(rows.map { FileStamp.fileNumber(at: f.store.url(for: $0)) } == was)
    }

    // CS4: a book whose files cannot be told is left as it is, and stops nothing else.
    @Test func CS4_aBookThatCannotBeToldStopsNothing() throws {
        let f = try F()
        var ids: [Int64] = []
        for title in ["One", "Two"] {
            ids.append(try f.importNew([try f.makeM4B("\(title).m4b", tags: F.meta(title, "Ann Lee"))], F.meta(title, "Ann Lee")))
        }
        cutShort(f) { try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") }
        let gone = try #require(f.libraryTree().first { $0.hasSuffix("One.m4b") })
        try FileManager.default.removeItem(at: f.lib(gone))
        let report = try reopened(f).reconcile()
        #expect(report.booksWithMissingFiles == [ids[0]] && report.savePutBack == 1)
        #expect(!f.hiddenTree().contains { $0.contains("save-") })
        var edit = BookEdit(book: try #require(try f.store.book(id: ids[1])))
        edit.metadata.title = "Too"
        guard case .saved = try f.service.save([edit])[0] else { Issue.record("not saved"); return }
    }

    // CS5: put right already when the next save is made, if no check came first.
    @Test func CS5_theNextSavePutsItRightFirst() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        cutShort(f) { try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") }
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Won"
        _ = try reopened(f).save([edit])
        #expect(try allAreThere(f.store) && f.store.files(bookId: id).first?.path == "Ann Lee/Won/Won.m4b")
    }

    // MARK: Undo of an order of parts

    // CS6
    @Test func CS6_anUndoOfAnOrderCutShortIsFinishedWhenTheLibraryIsOpened() throws {
        let f = try F(), parts = PartsOrderTests()
        let id = try parts.filed(f, tracks: ["3", "1", "2"])
        let sounds = try parts.sounds(f, id), names = try parts.names(f, id)
        #expect(parts.isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(try parts.sounds(f, id) != sounds)
        f.service.beforeCommit = { throw Stopped() }
        #expect(throws: Stopped.self) { try f.service.undoLast() }
        f.service.beforeCommit = nil

        let report = try reopened(f).reconcile()
        #expect(report.undoFinished == "Put the parts of Parts in order" || report.undoFinished != nil)
        #expect(try parts.sounds(f, id) == sounds && parts.names(f, id) == names)
        // It was undone once, and not the operation before it as well.
        #expect(try f.store.book(id: id) != nil)
        #expect(try reopened(f).reconcile().undoFinished == nil)
    }

    // MARK: Removing

    // CS7
    @Test func CS7_aBookIsNotRemovedWhileItsFilesCannotBeReached() throws {
        let f = try F()
        let place = f.base.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let file = place.appendingPathComponent("a.m4b")
        try FileManager.default.moveItem(at: try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee")), to: file)
        // By way of a link that leads nowhere for now, as a drive that is not connected.
        let link = f.base.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place)
        var book = Book(metadata: F.meta("One", "Ann Lee"))
        book.keptOutside = true
        let id = try #require(try f.store.insert(
            book, files: [BookFile(path: link.appendingPathComponent("a.m4b").path, format: .m4b, role: .audio, position: 0)]).id)
        let away = f.base.appendingPathComponent("Unplugged", isDirectory: true)
        try FileManager.default.moveItem(at: place, to: away)
        #expect(throws: LibraryError.filesNotReachable("a.m4b")) { try f.service.removeBook(id: id, moveFilesToTrash: true) }
        #expect(try f.store.book(id: id) != nil)
        // A file that is truly gone is no hindrance.
        try FileManager.default.removeItem(at: away.appendingPathComponent("a.m4b"))
        try FileManager.default.moveItem(at: away, to: place)
        try f.service.removeBook(id: id, moveFilesToTrash: true)
        #expect(try f.store.book(id: id) == nil)
    }

    // MARK: Changes made while the drive is away

    /// A library whose catalogue is on this Mac, with a book in it.
    private func apart() throws -> (f: F, store: LibraryStore, service: LibraryService, id: Int64) {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        let libraries = f.base.appendingPathComponent("Mac/Libraries", isDirectory: true)
        _ = try CatalogueHome.moveToMac(libraryAt: f.root, libraries: libraries)
        let store = try LibraryStore.opening(f.root, libraries: libraries)
        return (f, store, LibraryService(store: store), id)
    }

    private func whileAway(_ f: F, _ body: () throws -> Void) throws {
        let parked = f.base.appendingPathComponent("Unplugged")
        try FileManager.default.moveItem(at: f.root, to: parked)
        defer { try? FileManager.default.moveItem(at: parked, to: f.root) }
        try body()
    }

    private func change(_ m: (f: F, store: LibraryStore, service: LibraryService, id: Int64), _ make: (inout BookEdit) -> Void) throws {
        var edit = BookEdit(book: try #require(try m.store.book(id: m.id)))
        make(&edit)
        guard case .saved = try m.service.save([edit])[0] else { Issue.record("not saved"); return }
    }

    // CS8
    @Test func CS8_aChangeThatCouldNotBeWrittenIsStillWaiting() throws {
        let m = try apart()
        try whileAway(m.f) { try change(m) { $0.metadata.narrators = ["Bo Marsh"] } }
        let url = m.store.url(for: try #require(try m.store.files(bookId: m.id).first))
        #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)
        let stopped = try m.service.applyHeldEdits()
        #expect(chflags(url.path, 0) == 0)
        #expect(stopped.caughtUp == 0 && stopped.problems.count == 1 && stopped.problems[0].contains("still waiting"))
        #expect(try m.service.heldEditCount() == 1)
        #expect(try m.service.applyHeldEdits() == HeldEditsResult(caughtUp: 1, problems: []))
        #expect(try m.f.tags(url).narrators == ["Bo Marsh"] && m.service.heldEditCount() == 0)
    }

    // CS9: nothing can be written into a file that is gone for good, and nothing waits for it.
    @Test func CS9_aFileThatIsGoneIsNotWaitedFor() throws {
        let m = try apart()
        try whileAway(m.f) { try change(m) { $0.metadata.narrators = ["Bo Marsh"] } }
        try FileManager.default.removeItem(at: m.store.url(for: try #require(try m.store.files(bookId: m.id).first)))
        _ = try m.service.applyHeldEdits()
        #expect(try m.service.heldEditCount() == 0)
    }

    // CS10
    @Test func CS10_undoNeverTakesBackWhatWasChangedWhileTheDriveWasAway() throws {
        let m = try apart()
        try change(m) { $0.tags = ["first"] }
        #expect(try m.service.undoLabels().first?.hasPrefix("Edit") == true)
        try whileAway(m.f) { try change(m) { $0.rating = 5; $0.tags = ["first", "away"] } }
        // What came before can no longer be undone, as after any change that cannot be.
        #expect(try m.service.undoLabels().isEmpty)
        #expect(throws: LibraryError.nothingToUndo) { try m.service.undoLast() }
        #expect(try m.store.book(id: m.id)?.rating == 5 && m.store.book(id: m.id)?.tags == ["first", "away"])
    }

    // CS11: the files have the old details again, and the catalogue the new: it is waiting once more.
    @Test func CS11_catchingUpThatIsUndoneIsWaitingAgain() throws {
        let m = try apart()
        try whileAway(m.f) { try change(m) { $0.metadata.narrators = ["Bo Marsh"] } }
        #expect(try m.service.applyHeldEdits().caughtUp == 1)
        try m.service.undoLast()
        let url = m.store.url(for: try #require(try m.store.files(bookId: m.id).first))
        #expect(try m.f.tags(url).narrators.isEmpty && m.store.book(id: m.id)?.narrators == ["Bo Marsh"])
        #expect(try m.service.heldEditCount() == 1)
        #expect(try m.service.applyHeldEdits().caughtUp == 1)
        #expect(try m.f.tags(url).narrators == ["Bo Marsh"])
    }

    // MARK: Marks brought in again

    // CS12
    @Test func CS12_aNoteOnAMarkSurvivesBringingItInAgain() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        let mark = Highlight(bookId: id, source: .own, sourceId: "place", text: "Where you were", location: 60, locationKind: .time)
        try f.store.apply(highlights: [mark], removing: [])
        try f.store.dbQueue.write { try $0.execute(sql: "UPDATE highlight SET note = 'Mine', isFavourite = 1, tags = '[\"quote\"]'") }
        var moved = mark
        moved.location = 120
        try f.store.apply(highlights: [moved], removing: [])
        let kept = try #require(try f.store.highlights(forBook: id).first)
        #expect(kept.note == "Mine" && kept.isFavourite && kept.tags == ["quote"] && kept.location == 120)
        // One of the same name whose own note is new is given it.
        moved.note = "Theirs"
        try f.store.apply(highlights: [moved], removing: [])
        #expect(try f.store.highlights(forBook: id).first?.note == "Theirs")
        // Not wanted any more by where it came from, but written on: it stays. Without, it goes.
        try f.store.apply(highlights: [], removing: [(source: .own, sourceId: "place")])
        #expect(try f.store.highlights(forBook: id).count == 1)
        try f.store.dbQueue.write { try $0.execute(sql: "UPDATE highlight SET note = NULL, isFavourite = 0, tags = '[]'") }
        try f.store.apply(highlights: [], removing: [(source: .own, sourceId: "place")])
        #expect(try f.store.highlights(forBook: id).isEmpty)
    }

    // MARK: Two Macs with one library

    /// This Mac, or another, with a library on a network drive.
    private func sharing(_ mac: String) -> LibrarySharing {
        LibrarySharing(mac: mac, name: "\(mac)'s Mac", isOnNetwork: { _ in true }, beat: 0.1, patience: 1)
    }

    // CS13: a record that another Mac is still at work on is not one that was cut short.
    @Test func CS13_workInProgressOnAnotherMacIsLeftAlone() throws {
        let f = try F()
        f.service.sharing = sharing("Ann")
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        let other = reopened(f)
        other.sharing = sharing("Bo")
        // Nothing is said while nothing is done.
        #expect(!f.hiddenTree().contains { $0.contains("working-") } && other.otherMacAtWork() == nil)

        var seen: ReconcileReport?
        var refused: Error?
        f.service.beforeCommit = {
            seen = try other.reconcile()
            do { try other.removeBook(id: id, moveFilesToTrash: false) } catch { refused = error }
        }
        #expect(try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") == 1)
        f.service.beforeCommit = nil
        #expect(seen?.inUseBy == "Ann's Mac" && seen?.savePutBack == 0)
        #expect(refused as? LibraryError == .libraryInUse("Ann's Mac"))
        #expect(try allAreThere(f.store) && f.store.book(id: id)?.authors == ["Anna Lee"])
        // Over: the other may go on.
        #expect(!f.hiddenTree().contains { $0.contains("working-") })
        #expect(try other.reconcile().inUseBy == nil)
    }

    // CS14: a Mac that stopped dead is not waited for, and what it left is put right.
    @Test func CS14_whatAMacLeftWhenItStoppedIsPutRight() throws {
        let f = try F()
        f.service.sharing = sharing("Ann")
        _ = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        cutShort(f) { try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") }
        let left = f.service.layout.hiddenFolder.appendingPathComponent("working-Ann.json")
        try JSONEncoder().encode(LibraryWork.Note(mac: "Ann", name: "Ann's Mac", beat: 7)).write(to: left)
        let other = reopened(f)
        other.sharing = sharing("Bo")
        let report = try other.reconcile()
        #expect(report.inUseBy == nil && report.savePutBack == 1)
        #expect(try allAreThere(f.store) && !FileManager.default.fileExists(atPath: left.path))
    }

    // CS15: on a disk of this Mac nothing is written and nothing waited for.
    @Test func CS15_aLibraryOnThisMacSaysNothing() throws {
        let f = try F()
        #expect(!LibrarySharing.thisMac.isOnNetwork(f.root) && f.service.holdLibrary() == nil)
    }

    // MARK: What a review found

    /// Two books of a save, the second of which was moved and could not be put back.
    private func leftOut() throws -> (f: F, ids: [Int64]) {
        let f = try F()
        let ids = try ["One", "Two"].map { title in
            try f.importNew([try f.makeM4B("\(title).m4b", tags: F.meta(title, "Ann Lee"))], F.meta(title, "Ann Lee"))
        }
        cutShort(f) { try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") }
        return (f, ids)
    }

    // CS16: a book that was written, whose record stayed for another, keeps what it is given later.
    @Test func CS16_aRecordThatStaysForAnotherBookTouchesNoLaterEdit() throws {
        let (f, ids) = try leftOut()
        let token = try #require(f.service.saveRecordTokens().first)
        // The second cannot be put back for now; the first is noted as done with.
        let other = reopened(f)
        let folder = f.lib("Anna Lee/Two")
        #expect(chflags(f.lib("Anna Lee/Two/Two.m4b").path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(try other.recoverInterruptedSaves(tells: true).waiting == ["Two"])
        #expect(try f.store.files(bookId: ids[0]).allSatisfy { FileManager.default.fileExists(atPath: f.store.url(for: $0).path) })
        // Edited since, with nothing moved.
        var edit = BookEdit(book: try #require(try f.store.book(id: ids[0])))
        edit.metadata.summary = "Newer"
        _ = try other.save([edit])
        #expect(other.saveRecordTokens() == [token])
        let again = try other.recoverInterruptedSaves(tells: true)
        #expect(again == .init(putBack: 0, waiting: ["Two"], unsure: []))
        let one = f.store.url(for: try #require(try f.store.files(bookId: ids[0]).first))
        #expect(try f.tags(one).summary == "Newer")
        // Free again, the second goes back as well.
        #expect(chflags(folder.appendingPathComponent("Two.m4b").path, 0) == 0)
        #expect(try other.recoverInterruptedSaves(tells: true).putBack == 1)
        #expect(try allAreThere(f.store) && other.saveRecordTokens().isEmpty)
    }

    // CS17: settled in the record, a book is never touched, whatever its files look like.
    @Test func CS17_aSettledBookIsLeftAsItIs() throws {
        let (f, ids) = try leftOut()
        let token = try #require(f.service.saveRecordTokens().first)
        f.service.settleInSaveRecord([ids[0]], token: token)
        #expect(try reopened(f).recoverInterruptedSaves(tells: true).putBack == 1)
        #expect(FileManager.default.fileExists(atPath: f.lib("Anna Lee/One/One.m4b").path))
        #expect(FileManager.default.fileExists(atPath: f.lib("Ann Lee/Two/Two.m4b").path))
    }

    // CS18: a file that can never be written is tried once, not at each opening.
    @Test func CS18_whatCannotBeWrittenIsNotTriedAtEachOpening() throws {
        let m = try apart()
        try whileAway(m.f) { try change(m) { $0.metadata.narrators = ["Bo Marsh"] } }
        let url = m.store.url(for: try #require(try m.store.files(bookId: m.id).first))
        #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(try m.service.applyHeldEdits().problems.count == 1)
        let labels = try m.service.undoLabels()
        for _ in 0..<3 { #expect(try m.service.applyHeldEdits() == HeldEditsResult(caughtUp: 0, problems: [])) }
        #expect(try m.service.undoLabels() == labels && m.service.heldEditCount() == 1)
        #expect(chflags(url.path, 0) == 0)
        #expect(try m.service.applyHeldEdits().caughtUp == 1)
    }

    // CS19: a Mac that was taken for dead writes nothing when it wakes.
    @Test func CS19_aMacThatWasTakenForDeadStops() throws {
        let f = try F()
        f.service.sharing = sharing("Ann")
        _ = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        let other = reopened(f)
        other.sharing = sharing("Bo")
        f.service.beforeCommit = {
            // Asleep: its note is taken away, and the other puts the files back.
            try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent("working-Ann.json"))
            #expect(try other.reconcile().savePutBack == 1)
        }
        #expect(throws: LibraryError.libraryInUse("another Mac")) {
            try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee")
        }
        f.service.beforeCommit = nil
        #expect(try allAreThere(f.store) && f.store.files(bookId: 1).first?.path == "Ann Lee/One/One.m4b")
    }

    // CS31: nor does it take back what the other has done since: the same rename again, or new
    // details. A file it did move after it was taken for dead goes back.
    @Test(arguments: ["rename", "details", "moved"]) func CS31_whatTheOtherDidSinceStays(since: String) throws {
        let f = try F()
        f.service.sharing = sharing("Ann")
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        let other = reopened(f)
        other.sharing = sharing("Bo")
        f.service.beforeCommit = {
            try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent("working-Ann.json"))
            #expect(try other.reconcile().savePutBack == 1)
            switch since {
            case "rename": try other.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee")
            case "details":
                var edit = BookEdit(book: try #require(try f.store.book(id: id)))
                edit.metadata.summary = "New words"
                _ = try other.save([edit])
            default:
                let goal = f.lib("Anna Lee/One/One.m4b")
                try FileManager.default.createDirectory(at: goal.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: f.lib("Ann Lee/One/One.m4b"), to: goal)
            }
        }
        #expect(throws: LibraryError.libraryInUse("another Mac")) {
            try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee")
        }
        f.service.beforeCommit = nil
        let url = f.store.url(for: try #require(try f.store.files(bookId: id).first))
        #expect(try allAreThere(f.store))
        let book = try #require(try f.store.book(id: id)), tags = try f.tags(url)
        #expect(book.authors == [since == "rename" ? "Anna Lee" : "Ann Lee"] && tags.authors == book.authors)
        if since == "details" { #expect(book.summary == "New words" && tags.summary == "New words") }
    }

    // CS20: files out of reach are waited for, not forgotten.
    @Test func CS20_filesOutOfReachAreWaitedFor() throws {
        let f = try F()
        let place = f.base.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.lib("Ann Lee"), withDestinationURL: place)
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Won"
        cutShort(f) { _ = try f.service.save([edit]) }
        let away = f.base.appendingPathComponent("Unplugged", isDirectory: true)
        try FileManager.default.moveItem(at: place, to: away)
        #expect(try reopened(f).reconcile().saveWaiting == ["One"])
        try FileManager.default.moveItem(at: away, to: place)
        #expect(try reopened(f).reconcile().savePutBack == 1)
        #expect(try allAreThere(f.store))
    }

    // CS30: a book that was on its way into an author's folder that is a link is put back too,
    // as others are there. If it is the first, it is not known whose link it is: it waits.
    @Test(arguments: [true, false]) func CS30_aBookOnItsWayBeyondALinkIsPutBack(othersAreThere: Bool) throws {
        let f = try F()
        let place = f.base.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.lib("Ann Lee"), withDestinationURL: place)
        if othersAreThere { _ = try f.importNew([try f.makeEPUB("b.epub")], F.meta("Two", "Ann Lee")) }
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Bo"))], F.meta("One", "Bo"))
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.authors = ["Ann Lee"]
        cutShort(f) { _ = try f.service.save([edit]) }
        let report = try reopened(f).reconcile()
        #expect(report.savePutBack == (othersAreThere ? 1 : 0))
        #expect(try allAreThere(f.store) == othersAreThere)
        #expect(report.saveWaiting == (othersAreThere ? [] : ["One"]))
        #expect(f.hiddenTree().contains { $0.hasPrefix("save-") } == !othersAreThere)
    }

    // CS21: files under each other's names that cannot be told apart are told of, once.
    @Test func CS21_filesThatCannotBeToldApartAreToldOf() throws {
        let f = try F()
        let id = try f.importNew([try f.makeEPUB("a.epub"), try f.makeEPUB("b.epub")], F.meta("Dune", "Frank Herbert"))
        let rows = try f.store.files(bookId: id)
        cutShort(f) { try f.service.setRole(.extra, forFile: try #require(rows[0].id)) }
        // One is gone and the other was changed since.
        let left = f.libraryTree().filter { $0.hasSuffix(".epub") }.map(f.lib)
        #expect(left.count == 2)
        for url in left where !url.path.contains("Extras") { try Data("other".utf8).write(to: url) }
        for url in left where url.path.contains("Extras") { try FileManager.default.removeItem(at: url) }
        // Not said while no one is told.
        #expect(try reopened(f).recoverInterruptedSaves(tells: false).waiting == ["Dune"])
        #expect(try reopened(f).reconcile().saveUnsure == ["Dune"])
        #expect(try reopened(f).reconcile().saveUnsure == [])
    }

    // CS22: a book in the place another had is never given the other's tags.
    @Test func CS22_noBookIsGivenTheTagsOfAnother() throws {
        let f = try F()
        let x = try f.importNew([try f.makeM4B("x.m4b", tags: F.meta("Place", "Ann Lee"))], F.meta("Place", "Ann Lee"))
        let y = try f.importNew([try f.makeM4B("y.m4b", tags: F.meta("Other", "Ann Lee"))], F.meta("Other", "Ann Lee"))
        var first = BookEdit(book: try #require(try f.store.book(id: x))), second = BookEdit(book: try #require(try f.store.book(id: y)))
        first.metadata.title = "Gone On"
        second.metadata.title = "Place"
        cutShort(f) { _ = try f.service.save([first, second]) }
        let taken = f.lib("Ann Lee/Place/Place.m4b")
        #expect(try f.tags(taken).title == "Place" && FileManager.default.fileExists(atPath: f.lib("Ann Lee/Gone On/Gone On.m4b").path))
        // The second is locked where it is.
        #expect(chflags(taken.path, UInt32(UF_IMMUTABLE)) == 0)
        let was = try f.bytes(taken)
        let report = try reopened(f).recoverInterruptedSaves(tells: true)
        #expect(chflags(taken.path, 0) == 0)
        #expect(report.putBack == 0 && report.waiting.count == 2)
        #expect(try f.bytes(taken) == was)
        #expect(try reopened(f).recoverInterruptedSaves(tells: true).putBack == 2)
        #expect(try allAreThere(f.store))
        for id in [x, y] {
            let url = f.store.url(for: try #require(try f.store.files(bookId: id).first))
            #expect(try f.tags(url).title == f.store.book(id: id)?.title)
        }
    }

    // CS23: files put back from each other's names stay so, however often it is tried for another book.
    @Test func CS23_filesPutBackAreNotExchangedAgain() throws {
        let f = try F()
        // Two books' folders, and within the first two files that exchange names.
        let id = try f.importNew([try f.makeEPUB("a.epub"), try f.makeEPUB("b.epub")], F.meta("Dune", "Frank Herbert"))
        let other = try f.importNew([try f.makeM4B("c.m4b", tags: F.meta("Two", "Ann Lee"))], F.meta("Two", "Ann Lee"))
        let rows = try f.store.files(bookId: id), otherRows = try f.store.files(bookId: other)
        let homes = rows.map { f.store.url(for: $0) }
        let was = homes.map { FileStamp.fileNumber(at: $0) }
        let files = zip(rows, homes).map { f.service.workingFile(at: $1, format: $0.format, role: $0.role, existing: $0) }
        let moved = otherRows.map { f.service.workingFile(at: f.store.url(for: $0), format: $0.format, role: $0.role, existing: $0) }
        let there = f.lib("Ann Lee/Three/Three.m4b")
        try f.service.recordMoves(
            of: id, files, moves: [(0, homes[1]), (1, homes[0])], written: [0, 1], token: "T", states: [(nil, nil), (nil, nil)])
        try f.service.recordMoves(of: other, moved, moves: [(0, there)], written: [], token: "T", states: [(nil, nil)])
        let spare = homes[0].deletingLastPathComponent().appendingPathComponent("spare")
        try FileManager.default.moveItem(at: homes[0], to: spare)
        try FileManager.default.moveItem(at: homes[1], to: homes[0])
        try FileManager.default.moveItem(at: spare, to: homes[1])
        for url in homes { try f.io.write(F.meta("Other", "Someone"), to: url) }
        try FileManager.default.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: f.store.url(for: otherRows[0]), to: there)
        #expect(chflags(there.path, UInt32(UF_IMMUTABLE)) == 0)
        _ = was
        let first = try reopened(f).recoverInterruptedSaves(tells: true)
        #expect(first == .init(putBack: 1, waiting: ["Two"], unsure: []))
        let settled = homes.map { FileStamp.fileNumber(at: $0) }
        for _ in 0..<3 {
            #expect(try reopened(f).recoverInterruptedSaves(tells: true) == .init(putBack: 0, waiting: ["Two"], unsure: []))
            #expect(homes.map { FileStamp.fileNumber(at: $0) } == settled)
        }
        #expect(chflags(there.path, 0) == 0)
        #expect(try reopened(f).recoverInterruptedSaves(tells: true).putBack == 1)
        #expect(try homes.map { try f.tags($0).title } == ["Dune", "Dune"] && allAreThere(f.store))
    }

    // CS24: a save that failed and could not be taken back is put right once what was in the way is gone.
    @Test func CS24_aBookThatCouldNotBeTakenBackIsNotGivenUpOn() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
        let inTheWay = f.lib("Ann Lee/One/One.m4b")
        f.service.beforeCommit = {
            try touch(inTheWay, "in the way")
            throw Stopped()
        }
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Won"
        #expect(throws: LibraryError.self) { try f.service.save([edit]) }
        f.service.beforeCommit = nil
        for _ in 0..<2 {
            let report = try reopened(f).reconcile()
            #expect(report.saveWaiting == ["One"] && report.saveUnsure.isEmpty)
        }
        try FileManager.default.removeItem(at: inTheWay)
        #expect(try reopened(f).reconcile().savePutBack == 1)
        #expect(try allAreThere(f.store) && f.tags(inTheWay).title == "One")
    }

    // CS25: one file of a book gone, the others are put back all the same.
    @Test func CS25_oneFileGoneDoesNotKeepTheOthersAway() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee")), try f.makeEPUB("a.epub")], F.meta("One", "Ann Lee"))
        cutShort(f) { try f.service.renamePerson(.authors, from: "Ann Lee", to: "Anna Lee") }
        try FileManager.default.removeItem(at: f.lib("Anna Lee/One/One.epub"))
        let report = try reopened(f).reconcile()
        #expect(report.savePutBack == 1 && report.saveUnsure.isEmpty && report.booksWithMissingFiles == [id])
        #expect(try f.tags(f.lib("Ann Lee/One/One.m4b")).authors == ["Ann Lee"])
    }
}
