import Foundation
import Testing
import ZIPFoundation
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Faults found by reading every file of the source in December 2026.
@Suite struct AuditDecemberTests {
    typealias F = LibraryFixture

    // MARK: A backup restored while the catalogue is kept on this Mac

    private struct OnMac {
        var root: URL
        var libraries: URL
        var backups: URL
        var home: URL
        var backup: URL
    }

    /// A library of one book whose catalogue is on the Mac, a backup of it, and then a second book.
    private func onMac() throws -> OnMac {
        let base = try makeTempDir()
        let root = base.appendingPathComponent("Drive/Books", isDirectory: true)
        let libraries = base.appendingPathComponent("Mac/Libraries", isDirectory: true)
        let backups = base.appendingPathComponent("Backups")
        do {
            let store = try LibraryStore(libraryRoot: root)
            _ = try store.insert(Book(metadata: BookMetadata(title: "Kept", authors: ["A"])), files: [])
        }
        let home = try CatalogueHome.moveToMac(libraryAt: root, libraries: libraries)
        let store = try LibraryStore.opening(root, libraries: libraries)
        let made = try LibraryService(store: store).backUpCatalogue(to: backups, now: Date(timeIntervalSince1970: 1_799_971_200))
        _ = try store.insert(Book(metadata: BookMetadata(title: "Added Later", authors: ["A"])), files: [])
        return OnMac(root: root, libraries: libraries, backups: backups, home: home, backup: made.url)
    }

    @Test func aRestoreGoesWhereTheCatalogueIsKept() throws {
        let m = try onMac()
        try CatalogueBackups.restore(m.backup, toLibraryAt: m.root, backups: m.backups, libraries: m.libraries)
        #expect(!FileManager.default.fileExists(atPath: m.root.appendingPathComponent("VoxCarrel.sqlite").path))
        let store = try LibraryStore.opening(m.root, libraries: m.libraries)
        #expect(store.catalogueHome == m.home)
        #expect(try store.books().map(\.title) == ["Kept"])
        // The catalogue it took the place of was kept first.
        #expect(CatalogueBackups.list(in: m.backups).first { $0.reason == "before restore" }?.bookCount == 2)
    }

    @Test func anotherLibrarysBackupIsRefusedForACatalogueOnTheMac() throws {
        let m = try onMac()
        let other = try F()
        let backup = try other.service.backUpCatalogue(to: try makeTempDir())
        #expect(throws: CatalogueBackupError.anotherLibrary) {
            try CatalogueBackups.restore(backup.url, toLibraryAt: m.root, backups: m.backups, libraries: m.libraries)
        }
        #expect(try LibraryStore.opening(m.root, libraries: m.libraries).books().count == 2)
    }

    /// Keeping the copy of the catalogue "before restore" must not push out the backup being restored.
    @Test func theOldestBackupCanBeRestored() throws {
        let base = try makeTempDir()
        let root = base.appendingPathComponent("Library", isDirectory: true)
        let backups = base.appendingPathComponent("Backups")
        var oldest: URL?
        do {
            let store = try LibraryStore(libraryRoot: root)
            let service = LibraryService(store: store)
            for day in 0..<CatalogueBackups.kept {
                _ = try store.insert(Book(metadata: BookMetadata(title: "Book \(day)", authors: ["A"])), files: [])
                let made = try service.backUpCatalogue(
                    to: backups, now: Date(timeIntervalSince1970: 1_799_971_200 + Double(day) * 86_400), reason: "before merge")
                oldest = oldest ?? made.url
            }
        }
        try CatalogueBackups.restore(
            try #require(oldest), toLibraryAt: root, backups: backups, libraries: base.appendingPathComponent("Mac"),
            now: Date(timeIntervalSince1970: 1_802_000_000))
        #expect(try LibraryStore(libraryRoot: root).books().count == 1)
    }

    /// A library that 1.2.1 restored into the wrong place has a catalogue in both: the one on the Mac is not deleted.
    @Test func movingToTheMacSetsAsideACatalogueAlreadyThere() throws {
        let m = try onMac()
        try FileManager.default.copyItem(at: m.backup, to: m.root.appendingPathComponent("VoxCarrel.sqlite"))
        var told: URL?
        let home = try CatalogueHome.moveToMac(libraryAt: m.root, libraries: m.libraries) { told = $0 }
        #expect(try LibraryStore.opening(m.root, libraries: m.libraries).books().map(\.title) == ["Kept"])
        #expect(CatalogueHome.all(in: m.libraries).map(\.home) == [home])
        let aside = try FileManager.default.contentsOfDirectory(at: m.libraries, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != home.lastPathComponent }
        #expect(aside.count == 1 && aside.first?.lastPathComponent == told?.lastPathComponent)
        #expect(CatalogueBackups.bookCount(of: try #require(aside.first).appendingPathComponent("VoxCarrel.sqlite")) == 2)
    }

    // MARK: The owner's own fields, changed while the drive is away

    @Test func ownFieldsChangedWhileTheDriveIsAwayAreKept() throws {
        let f = try F()
        let id = try #require(try f.store.insert(Book(metadata: BookMetadata(title: "Dune", authors: ["A"])), files: []).id)
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.customValues = ["1": .string("Lent to Ann")]
        #expect(try f.service.saveHeld([edit]).count == 1)
        #expect(try f.store.book(id: id)?.customValues == ["1": .string("Lent to Ann")])
        // Beside another change too.
        edit.rating = 4
        edit.customValues = ["1": .string("Back")]
        _ = try f.service.saveHeld([edit])
        #expect(try f.store.book(id: id)?.customValues == ["1": .string("Back")])
        #expect(try f.store.heldEdits().isEmpty)
    }

    // MARK: A book from Audiobookshelf that cannot be filed

    @Test func aBookThatCannotBeFiledIsNotTakenFromItsTemporaryFolder() throws {
        let f = try F()
        let audio = try f.makeM4B("a.m4b", tags: BookMetadata())
        let book = AudiobookshelfBook(
            id: "abs-9", metadata: BookMetadata(title: "No One's", authors: []), tags: [], files: [], hasCover: false, addedAt: nil)
        let outcome = try f.service.bringInAudiobookshelf(book, files: [audio], cover: nil, existing: nil, progress: nil, bookmarks: [])
        #expect(!outcome.imported && outcome.bookId == nil && outcome.problem == AudiobookshelfText.cannotBeFiled)
        #expect(try f.store.books().isEmpty)
        #expect(FileManager.default.fileExists(atPath: audio.path))
    }

    // MARK: Writes into a file

    /// A write that TagLib does not report as failed, as when the disk fills up: the copy's
    /// sound is not the original's, though its length and chapters still read the same.
    @Test(arguments: ["book.m4b", "book.mp3"]) func aCopyWhoseSoundWasDamagedNeverTakesTheFilesPlace(name: String) throws {
        let f = try F()
        let file = name.hasSuffix("mp3")
            ? try f.makeMP3(name, tags: BookMetadata(title: "Dune", authors: ["A"]), seconds: 4)
            : try f.makeM4B(name, tags: BookMetadata(title: "Dune", authors: ["A"]), seconds: 4)
        let before = try Data(contentsOf: file)
        let spoil: @Sendable (URL) -> Void = { copy in
            guard var data = try? Data(contentsOf: copy) else { return }
            let sound = name.hasSuffix("mp3") ? (try? ContentPrint.readingMP3Sound(copy)) ?? nil : (try? ContentPrint.readingMP4Sound(copy))??.first
            guard let sound else { return }
            let middle = Int(sound.start + sound.length / 2)
            for index in middle..<(middle + 16) { data[index] ^= 0x01 }
            try? data.write(to: copy)
        }
        var changed = BookMetadata(title: "Dune", authors: ["A"])
        // Long enough that the file is moved along to make room.
        changed.summary = String(repeating: "Sand and spice. ", count: 4_000)
        TagWriteSeam.$afterChange.withValue(spoil) {
            #expect(throws: MetadataIOError.self) { try AudioTagIO.write(changed, cover: .keep, part: nil, to: file) }
            #expect(throws: MetadataIOError.self) { try AudioTagIO.setCover(F.jpeg, in: file) }
        }
        #expect(try Data(contentsOf: file) == before)
        // And a sound one still does.
        try AudioTagIO.write(changed, cover: .keep, part: nil, to: file)
        #expect(try AudioTagIO.read(file).metadata.summary == changed.summary?.trimmingCharacters(in: .whitespaces)
            || (try AudioTagIO.read(file).metadata.summary) == changed.summary)
    }

    /// The swap failed and the file is not at its name: the checked copy is all there is.
    @Test func theCopyIsPutInPlaceWhenAFailedSwapLeftNoFile() throws {
        let dir = try makeTempDir()
        let file = try touch(dir.appendingPathComponent("book.epub"), "old")
        try SafeFileUpdate.update(file, change: { try Data("new".utf8).write(to: $0) }, verify: { _ in }) { original, _ in
            try FileManager.default.removeItem(at: original)
            throw Boom()
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["book.epub"])
    }

    @Test func aFailedSwapThatLeftTheFileThrowsAndLeavesNoCopy() throws {
        let dir = try makeTempDir()
        let file = try touch(dir.appendingPathComponent("book.epub"), "old")
        #expect(throws: Boom.self) {
            try SafeFileUpdate.update(file, change: { try Data("new".utf8).write(to: $0) }, verify: { _ in }) { _, _ in throw Boom() }
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["book.epub"])
    }

    /// The launch check: a working copy is only clutter while the file it was made from is there.
    @Test func aWorkingCopyBesideAMissingFileIsKept() throws {
        let f = try F()
        let id = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let file = f.store.url(for: try #require(try f.store.files(bookId: id).first))
        let copy = file.deletingLastPathComponent().appendingPathComponent(".voxcarrel-\(UUID().uuidString).epub")
        try FileManager.default.moveItem(at: file, to: copy)
        let report = try f.service.reconcile()
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(report.removedWorkingCopies == 0 && report.strandedFiles.map(\.lastPathComponent) == [copy.lastPathComponent])
        // With the file back, it is clutter again.
        try FileManager.default.copyItem(at: copy, to: file)
        #expect(try f.service.reconcile().removedWorkingCopies == 1)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    // MARK: Numbers and sizes no one has

    @Test func aComicsNumberWithNothingBeforeOrAfterItsPointIsRead() {
        #expect(ComicName.plain(".") == ".")
        #expect(ComicName.plain("..") == "..")
        #expect(ComicName.plain("") == "")
        #expect(ComicName.plain(".5") == "0.5")
        #expect(ComicName.plain("003") == "3" && ComicName.plain("010.5") == "10.5" && ComicName.plain("0") == "0")
        #expect(ComicName.plain("5.") == "5")
        #expect(ComicName.volumeNumber(".") == "v.")
    }

    @Test(arguments: ["12345678901234567890", "1e30", "99999999999999999999"])
    func aSeriesNumberBeyondReasonStopsNothing(number: String) throws {
        let f = try F()
        for (title, value) in [("One", number), ("Two", "2")] {
            var metadata = BookMetadata(title: title, authors: ["A"])
            metadata.series = "Long"
            metadata.seriesNumber = value
            let book = try f.store.insert(Book(metadata: metadata), files: [])
            #expect(DetailsFile.text(for: book).contains("calibre:series_index"))
        }
        _ = try f.service.tidyReport()
    }

    /// The size of a box that ends the file, near the largest number there is.
    @Test func anM4BWhoseSizesAddUpPastTheLargestNumberHasNoPrint() throws {
        var data = Data([0, 0, 0, 8]) + Data("ftyp".utf8)
        data += Data([0, 0, 0, 1]) + Data("mdat".utf8) + Data(repeating: 0xFF, count: 8) + Data(repeating: 0, count: 32)
        let file = try makeTempDir().appendingPathComponent("made up.m4b")
        try data.write(to: file)
        #expect(ContentPrint.key(of: file) == nil)
    }

    @Test func anEPUBWhoseSizesAddUpPastTheLargestNumberHasNoPrint() {
        #expect(ContentPrint.total(of: [UInt64.max - 4, 10]) == nil)
        #expect(ContentPrint.total(of: [4, 10]) == 14)
    }

    /// TagLib finds a tag that other bytes come before, and writes it where it found it.
    @Test(arguments: [Data(repeating: 0, count: 300), Data([0x20]), Data("RIFF....WAVEdata....".utf8)])
    func anMP3WithBytesBeforeItsTagIsStillWritten(before: Data) throws {
        let f = try F()
        let file = try f.makeMP3("book.mp3", tags: BookMetadata(title: "Dune", authors: ["A"]), seconds: 2)
        try (before + Data(contentsOf: file)).write(to: file)
        var changed = BookMetadata(title: "Dune", authors: ["A"])
        changed.summary = String(repeating: "Sand and spice. ", count: 4_000)
        try AudioTagIO.write(changed, cover: .keep, part: nil, to: file)
        #expect(try AudioTagIO.read(file).metadata.summary?.hasPrefix("Sand and spice.") == true)
    }

    @Test func aRatingBeyondReasonIsHeldToTheScale() {
        #expect(CustomValue(.number(1e30), as: .rating) == .rating(10))
        #expect(CustomValue(.number(-1e30), as: .rating) == .rating(0))
    }

    /// A tag whose size is not written as it should be: TagLib writes the file all the same.
    @Test func anMP3WhoseTagSaysNoTrueSizeIsStillWritten() throws {
        let f = try F()
        let file = f.inbox.appendingPathComponent("book.mp3")
        var tag = MediaFixtures.id3v23Tag(title: "T")
        tag[8] = 0x81
        try (tag + MediaFixtures.makeSilentMP3(seconds: 2)).write(to: file)
        try AudioTagIO.write(BookMetadata(title: "Dune", authors: ["A"]), cover: .keep, part: nil, to: file)
        #expect(try AudioTagIO.read(file).metadata.title == "Dune")
    }
}
