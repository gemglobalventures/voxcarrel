import Foundation
import os
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// A drive that answers each question about a file only once it is let, and counts them.
private final class SlowDrive: @unchecked Sendable {
    private let gate = NSCondition()
    private var isHeld = true
    private var count = 0

    var asked: Int { gate.withLock { count } }
    func letAnswer() { gate.withLock { isHeld = false; gate.broadcast() } }

    @Sendable func ask(_ url: URL) -> Int64? {
        gate.lock()
        count += 1
        // Never for good: a test that fails must still end.
        let limit = Date().addingTimeInterval(30)
        while isHeld, gate.wait(until: limit) {}
        gate.unlock()
        return LibraryWorker.sizeOnDisk(url)
    }
}

/// A library on a network drive (20 Dec): the books are shown without waiting for the
/// drive to be asked about every file, and it is not asked again for every click.
@MainActor
@Suite struct SlowDriveTests {
    private func becomes(_ wanted: () -> Bool) async throws -> Bool {
        for _ in 0..<500 where !wanted() { try await Task.sleep(for: .milliseconds(10)) }
        return wanted()
    }

    @Test func theBooksAreShownBeforeTheDriveHasAnswered() async throws {
        let h = try await Harness.demo(start: false)
        let drive = SlowDrive()
        h.model.askFile = drive.ask
        let opening = Task { await h.model.start() }
        let shown = try await becomes { !h.model.rows.isEmpty && h.model.busyLabel == nil }
        #expect(shown)
        // No size is made up: the status bar says none until it is known.
        #expect(h.model.sidebar.diskBytes == 0)
        drive.letAnswer()
        await opening.value
        await h.model.settle()
        #expect(h.model.sidebar.diskBytes > 0)
    }

    /// One book kept outside the library, and the model with it open.
    private func withOneOutside(_ drive: SlowDrive) async throws -> (Harness, Int64, URL) {
        let h = try await Harness.empty()
        let file = try Harness.inbox().appendingPathComponent("Quiet Rivers.epub")
        await h.model.beginImport([file])
        h.model.updateReview { $0.leavesInPlace = true }
        await h.model.confirmImport()
        await h.model.settle()
        let id = try #require(h.model.rows.first?.id)
        h.model.askFile = drive.ask
        return (h, id, file)
    }

    @Test func lookingThroughTheListsAsksTheDriveNothing() async throws {
        let drive = SlowDrive()
        drive.letAnswer()
        let (h, _, _) = try await withOneOutside(drive)
        await h.model.start()
        await h.model.settle()
        let before = drive.asked
        #expect(before > 0)
        for item in [SidebarItem.ebooks, .allBooks, .unread, .allBooks] {
            h.model.sidebarSelection = item
            await h.model.settle()
        }
        #expect(h.model.rows.count == 1)
        #expect(drive.asked == before)
        // Nor does a change to the library, so soon after the last look.
        await h.model.reloadAll()
        await h.model.reloadAll()
        await h.model.settle()
        #expect(drive.asked == before)
    }

    @Test func aBookOutsideIsMarkedOnceTheDriveHasBeenAsked() async throws {
        let drive = SlowDrive()
        let (h, id, file) = try await withOneOutside(drive)
        try FileManager.default.removeItem(at: file)
        let opening = Task { await h.model.start() }
        let shown = try await becomes { drive.asked > 0 && h.model.rows.first?.id == id && h.model.busyLabel == nil }
        #expect(shown)
        // Nothing is said of it until it is known.
        #expect(h.model.rows.first?.isOutOfReach == false)
        drive.letAnswer()
        await opening.value
        await h.model.settle()
        #expect(h.model.rows.first?.isOutOfReach == true)
    }

    /// A drive that never answers keeps only its own library waiting.
    @Test func aLookThatNeverEndsDoesNotKeepTheNextLibraryWaiting() async throws {
        let h = try await Harness.demo(start: false)
        let drive = SlowDrive()
        h.model.askFile = drive.ask
        let first = Task { await h.model.start() }
        #expect(try await becomes { drive.asked > 0 && h.model.busyLabel == nil })
        await first.value
        h.model.askFile = LibraryWorker.sizeOnDisk
        await h.model.start()
        #expect(try await becomes { h.model.sidebar.diskBytes > 0 })
        drive.letAnswer()
        await h.model.settle()
        #expect(h.model.sidebar.diskBytes > 0)
    }

    /// A drive slow to wake says nothing the first time: it is asked once more, and no
    /// book on it stays marked as away.
    @Test func aDriveSlowToWakeIsAskedOnceMore() async throws {
        let (h, id, _) = try await withOneOutside(SlowDrive())
        let asked = OSAllocatedUnfairLock(initialState: 0)
        h.model.askFile = { url in
            asked.withLock { $0 += 1; return $0 } == 1 ? nil : LibraryWorker.sizeOnDisk(url)
        }
        await h.model.start()
        await h.model.settle()
        #expect(asked.withLock { $0 } == 2)
        #expect(h.model.rows.first?.id == id && h.model.rows.first?.isOutOfReach == false)
        #expect(h.model.sidebar.diskBytes > 0)
    }

    /// A drive that goes while its files are looked for: those found before it went are
    /// looked for again when the look is over, however short a time ago that was.
    @Test func aPlaceThatGoesDuringALookHasItsFilesLookedForAgain() async throws {
        let drive = SlowDrive()
        let (h, id, file) = try await withOneOutside(drive)
        let opening = Task { await h.model.start() }
        #expect(try await becomes { drive.asked == 1 && h.model.busyLabel == nil })
        await opening.value
        await h.model.outsidePlacesChanged()
        drive.letAnswer()
        await h.model.settle()
        #expect(drive.asked == 2)
        // And a book that went is marked by such a look.
        try FileManager.default.removeItem(at: file)
        await h.model.outsidePlacesChanged()
        await h.model.settle()
        #expect(h.model.rows.first?.id == id && h.model.rows.first?.isOutOfReach == true)
    }

    /// An edit files the book's rows anew. Its size, and its mark, are not lost meanwhile.
    @Test func whatIsKnownOfAFileOutlivesANewRowForIt() async throws {
        let root = try makeTempDir()
        let store = try LibraryStore(libraryRoot: root)
        let file = try makeTempDir().appendingPathComponent("A.m4b")
        try Data(count: 2_000).write(to: file)
        let id = try #require(try store.insert(
            Book(metadata: BookMetadata(title: "A", authors: ["B"]), folderPath: nil, needsAttention: false),
            files: [BookFile(path: file.path, format: .m4b, role: .audio, position: 0)]).id)
        let worker = try LibraryWorker(libraryRoot: root)
        let ask = try await worker.filesToLookAt(outsideAgain: true)
        #expect(try await worker.note(ask.map { .init(id: $0.id, path: $0.path, size: 2_000) }).bytes == 2_000)
        var rows = try store.files(bookId: id)
        rows[0].id = nil
        try store.replaceFiles(bookId: id, files: rows)
        #expect(try await worker.sidebar().diskBytes == 2_000)
        // But it is asked about again: the file may have been written anew.
        #expect(try await worker.filesToLookAt(outsideAgain: false).count == 1)
    }

    /// The sizes of the files come from the look behind the list: Statistics does not ask
    /// the drive itself, which held every click back until the last file had answered.
    @Test func statisticsDoesNotWaitForTheDrive() async throws {
        let h = try await Harness.demo(start: false)
        let drive = SlowDrive()
        h.model.askFile = drive.ask
        let opening = Task { await h.model.start() }
        #expect(try await becomes { !h.model.rows.isEmpty && h.model.busyLabel == nil && drive.asked > 0 })
        h.model.sidebarSelection = .statistics
        let reading = Task { await h.model.statistics.reload() }
        #expect(try await becomes { h.model.statistics.library.books > 0 })
        // No size is made up, and only the look itself has asked the drive.
        #expect(h.model.statistics.library.bytes == 0 && drive.asked == 1)
        drive.letAnswer()
        await reading.value
        await opening.value
        await h.model.settle()
        #expect(h.model.statistics.library.bytes > 0 && h.model.statistics.library.bytes == h.model.sidebar.diskBytes)
    }

    /// A file that is not there was asked about after every change, twice, and the whole
    /// list of files read five times for it.
    @Test func aMissingFileDoesNotHaveTheDriveAskedAfterEveryChange() async throws {
        let h = try await Harness.demo()
        await h.model.settle()
        let whole = await WholeLibraryReads.counted {
            await h.model.reloadAll()
            await h.model.settle()
        }
        let store = try h.store()
        let file = try #require(try store.allFiles().first { !$0.path.hasPrefix("/") })
        try FileManager.default.removeItem(at: store.url(for: file))
        let drive = SlowDrive()
        drive.letAnswer()
        h.model.askFile = drive.ask
        h.model.lookAgainAfter = .zero
        await h.model.start()
        await h.model.settle()
        let before = drive.asked
        let missing = await WholeLibraryReads.counted {
            await h.model.reloadAll()
            await h.model.settle()
        }
        #expect(drive.asked == before)
        #expect(missing == whole)
    }

    /// The sizes that come with the second asking reach Statistics too.
    @Test func statisticsHasTheSizesOfADriveSlowToWake() async throws {
        let h = try await Harness.demo(start: false)
        let asked = OSAllocatedUnfairLock(initialState: Set<URL>())
        h.model.askFile = { url in
            asked.withLock { $0.insert(url).inserted } ? nil : LibraryWorker.sizeOnDisk(url)
        }
        h.model.lookAgainAfter = .milliseconds(200)
        let opening = Task { await h.model.start() }
        #expect(try await becomes { !h.model.rows.isEmpty && h.model.busyLabel == nil })
        h.model.sidebarSelection = .statistics
        await opening.value
        await h.model.settle()
        #expect(h.model.sidebar.diskBytes > 0 && h.model.statistics.library.bytes == h.model.sidebar.diskBytes)
    }
}
