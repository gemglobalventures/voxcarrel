import BookMend
import CTagBridge
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Listening through a book's audio for damage, and what is kept of it.
@Suite struct ListenThroughBookTests {
    typealias F = LibraryFixture
    typealias M = MediaFixtures

    /// Overwrites packets of an M4B with bytes that are no sound.
    static func damage(_ url: URL, packets: [Int]) throws {
        let table = try MP4Audio(url).packets
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        for index in packets {
            try handle.seek(toOffset: UInt64(table.offsets[index]))
            try handle.write(contentsOf: Data(repeating: 0xFF, count: table.sizes[index]))
        }
    }

    /// The middle three packets of a file.
    static func middle(_ url: URL) throws -> [Int] {
        let middle = try MP4Audio(url).packets.sizes.count / 2
        return [middle, middle + 1, middle + 2]
    }

    /// A book of one M4B, with damage in the middle.
    func damagedBook(_ f: F, _ title: String = "Damaged") throws -> Int64 {
        let file = try f.makeM4B("\(title).m4b", tags: F.meta("x", "y"), seconds: 6)
        let id = try f.importNew([file], F.meta(title, "Ann Author"))
        let url = f.store.url(for: try row(f, id))
        try Self.damage(url, packets: try Self.middle(url))
        return id
    }

    func row(_ f: F, _ id: Int64) throws -> BookFile {
        try #require(try f.store.files(bookId: id).first)
    }

    func listen(_ f: F, _ id: Int64) throws -> FileListen? {
        try row(f, id).checked?.listen
    }

    func result(_ f: F, _ id: Int64) throws -> ListenResult? {
        let file = try row(f, id)
        return file.checked?.listen?.result(for: f.store.url(for: file))
    }

    func faults(_ f: F, _ id: Int64) throws -> [FileFault] {
        try f.service.fileFindings(ofBook: id).flatMap(\.findings).map(\.fault)
    }

    func retitle(_ f: F, _ id: Int64, _ title: String) throws {
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = title
        let outcome = try #require(try f.service.save([edit]).first)
        guard case .saved = outcome else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Counts the files listened to.
    func counting(_ f: F) -> () -> Int {
        final class Count { var made = 0 }
        let count = Count()
        let real = f.service.listening.listen
        f.service.listening.listen = { count.made += 1; return try real($0, $1, $2, $3) }
        return { count.made }
    }

    /// A book whose files are in the library as they are, so that no import numbers them.
    func shelve(_ f: F, _ title: String, _ paths: [String]) throws -> Int64 {
        let files = paths.enumerated().map { index, path in
            BookFile(path: path, format: FileFormat(url: URL(fileURLWithPath: path))!, role: .audio, position: index)
        }
        let book = VoxCarrelCore.Book(metadata: F.meta(title, "Ann Author"))
        return try #require(try f.store.insert([(book, files)]).first?.id)
    }

    func parts(_ f: F, _ count: Int) throws -> (id: Int64, urls: [URL]) {
        let paths = (1...count).map { "Ann Author/Parts/\($0).m4a" }
        try FileManager.default.createDirectory(at: f.lib("Ann Author/Parts"), withIntermediateDirectories: true)
        for path in paths { try M.makeAAC(at: f.lib(path), seconds: 2) }
        return (try shelve(f, "Parts", paths), paths.map(f.lib))
    }

    func mp3Parts(_ f: F, tracks: [String]) throws -> Int64 {
        let paths = tracks.indices.map { "Ann Author/MP3/\($0 + 1).mp3" }
        try FileManager.default.createDirectory(at: f.lib("Ann Author/MP3"), withIntermediateDirectories: true)
        for (index, path) in paths.enumerated() {
            try M.makeSilentMP3(seconds: Double(index + 1)).write(to: f.lib(path))
            let changes = CTBChanges()
            changes.setItems = ["TRCK": [tracks[index]]]
            try CTBTagFile.writeMP3(atPath: f.lib(path).path, changes: changes)
        }
        return try shelve(f, "MP3", paths)
    }

    // MARK: One file

    @Test func AM15_damagedSoundIsFoundAndStored() throws {
        let f = try F()
        let id = try damagedBook(f)
        var steps: [Double] = []
        let report = try f.service.listenThrough(bookId: id, progress: { steps.append($0) })
        let file = try row(f, id)
        #expect(report.files == 1 && report.damaged == [file.id] && report.notListened.isEmpty && !report.stopped)
        #expect(steps.last == 1 && steps == steps.sorted())
        let kept = try #require(file.checked?.listen)
        #expect(kept.findings.map(\.fault) == [.soundDamaged])
        #expect(kept.findings.first?.spans?.count == 1 && kept.findings.first?.worthReplacing == false)
        #expect(kept.silenceRefused == nil)
        #expect(try faults(f, id) == [.soundDamaged])
        #expect(try f.service.tidyFindings()[.audioDamaged] == [id])

        let url = f.store.url(for: file)
        let store = try LibraryStore(libraryRoot: f.root)
        let again = try #require(try store.files(bookId: id).first?.checked?.listen)
        let engine = try ListenThrough.findings(for: url)
        #expect(!engine.damagedPackets.isEmpty)
        #expect(again.result(for: url) == engine)
    }

    @Test func AM15b_twoPlacesComeBackAsTheEngineGaveThem() throws {
        let f = try F()
        let id = try damagedBook(f)
        let url = f.store.url(for: try row(f, id))
        try Self.damage(url, packets: [30, 35, 60])
        try f.service.listenThrough(bookId: id)
        let engine = try ListenThrough.findings(for: url)
        #expect(engine.findings.first?.spans.count ?? 0 > 1)
        #expect(try result(f, id) == engine)
    }

    @Test func AM15c_whatIsKeptIsCapped() throws {
        func kept(every step: Int, count: Int) -> FileListen {
            let spans = (0..<count).map {
                BookMend.Span(start: Double($0 * step), end: Double($0 * step) + 0.01, packets: ($0 * step)..<($0 * step + 1))
            }
            let result = ListenResult(
                findings: [Finding(fault: .soundDamaged, detail: nil, spans: spans)], completed: true, listened: true,
                damagedPackets: spans.map(\.packets.lowerBound))
            return FileListen(result, stamp: QuickFileStamp(size: 1, modified: 2), silenceRefused: nil)
        }
        let most = kept(every: 20, count: 1000)
        #expect(most.findings.first?.spans?.count == FileListen.mostSpans && most.findings.first?.worthReplacing == true)
        #expect(most.damagedPackets?.count == 1000)
        #expect(kept(every: 20, count: 1001).damagedPackets == nil)
        // One long stretch is one range.
        #expect(kept(every: 1, count: 5000).damagedPackets == [0..<5000])
        let row = try JSONEncoder().encode(FileChecked(size: 1, modified: 2, findings: [], listen: most))
        #expect(row.count < 40_000)
    }

    @Test func AM15d_whyTheDamageCannotBeSilencedIsKept() throws {
        let f = try F()
        let id = try damagedBook(f)
        f.service.listening.silenceRefused = { _, _ in "HE-AAC is not mended yet" }
        try f.service.listenThrough(bookId: id)
        #expect(try listen(f, id)?.silenceRefused == "HE-AAC is not mended yet")
        // Nothing is left beside the book.
        let folder = f.store.url(for: try row(f, id)).deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.contains("bookmend") })
    }

    @Test func AM16_aStoppedListenRecordsNothing() throws {
        let f = try F()
        let id = try damagedBook(f)
        var heard = 0.0
        let report = try f.service.listenThrough(bookId: id, progress: { heard = $0 }, isCancelled: { heard > 0.8 })
        #expect(heard > 0.8 && heard < 1)
        #expect(report.stopped && report.files == 0 && report.damaged.isEmpty && report.notListened.isEmpty)
        #expect(try row(f, id).checked == nil)
    }

    @Test func AM16b_aStopKeepsTheFilesFinishedBeforeIt() throws {
        let f = try F()
        let (id, _) = try parts(f, 3)
        var heard = 0.0
        let report = try f.service.listenThrough(bookId: id, progress: { heard = $0 }, isCancelled: { heard > 0.5 })
        #expect(report.stopped && report.files == 1)
        #expect(try f.store.files(bookId: id).map { $0.checked?.listen != nil } == [true, false, false])
    }

    @Test func AM17_aListenedFileIsNotListenedToAgainUntilItChanges() throws {
        let f = try F()
        let id = try damagedBook(f)
        let count = counting(f)
        try f.service.listenThrough(bookId: id)
        let second = try f.service.listenThrough(bookId: id)
        #expect(count() == 1 && second.files == 0 && second.damaged.count == 1)

        let url = f.store.url(for: try row(f, id))
        try FileManager.default.removeItem(at: url)
        try M.makeAAC(at: url, seconds: 3)
        let third = try f.service.listenThrough(bookId: id)
        #expect(count() == 2 && third.files == 1 && third.damaged.isEmpty)
        #expect(try listen(f, id)?.findings == [])
        #expect(try result(f, id)?.listened == true)
    }

    @Test func AM48_checkFilesKeepsTheListen() throws {
        let f = try F()
        let id = try damagedBook(f)
        try f.service.listenThrough(bookId: id)
        // A listen is not a check: the file is still to be read.
        #expect(try f.service.checkFiles().read == 1)
        let kept = try #require(try listen(f, id))
        #expect(try f.service.checkFiles(again: true).booksWithFaults == [id])
        #expect(try listen(f, id) == kept)

        let url = f.store.url(for: try row(f, id))
        try FileManager.default.removeItem(at: url)
        try M.makeAAC(at: url, seconds: 3)
        #expect(try result(f, id) == nil)
        try f.service.checkFiles()
        #expect(try row(f, id).checked != nil && listen(f, id) == nil)
    }

    // MARK: Edits

    @Test func AM60_anEditKeepsTheListen() throws {
        let f = try F()
        let id = try damagedBook(f)
        try f.service.checkFiles()
        try f.service.listenThrough(bookId: id)
        let before = try #require(try row(f, id).checked)
        #expect(try result(f, id) != nil)

        try retitle(f, id, "Another Title")
        #expect(try faults(f, id).contains(.soundDamaged))
        let first = try #require(try result(f, id))
        #expect(try first == ListenThrough.findings(for: f.store.url(for: row(f, id))))
        // The quick check's own stamp is left: the file is read again.
        let edited = try #require(try row(f, id).checked)
        #expect(edited.size == before.size && edited.modified == before.modified)

        _ = try f.service.undoLast()
        #expect(try f.store.book(id: id)?.title == "Damaged")
        #expect(try faults(f, id).contains(.soundDamaged))
        #expect(try result(f, id) == first)

        // Changed outside VoxCarrel: the listen is never given the new file's stamp.
        let url = f.store.url(for: try row(f, id))
        try FileManager.default.removeItem(at: url)
        try M.makeAAC(at: url, seconds: 3)
        try retitle(f, id, "A Third Title")
        #expect(try result(f, id) == nil)
        _ = try f.service.undoLast()
        #expect(try result(f, id) == nil)
    }

    @Test func AM60b_aListenMadeAfterAnEditOutlivesItsUndo() throws {
        let f = try F()
        let id = try damagedBook(f)
        try retitle(f, id, "Another Title")
        try f.service.listenThrough(bookId: id)
        _ = try f.service.undoLast()
        #expect(try result(f, id) != nil)
        // A file changed since it was listened to has nothing carried to it.
        try retitle(f, id, "A Third Title")
        let url = f.store.url(for: try row(f, id))
        try Self.damage(url, packets: [20])
        _ = try f.service.undoLast()
        #expect(try result(f, id) == nil)
    }

    @Test func AM60c_undoingAMergeGivesEachFileItsOwnListen() throws {
        let f = try F()
        let audio = try damagedBook(f, "Dune")
        let ebook = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune Text", "Ann Author"))
        _ = try f.service.mergeBooks([ebook, audio], keep: ebook, roles: [:])
        try f.service.listenThrough(bookId: ebook)
        _ = try f.service.undoLast()
        #expect(try result(f, audio)?.damagedPackets.isEmpty == false)
        #expect(try row(f, ebook).checked?.listen == nil)
    }

    @Test func AM60d_undoingALargeBatchResolvesNoPathAgainForListens() throws {
        let f = try F()
        let book = VoxCarrelCore.Book(metadata: F.meta("B", "A"))
        var snapshots: [BookSnapshot] = []
        for number in 0..<1000 {
            var current = BookFile(path: "A/B\(number)/B.m4b", format: .m4b, role: .audio, position: 0)
            current.checked = FileChecked(
                size: 1, modified: 2, findings: [], listen: FileListen(size: 1, modified: 2, findings: [], damagedPackets: []))
            let id = try #require(try f.store.insert(book, files: [current]).id)
            let before = BookFile(path: "Old/B\(number)/B.m4b", format: .m4b, role: .audio, position: 0)
            snapshots.append(BookSnapshot(bookId: id, bookBefore: book, filesBefore: [before], fileStates: [], storedCoverBefore: nil))
        }
        let moves = (0..<10_000).map { index in
            MoveRecord(from: f.root.path + "/Old/B\(index % 1000)/m\(index).m4b", to: f.root.path + "/A/B\(index % 1000)/m\(index).m4b", wasCopy: false)
        }
        let paths = UndoPaths(moves)
        _ = try f.service.knownToKeep(books: snapshots, merge: nil, paths: paths)
        #expect(paths.resolved > 0 && paths.resolved <= moves.count + 3 * 1000)
    }

    @Test func AM60e_aSaveWhileAListenRunsDoesNotLoseOrMisplaceIt() throws {
        let f = try F()
        let id = try damagedBook(f)
        // The rows are written again with the files as they are.
        var saved = false
        func saveOnce(_ work: () throws -> Void) rethrows { if !saved { saved = true; try work() } }
        let first = try row(f, id).id
        var report = try f.service.listenThrough(bookId: id, progress: { _ in
            try? saveOnce { try f.store.replaceFiles(bookId: id, files: f.store.files(bookId: id)) }
        })
        let now = try row(f, id)
        #expect(now.id != first && report.damaged == [now.id] && report.files == 1)
        #expect(try result(f, id) != nil)

        // The save writes into the file: what was heard is not known to be what is there.
        let other = try damagedBook(f, "Other")
        saved = false
        report = try f.service.listenThrough(bookId: other, progress: { _ in
            try? saveOnce { try retitle(f, other, "Renamed") }
        })
        #expect(saved && report.files == 0 && report.damaged.isEmpty && report.notListened.count == 1)
        #expect(try listen(f, other) == nil)
    }

    // MARK: Several files

    @Test func AM49_aFileThatCannotBeReadDoesNotStopTheOthers() throws {
        let f = try F()
        let (id, urls) = try parts(f, 4)
        try Data(repeating: 0x41, count: 4000).write(to: urls[2])
        let real = f.service.listening.listen
        f.service.listening.listen = { url, pace, progress, isCancelled in
            if url.lastPathComponent == "1.m4a" {
                progress(0.5)
                throw POSIXError(.EIO)
            }
            return try real(url, pace, progress, isCancelled)
        }
        try FileManager.default.removeItem(at: urls[1])
        let report = try f.service.listenThrough(bookId: id)
        let files = try f.store.files(bookId: id)
        #expect(report.files == 1 && !report.stopped && report.damaged.isEmpty)
        #expect(report.notListened.map(\.fileId) == [files[0].id, files[1].id, files[2].id])
        #expect(report.notListened.map(\.reason) == [ListenText.away, ListenText.away, ListenText.notSound])
        #expect(files.map { $0.checked != nil } == [false, false, false, true])
        // The drive is back: only what was not listened to is.
        f.service.listening.listen = real
        #expect(try f.service.listenThrough(bookId: id).files == 1)
    }

    @Test func AM49b_soundTheEngineDoesNotHandleIsSaidAndNotRecorded() throws {
        let f = try F()
        let (id, _) = try parts(f, 1)
        f.service.listening.listen = { _, _, _, _ in
            ListenResult(
                findings: [Finding(fault: .notHandled, detail: "x", spans: [])], completed: true, listened: false, damagedPackets: [])
        }
        let report = try f.service.listenThrough(bookId: id)
        #expect(report.files == 0 && report.notListened.map(\.reason) == [ListenText.notHandled])
        #expect(try row(f, id).checked == nil)
    }

    @Test func AM62_aListenFindsTheMissingPartOfAnMP3Book() throws {
        let f = try F()
        let id = try mp3Parts(f, tracks: ["1", "2", "4"])
        let count = counting(f)
        var compared = 0
        let real = f.service.readParts
        f.service.readParts = { compared += 1; return try real($0, $1) }
        let report = try f.service.listenThrough(bookId: id)
        #expect(report.files == 3 && report.notListened.isEmpty)
        #expect(try faults(f, id) == [.partMissing])
        try f.service.listenThrough(bookId: id)
        #expect(count() == 3 && compared == 1)
        // Check Files keeps what the listen found.
        #expect(try f.service.checkFiles().booksWithFaults == [id])
        #expect(try faults(f, id) == [.partMissing])
        try f.service.listenThrough(bookId: id)
        #expect(count() == 3 && compared == 1)
    }

    @Test func AM62b_thePartsAreNotComparedWhileOneCouldNotBeHeard() throws {
        let f = try F()
        let id = try mp3Parts(f, tracks: ["1", "2", "4"])
        let real = f.service.listening.listen
        f.service.listening.listen = { url, pace, progress, isCancelled in
            if url.lastPathComponent == "2.mp3" { throw POSIXError(.EIO) }
            return try real(url, pace, progress, isCancelled)
        }
        #expect(try f.service.listenThrough(bookId: id).notListened.count == 1)
        #expect(try faults(f, id).isEmpty)
        // A part that cannot be read for the comparing: said, and tried again next time.
        f.service.listening.listen = real
        let parts = f.service.readParts
        f.service.readParts = { _, _ in throw POSIXError(.EIO) }
        #expect(try f.service.listenThrough(bookId: id).notListened.map(\.reason) == [ListenText.partsAway])
        f.service.readParts = parts
        try f.service.listenThrough(bookId: id)
        #expect(try faults(f, id) == [.partMissing])
    }

    // MARK: What lists read

    @Test func AM48b_aListOfFilesDoesNotTakeListensApart() throws {
        // A listen no list can read: it is only text until it is asked for.
        let json = #"{"size":1,"modified":2,"findings":[{"fault":"cutShort"}],"listen":"not json"}"#
        let checked = try JSONDecoder().decode(FileChecked.self, from: Data(json.utf8))
        #expect(checked.allFindings == [FileFinding(.cutShort)] && checked.listen == nil)
        let whole = FileChecked(
            size: 1, modified: 2, findings: [FileFinding(.indexAtEnd)],
            listen: FileListen(size: 1, modified: 2, findings: [FileFinding(.soundDamaged)], damagedPackets: [3..<5]))
        let back = try JSONDecoder().decode(FileChecked.self, from: JSONEncoder().encode(whole))
        #expect(back == whole && back.allFindings.map(\.fault) == [.indexAtEnd, .soundDamaged])
        #expect(back.listen?.damagedPackets == [3..<5])
    }
}
