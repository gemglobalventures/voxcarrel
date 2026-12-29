import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// PR1 to PR14: the records of work in progress are files in the library's folder, which others
/// who share it can write. One that was made up moves, removes and overwrites nothing outside
/// the library, and never stops the app.
@Suite struct PlantedRecordTests {
    typealias F = LibraryFixture

    private struct Scene {
        let f: F
        let id: Int64
        let book: URL
        /// Beside the library, with a file that is nobody's business.
        let outside: URL
        let secret: URL
        var hidden: URL { f.service.layout.hiddenFolder }

        init() throws {
            f = try F()
            id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("One", "Ann Lee"))], F.meta("One", "Ann Lee"))
            book = f.store.url(for: try #require(try f.store.files(bookId: id).first))
            outside = try makeTempDir().resolvingSymlinksInPath()
            secret = outside.appendingPathComponent("secret")
            try Data("secret".utf8).write(to: secret)
            try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        }

        var path: String { f.service.recordPath(book) }
        /// The way from the library to `url`, by "..".
        func wayOut(to url: URL) -> String {
            let up = f.service.layout.root.resolvingSymlinksInPath().pathComponents.count - 1
            return String(repeating: "../", count: up) + url.path.dropFirst()
        }
        func plant(_ value: some Encodable, _ name: String) throws {
            try JSONEncoder().encode(value).write(to: hidden.appendingPathComponent(name))
        }
        func service() -> LibraryService {
            LibraryService(store: f.store, metadataIO: FileMetadataIO(), organiser: Organiser())
        }
        func open() { _ = try? service().reconcile() }
        func expectUntouched(_ place: SourceLocation = #_sourceLocation) {
            #expect((try? Data(contentsOf: secret)) == Data("secret".utf8), sourceLocation: place)
            #expect((try? FileManager.default.contentsOfDirectory(atPath: outside.path)) == ["secret"], sourceLocation: place)
            #expect(FileManager.default.fileExists(atPath: book.path), sourceLocation: place)
        }
        func stamp(_ url: URL) throws -> FileStamp { try #require(FileStamp(fileAt: url)) }
    }

    private func merge(_ s: Scene, from: String, to: String) -> MergeIntent {
        var intent = MergeIntent(token: "T", keptId: s.id)
        intent.moves = [.init(from: from, to: to, identity: 0, mayChange: true)]
        return intent
    }

    @Test(arguments: [true, false]) func PR1_aMergeMovesNothingOutOfTheLibrary(byWayOut: Bool) throws {
        let s = try Scene()
        let evil = s.f.service.layout.root.appendingPathComponent("evil.txt")
        try Data("evil".utf8).write(to: evil)
        let goal = s.outside.appendingPathComponent("planted")
        try s.plant(merge(s, from: byWayOut ? s.wayOut(to: goal) : goal.path, to: "evil.txt"), "merge.json")
        #expect(try s.service().recoverInterruptedMerge().problem != nil)
        s.expectUntouched()
        // It can be given up.
        try s.service().discardInterruptedMerge()
        #expect(try s.service().reconcile().mergeProblem == nil)
    }

    @Test(arguments: [true, false]) func PR2_aMergeTakesNothingIntoTheLibrary(byWayOut: Bool) throws {
        let s = try Scene()
        try s.plant(merge(s, from: "stolen.txt", to: byWayOut ? s.wayOut(to: s.secret) : s.secret.path), "merge.json")
        s.open()
        s.expectUntouched()
    }

    @Test func PR3_aMergeWritesOverNothingOutside() throws {
        let s = try Scene()
        let undo = s.f.service.undoFolder("T")
        try FileManager.default.createDirectory(at: undo, withIntermediateDirectories: true)
        try Data("evil".utf8).write(to: undo.appendingPathComponent("0.orig"))
        var intent = MergeIntent(token: "T", keptId: s.id)
        intent.written = [.init(
            origin: s.secret.path, path: s.secret.path, original: "0.orig", identity: 0, before: try s.stamp(s.secret))]
        try s.plant(intent, "merge.json")
        s.open()
        s.expectUntouched()
        // Nor is a file from elsewhere taken for the one kept.
        intent.written = [.init(origin: s.path, path: s.path, original: "../../../" + s.wayOut(to: s.secret), identity: 0, before: try s.stamp(s.book))]
        let was = try Data(contentsOf: s.book)
        try s.plant(intent, "merge.json")
        s.open()
        s.expectUntouched()
        #expect(try Data(contentsOf: s.book) == was)
    }

    // PR13: nor by a link in the place of the folder, or of the one it is in.
    @Test(arguments: [true, false]) func PR13_nothingIsTakenThroughALinkedUndoFolder(whole: Bool) throws {
        let s = try Scene()
        let undo = s.f.service.layout.undoFolder
        if whole {
            try? FileManager.default.removeItem(at: undo)
            try FileManager.default.createDirectory(at: s.outside.appendingPathComponent("T"), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: s.secret, to: s.outside.appendingPathComponent("T/secret"))
            try FileManager.default.createSymbolicLink(at: undo, withDestinationURL: s.outside)
        } else {
            try FileManager.default.createDirectory(at: undo, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: undo.appendingPathComponent("T"), withDestinationURL: s.outside)
        }
        let was = try Data(contentsOf: s.book)
        var intent = MergeIntent(token: "T", keptId: s.id)
        intent.written = [.init(origin: s.path, path: s.path, original: "secret", identity: 0, before: try s.stamp(s.book))]
        try s.plant(intent, "merge.json")
        s.open()
        #expect(try Data(contentsOf: s.book) == was)
        let secret = whole ? s.outside.appendingPathComponent("T/secret") : s.secret
        #expect((try? Data(contentsOf: secret)) == Data("secret".utf8))
    }

    @Test(arguments: ["merge.json", "parts-order.json"]) func PR4_aTokenRemovesNoFolder(name: String) throws {
        let s = try Scene()
        let token = "../../" + s.wayOut(to: s.outside)
        try FileManager.default.createDirectory(at: s.f.service.layout.undoFolder, withIntermediateDirectories: true)
        if name == "merge.json" {
            try s.plant(MergeIntent(token: token, keptId: s.id), name)
        } else {
            try s.plant(PartsOrderIntent(token: token, bookId: s.id, files: []), name)
        }
        s.open()
        s.expectUntouched()
    }

    @Test(arguments: ["save-...jsonl", "save-.jsonl", "save-..jsonl"]) func PR5_aRecordsNameRemovesNoFolder(name: String) throws {
        let s = try Scene()
        let kept = s.f.service.undoFolder("K").appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: kept)
        try Data().write(to: s.hidden.appendingPathComponent(name))
        try s.service().recoverInterruptedSaves(tells: true)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        s.expectUntouched()
    }

    @Test(arguments: [true, false]) func PR6_aSaveTakesNothingIntoTheLibrary(byWayOut: Bool) throws {
        let s = try Scene()
        let stamp = try s.stamp(s.book)
        let away = s.outside.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: s.book, to: away)
        try s.plant(MovedBook(bookId: s.id, files: [
            .init(file: .init(from: s.path, to: byWayOut ? s.wayOut(to: s.secret) : s.secret.path, stamp: stamp), number: nil)
        ]), "save-T.jsonl")
        s.open()
        #expect(!FileManager.default.fileExists(atPath: s.book.path))
        try FileManager.default.moveItem(at: away, to: s.book)
        s.expectUntouched()
    }

    // PR14: nor through a link put where an author's folder was, though the catalogue has books there.
    @Test func PR14_aLinkInTheAuthorsPlaceGivesNothingUp() throws {
        let s = try Scene()
        let id = try s.f.importNew([try s.f.makeM4B("b.m4b", tags: F.meta("Two", "Bo"))], F.meta("Two", "Bo"))
        let book = s.f.store.url(for: try #require(try s.f.store.files(bookId: id).first))
        let author = s.f.lib("Ann Lee")
        try FileManager.default.removeItem(at: author)
        try FileManager.default.createSymbolicLink(at: author, withDestinationURL: s.outside)
        try FileManager.default.removeItem(at: book)
        try s.plant(MovedBook(bookId: id, files: [
            .init(file: .init(from: s.f.service.recordPath(book), to: "Ann Lee/secret", stamp: try s.stamp(s.secret)), number: nil)
        ]), "save-T.jsonl")
        s.open()
        #expect((try? Data(contentsOf: s.secret)) == Data("secret".utf8))
        #expect(!FileManager.default.fileExists(atPath: book.path))
    }

    @Test func PR7_anOrderOfPartsTakesNothingIntoTheLibrary() throws {
        let s = try Scene()
        let away = s.outside.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: s.book, to: away)
        try s.plant(PartsOrderIntent(token: "T", bookId: s.id, files: [
            .init(from: s.path, to: s.secret.path, stamp: try s.stamp(s.secret))
        ]), "parts-order.json")
        s.open()
        #expect(!FileManager.default.fileExists(atPath: s.book.path))
        try FileManager.default.moveItem(at: away, to: s.book)
        s.expectUntouched()
    }

    @Test func PR8_aChangeOfLayoutTakesNoFolderIn() throws {
        let s = try Scene()
        let home = s.book.deletingLastPathComponent()
        let away = s.outside.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: home, to: away)
        var intent = LayoutIntent(token: "T", committedWhenJournalHolds: true)
        intent.moves = [.init(
            from: s.f.service.recordPath(home), to: s.wayOut(to: s.outside), parkedAt: nil,
            identity: try #require(LibraryService.folderIdentity(s.outside)))]
        try s.plant(intent, LayoutIntent.fileName)
        let problem = try s.service().recoverInterruptedLayoutChange().problem
        #expect(problem?.contains("does not fit this library") == true, "\(problem ?? "none")")
        #expect(!FileManager.default.fileExists(atPath: home.path))
        try? FileManager.default.moveItem(at: away, to: home)
        s.expectUntouched()
        try s.service().discardInterruptedLayoutChange()
        #expect(try s.service().reconcile().layoutChangeProblem == nil)
    }

    @Test func PR9_aShortListDoesNotStopTheApp() throws {
        let s = try Scene()
        var stamp = try s.stamp(s.book)
        stamp.size += 1
        var moved = MovedBook(bookId: s.id, files: [.init(file: .init(from: s.path, to: "x.m4b", stamp: stamp), number: nil)])
        moved.back = []
        try s.plant(moved, "save-T.jsonl")
        s.open()
        s.expectUntouched()
    }

    @Test func PR10_aDateBeyondReasonDoesNotStopTheApp() throws {
        let s = try Scene()
        var stamp = try s.stamp(s.book)
        stamp.seconds = .min
        stamp.nanoseconds = .min
        try s.plant(MovedBook(bookId: s.id, files: [.init(file: .init(from: s.path, to: "x.m4b", stamp: stamp), number: nil)]), "save-T.jsonl")
        s.open()
        s.expectUntouched()
    }

    // A link where undo data is kept is not a place to clear.
    @Test func PR11_nothingIsClearedThroughALink() throws {
        let s = try Scene()
        try? FileManager.default.removeItem(at: s.f.service.layout.undoFolder)
        try FileManager.default.createSymbolicLink(at: s.f.service.layout.undoFolder, withDestinationURL: s.outside)
        s.f.service.discardUndoData(except: nil)
        s.expectUntouched()
    }

    // Nor is the note of a Mac at work written through one, and its name is shown short and plain.
    @Test func PR12_theNoteOfAMacAtWork() throws {
        let s = try Scene()
        let note = s.hidden.appendingPathComponent("working-m.json")
        try FileManager.default.createSymbolicLink(at: note, withDestinationURL: s.secret)
        let work = LibraryWork(in: s.hidden, mac: "m", name: "A Mac", every: 0.02)
        #expect(work != nil && LibraryWork.read(note)?.name == "A Mac")
        // Put there while it works.
        unlink(note.path)
        try FileManager.default.createSymbolicLink(at: note, withDestinationURL: s.secret)
        Thread.sleep(forTimeInterval: 0.2)
        withExtendedLifetime(work) {}
        s.expectUntouched()
        #expect(LibraryWork.Note(mac: "m", name: "Mac\n\u{202E}" + String(repeating: "x", count: 500), beat: 1).shownName.count == 60)
        #expect(LibraryWork.Note(mac: "m", name: "Guy’s Mac", beat: 1).shownName == "Guy’s Mac")
        #expect(LibraryWork.Note(mac: "m", name: "\n", beat: 1).shownName == "another Mac")
        // A folder is no note.
        try FileManager.default.createDirectory(at: s.hidden.appendingPathComponent("working-x"), withIntermediateDirectories: true)
        #expect(!LibraryWork.notes(in: s.hidden).contains { $0.url.lastPathComponent == "working-x" })
    }
}
