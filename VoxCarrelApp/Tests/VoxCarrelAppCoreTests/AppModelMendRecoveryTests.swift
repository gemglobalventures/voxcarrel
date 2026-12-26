import Foundation
import Testing
import VoxCarrelFixtures

@testable import VoxCarrelAppCore
@testable import VoxCarrelCore

/// What the app does about a mend of audio files that was interrupted: as for a merge
/// (`AppModelMergeRecoveryTests`).
@MainActor
@Suite struct AppModelMendRecoveryTests {
    struct Stopped: Error {}

    /// The merge tests' library, the index of whose audiobook was at the end, and whose mend
    /// stopped dead once the file was mended.
    private func interrupted() throws -> (h: Harness, file: URL, before: Data) {
        let library = try MergeLibrary()
        let books = try library.ownersCase()
        let store = try LibraryStore(libraryRoot: library.root)
        let service = LibraryService(store: store)
        let row = try #require(try store.files(bookId: books.audio).first { $0.role == .audio })
        let file = store.url(for: row)
        try MediaFixtures.makeAAC(at: file.appendingPathExtension("new.m4b"), seconds: 3)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: file.appendingPathExtension("new.m4b"))
        try MediaFixtures.moveIndexToEnd(file)
        let before = try Data(contentsOf: file)
        service.mendCheckpoint = { if $0 == .mended(1) { throw Stopped() } }
        #expect(throws: Stopped.self) {
            try service.mendAudio(fileIds: [try #require(row.id)], kinds: [.index])
        }
        #expect(try service.hasInterruptedMend && Data(contentsOf: file) != before)
        return (try Harness(root: library.root), file, before)
    }

    @Test func aMendThatWasInterruptedIsPutBackAndToldInTheLaunchCheck() async throws {
        let (h, file, before) = try interrupted()
        await h.model.start()
        #expect(try Data(contentsOf: file) == before)
        let summary = try #require(h.model.libraryCheckSummary)
        #expect(summary.recoveredLayout == "Mending audio files was interrupted. The files have been put back as they were.")
        #expect(summary.intro == "VoxCarrel looked over the library folder as it opened.")
        #expect(summary.layoutProblem == nil && !h.model.layoutChangeIsUnresolved && h.model.canImport)
    }

    /// On a network drive that is slow to answer, the mend is put right and the books are shown
    /// without waiting for the size of every file. The size is then that of the file put back.
    @Test func aMendIsPutBackBeforeASlowDriveHasAnswered() async throws {
        let (h, file, before) = try interrupted()
        let drive = SlowDrive()
        h.model.askFile = drive.ask
        let opening = Task { await h.model.start() }
        for _ in 0..<500 where h.model.rows.isEmpty || h.model.busyLabel != nil || h.model.libraryCheckSummary == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!h.model.rows.isEmpty && h.model.busyLabel == nil)
        #expect(h.model.libraryCheckSummary?.recoveredLayout?.contains("put back") == true)
        #expect(try Data(contentsOf: file) == before)
        #expect(h.model.sidebar.diskBytes == 0)
        drive.letAnswer()
        await opening.value
        await h.model.settle()
        let store = try LibraryStore(libraryRoot: h.root)
        let sizes = try store.allFiles().map { LibraryWorker.sizeOnDisk(store.url(for: $0)) ?? 0 }
        #expect(h.model.sidebar.diskBytes == sizes.reduce(0, +))
    }

    @Test func aFileOfTheMendThatChangedSinceIsNamed() async throws {
        let (h, file, _) = try interrupted()
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: 8))
        try handle.close()
        await h.model.start()
        let text = try #require(h.model.libraryCheckSummary?.recoveredLayout)
        #expect(text.hasPrefix("These files were being mended when VoxCarrel stopped") && text.contains(file.lastPathComponent))
        #expect(h.model.canImport)
    }

    @Test func aMendThatCannotBePutBackIsSaidAndCanBeTriedAgainOrGivenUp() async throws {
        let (h, file, before) = try interrupted()
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
        try set(0o444)
        await h.model.start()
        #expect(h.model.layoutChangeIsUnresolved && h.model.mendRecoveryIsUnresolved && !h.model.canImport)
        let problem = try #require(h.model.libraryCheckSummary?.layoutProblem)
        #expect(problem.section.heading == "Mending audio files was interrupted")
        #expect(problem.section.detail.hasSuffix(
            " Nothing was deleted. Importing, saving and other changes are off until this is resolved."))
        #expect(problem.section.lines.count == 1)
        h.model.requestStopLayoutRecovery()
        #expect(h.model.prompt == .stopMendRecovery && h.model.prompt?.stopLayoutRecoveryTitle == "Stop Trying")
        h.model.prompt = nil

        try set(0o644)
        await h.model.retryLibraryCheck()
        #expect(try Data(contentsOf: file) == before)
        #expect(!h.model.layoutChangeIsUnresolved && !h.model.mendRecoveryIsUnresolved && h.model.canImport)
    }

    @Test func givingUpUnlocksTheLibraryAndLeavesTheFileMended() async throws {
        let (h, file, before) = try interrupted()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        await h.model.start()
        h.model.requestStopLayoutRecovery()
        await h.model.confirmStopLayoutRecovery()
        #expect(h.model.alert == nil && !h.model.layoutChangeIsUnresolved && h.model.canImport)
        #expect(try Data(contentsOf: file) != before)
    }

    /// A book of two parts, whose order was stopped dead once each had the other's name.
    private func interruptedOrder() throws -> (h: Harness, files: [URL], before: [Data]) {
        let h = try Harness(root: try makeTempDir())
        let inbox = try makeTempDir()
        let parts = try (1...2).map { number -> URL in
            let url = inbox.appendingPathComponent("\(number).m4a")
            try MediaFixtures.makeAAC(at: url, seconds: Double(number))
            return url
        }
        let store = try LibraryStore(libraryRoot: h.root)
        let service = LibraryService(store: store)
        let files = parts.map { CandidateFile(url: $0, role: .audio) }
        let candidate = CandidateBook(files: files, metadata: BookMetadata(title: "Parts", authors: ["An Author"]))
        _ = try service.importItems([ImportItem(candidate: candidate)], options: ImportOptions())
        let id = try #require(try store.books().first?.id)
        let rows = try store.files(bookId: id)
        let urls = rows.map { store.url(for: $0) }, before = try urls.map { try Data(contentsOf: $0) }
        var edit = BookEdit(book: try #require(try store.book(id: id)))
        edit.audioOrder = rows.compactMap(\.id).reversed()
        service.partsOrderCheckpoint = { if $0 == .written { throw Stopped() } }
        #expect(throws: Stopped.self) { try service.save([edit]) }
        #expect(try urls.map { try Data(contentsOf: $0) } != before)
        return (h, urls, before)
    }

    @Test func AM69l_anOrderOfPartsThatWasInterruptedIsTakenBackAndTold() async throws {
        let (h, files, _) = try interruptedOrder()
        await h.model.start()
        let summary = try #require(h.model.libraryCheckSummary)
        #expect(summary.recoveredLayout == "Putting the parts of \"Parts\" in order was interrupted. "
            + "Its files are as they were before, and the order was not changed.")
        #expect(summary.intro == "VoxCarrel looked over the library folder as it opened.")
        #expect(summary.layoutProblem == nil && !h.model.layoutChangeIsUnresolved && h.model.canImport)
        #expect(ContentPrint.of(files[0]) != ContentPrint.of(files[1]))
    }

    @Test func AM69m_oneThatCannotBeTakenBackNamesTheBookAndCanBeGivenUp() async throws {
        let (h, files, _) = try interruptedOrder()
        try FileManager.default.removeItem(at: files[0])
        try MediaFixtures.makeAAC(at: files[0], seconds: 4)
        let held = try files.map { try Data(contentsOf: $0) }
        await h.model.start()
        #expect(h.model.layoutChangeIsUnresolved && !h.model.canImport)
        let problem = try #require(h.model.libraryCheckSummary?.layoutProblem)
        #expect(problem.section.heading == "Putting parts in order was interrupted" && problem.stopTitle == "Stop Trying…")
        #expect(problem.section.detail.contains("\"Parts\"") && problem.section.detail.contains("Stop Trying. Nothing was deleted."))
        #expect(problem.section.lines.map(\.url) == files)
        let report = DiagnosticsText.check(h.model.libraryCheck, includingTitles: false)
        #expect(report.contains("An order of parts could not be put right: yes"))

        h.model.requestStopLayoutRecovery()
        #expect(h.model.prompt?.message.hasPrefix("VoxCarrel will stop trying to put the parts back") == true)
        #expect(h.model.prompt?.stopLayoutRecoveryTitle == "Stop Trying")
        await h.model.confirmStopLayoutRecovery()
        #expect(h.model.alert == nil && !h.model.layoutChangeIsUnresolved && h.model.canImport)
        #expect(try files.map { try Data(contentsOf: $0) } == held)
    }

    @Test func AM69n_whatIsRefusedMeanwhileSaysWhy() {
        #expect(UserMessage.text(for: LibraryError.partsOrderInterrupted)
            == "Putting the parts of a book in order was interrupted and has not been put right yet, so nothing else can be "
            + "changed for now. Close the library and open it again: VoxCarrel will try once more to put every file back.")
    }

    private func summary(_ change: (inout ReconcileReport) -> Void) throws -> LibraryCheckSummary {
        let h = try Harness(root: try makeTempDir())
        var report = ReconcileReport()
        change(&report)
        h.model.libraryCheck = report
        return try #require(h.model.libraryCheckSummary)
    }

    @Test func filesPutBackBesideOneThatWasNotAreTheOthers() throws {
        let others = "Mending audio files was interrupted. The other files have been put back as they were."
        let blocked = try summary {
            $0.recoveredMend = true
            $0.mendProblem = "It could not be put back"
        }
        #expect(blocked.recoveredLayout == others && blocked.layoutProblem != nil)
        let left = try summary {
            $0.recoveredMend = true
            $0.mendFilesLeft = [URL(fileURLWithPath: "/a/b.m4b")]
        }
        #expect(left.recoveredLayout?.hasPrefix(others + " These files") == true)
    }

    @Test func aWorkingCopyOfAMendIsNotAHalfMovedFile() throws {
        let copies = ["1", "2"].map { URL(fileURLWithPath: "/a/.bookmend-\($0).m4b") }
        let one = try summary { $0.mendCopies = [copies[0]] }
        #expect(one.stranded == nil)
        let section = try #require(one.mendCopies)
        #expect(section.heading == "1 hidden copy was left by a mend")
        #expect(!section.detail.contains("move was") && section.detail.contains("you can delete it."))
        // A network drive has no Trash.
        #expect(!section.detail.contains("Trash"))
        #expect(section.detail.contains("give it that file's name") && section.lines.first?.url == copies[0])
        #expect(try summary { $0.mendCopies = copies }.mendCopies?.heading == "2 hidden copies were left by mends")
    }

    /// One beside a book whose files are all there is not called the only copy.
    @Test func AM53e_aCopyThatIsNotNeededIsSaidToBeSo() throws {
        let copies = ["1.m4b", "1.m4b.sb-6f1c2a3b-Ab12Cd"].map { URL(fileURLWithPath: "/a/.bookmend-\($0)") }
        let one = try summary { $0.mendCopiesNotNeeded = [copies[0]] }
        #expect(one.mendCopies == nil && one.stranded == nil)
        let section = try #require(one.spareCopies)
        #expect(section.heading == "1 hidden copy is not needed" && section.lines.map(\.url) == [copies[0]])
        #expect(section.detail.contains("at its name") && section.detail.contains("you can delete it"))
        #expect(!section.detail.contains("may be all there is") && !section.detail.contains("Trash"))
        let two = try #require(try summary { $0.mendCopiesNotNeeded = copies }.spareCopies)
        #expect(two.heading == "2 hidden copies are not needed" && two.detail.contains("you can delete them"))
        #expect(two.lines.count == 2)
    }

    @Test func AM54d_anOriginalLeftBesideAReencodedFileIsToldOf() throws {
        let files = ["1", "2"].map { URL(fileURLWithPath: "/a/\($0).before-bookmend.m4b") }
        let one = try summary { $0.reencodeOriginals = [files[0]] }
        #expect(one.untracked == nil && one.mendCopies == nil)
        let section = try #require(one.reencodeOriginals)
        #expect(section.heading == "1 file from before a re-encode is still in the library folder")
        #expect(section.detail.contains("you can delete this one") && !section.detail.contains("to the Trash.") && section.detail.contains("not part of any book"))
        // One left because the book's own file was changed is told of truly too.
        #expect(section.detail.contains("the book's own file was changed meanwhile") && section.detail.contains("\"changed\""))
        #expect(section.lines.first?.url == files[0])
        #expect(try summary { $0.reencodeOriginals = files }.reencodeOriginals?.heading
            == "2 files from before a re-encode are still in the library folder")
        #expect(MendText.reencodeQuestion == "Re-encode the parts that differ? This loses a little quality and cannot be undone. "
            + "The files as they are now go to the Trash, or stay beside the new ones where the drive has none, "
            + "so you can put one back if you prefer its sound.")
        #expect(MendText.reencodeButton == "Re-encode" && MendText.reencodeCancel == "Cancel")
    }

    /// An original can stay for good: the library is read again only when the check recorded
    /// the re-encode it is of.
    @Test func AM67g_theLibraryIsReadAgainOnlyWhenAReencodeWasRecorded() async throws {
        let root = try makeTempDir(), folder = root.appendingPathComponent("Ann Author/Mixed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("1.m4a"), kept = folder.appendingPathComponent("1.before-bookmend.m4a")
        try MediaFixtures.makeAAC(at: kept, seconds: 2, sampleRate: 22_050)
        try MediaFixtures.makeAAC(at: file, seconds: 2)
        var row = BookFile(path: "Ann Author/Mixed/1.m4a", format: .m4a, role: .audio, position: 0)
        row.contentPrint = ContentPrint.of(kept)
        let store = try LibraryStore(libraryRoot: root)
        try store.insert(Book(metadata: BookMetadata(title: "Mixed", authors: ["Ann Author"])), files: [row])
        let h = try Harness(root: root)
        let worker = try LibraryWorker(libraryRoot: root)
        h.model.worker = worker
        // Stands until the library is read again.
        func readsAgain() async -> Bool {
            h.model.heldEditCount = 99
            await h.model.runLibraryCheck(with: worker)
            return h.model.heldEditCount != 99
        }
        #expect(await readsAgain())
        #expect(h.model.libraryCheck?.reencodesRecorded == 1)
        #expect(await !readsAgain())
        #expect(h.model.libraryCheck == nil)
    }

    /// On a drive with no Trash every original stays: its owner knows after one telling.
    @Test func AM70_aKeptOriginalIsToldOfOnceAndFoundWhenAskedFor() async throws {
        let root = try makeTempDir(), folder = root.appendingPathComponent("Ann Author/Mixed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func keep(_ name: String) throws { try MediaFixtures.makeAAC(at: folder.appendingPathComponent(name), seconds: 1) }
        try keep("1.before-bookmend.m4a")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".voxcarrel"), withIntermediateDirectories: true)
        let h = try Harness(root: root)
        /// What is told as the library opens, or when the check is asked for.
        func told(asked: Bool = false) async throws -> [String]? {
            let worker = try LibraryWorker(libraryRoot: root)
            h.model.worker = worker
            await h.model.runLibraryCheck(with: worker, asked: asked)
            return h.model.libraryCheckSummary?.reencodeOriginals?.lines.map { ($0.text as NSString).lastPathComponent }
        }
        #expect(try await told() == ["1.before-bookmend.m4a"])
        #expect(h.model.libraryCheckSummary?.reencodeOriginals?.detail.contains(AppModel.checkNowTitle) == true)
        #expect(try await told() == nil && h.model.libraryCheck == nil)
        // Only the new one.
        try keep("2.before-bookmend.m4a")
        #expect(try await told() == ["2.before-bookmend.m4a"])
        #expect(try await told() == nil)
        #expect(try await told(asked: true) == ["1.before-bookmend.m4a", "2.before-bookmend.m4a"])
        // A check that stops at something to be put right looks for none, and forgets none.
        let record = root.appendingPathComponent(".voxcarrel/parts-order.json")
        try Data("{".utf8).write(to: record)
        #expect(try await told() == nil && h.model.layoutChangeIsUnresolved)
        try FileManager.default.removeItem(at: record)
        #expect(try await told() == nil)
        // One that went and came again is another.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("1.before-bookmend.m4a"))
        #expect(try await told() == nil)
        try keep("1.before-bookmend.m4a")
        #expect(try await told() == ["1.before-bookmend.m4a"])
    }

    @Test func copiesMovedToTheTrashAreSaidToBeThere() throws {
        let one = try summary {
            $0.recoveredMend = true
            $0.mendCopiesTrashed = 1
        }
        #expect(one.recoveredLayout == "Mending audio files was interrupted. The files have been put back as they were. "
            + "1 hidden copy left by the mend was moved to the Trash.")
        let only = try summary { $0.mendCopiesTrashed = 2 }
        #expect(only.recoveredLayout == "Mending audio files was interrupted. "
            + "2 hidden copies left by the mend were moved to the Trash.")
        #expect(only.intro == "VoxCarrel looked over the library folder as it opened.")
        // Deleted where there is no Trash: not said to be in it.
        let deleted = try summary {
            $0.recoveredMend = true
            $0.removedWorkingCopies = 1
        }
        #expect(deleted.recoveredLayout?.contains("Trash") == false)
    }

    @Test func aNoteOfAFileThatWasSavedIsNotAFailure() {
        func text(_ problems: [FileProblem]) -> ResultSummary {
            UserMessage.summary(
                of: [.saved(bookId: 1, refiled: false, appOnlyFields: [], fileProblems: problems)], titles: [1: "Dune"])
        }
        let note = FileProblem(file: "a.m4b", reason: MendReason.mendNotUndoable, isNote: true)
        #expect(text([note]).headline == "1 book saved" && text([note]).problems.count == 1 && !text([note]).isClean)
        let both = text([note, FileProblem(file: "b.m4b", reason: "locked")])
        #expect(both.headline == "1 book saved, 1 file could not be updated" && both.problems.count == 2)
    }

    @Test func theNewRefusalsAreSaidInPlainWords() {
        #expect(UserMessage.text(for: LibraryError.mendInterrupted)
            == "Mending audio files was interrupted and has not been put right yet, so nothing else can be changed "
            + "for now. Close the library and open it again: VoxCarrel will try once more to put every file back.")
        #expect(UserMessage.text(for: LibraryError.undoUnfinished("the file \"a.m4b\" is locked"))
            == "Undo put some of the files back, but not all of them yet. The file \"a.m4b\" is locked. "
            + "Once that is sorted out, you can try Undo again.")
    }
}
