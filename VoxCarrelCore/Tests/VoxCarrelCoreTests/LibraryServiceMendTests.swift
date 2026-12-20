import BookMend
import CryptoKit
import CTagBridge
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Mending audio files with BookMend, and taking a mend back.
@Suite struct LibraryServiceMendTests {
    typealias F = LibraryFixture
    typealias M = MediaFixtures
    typealias L = ListenThroughBookTests

    func sha(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    func row(_ f: F, _ id: Int64) throws -> BookFile { try #require(try f.store.files(bookId: id).first) }
    func url(_ f: F, _ id: Int64) throws -> URL { f.store.url(for: try row(f, id)) }
    func fileId(_ f: F, _ id: Int64) throws -> Int64 { try #require(try row(f, id).id) }

    /// A book of one M4B, as it is after `change` was made to its file.
    func book(_ f: F, _ title: String = "Broken", seconds: Double = 6, _ change: (URL) throws -> Void) throws -> Int64 {
        let made = try f.makeM4B("\(title).m4b", tags: F.meta("x", "y"), seconds: seconds)
        let id = try f.importNew([made], F.meta(title, "Ann Author"))
        let file = try url(f, id)
        try change(file)
        // It came in like that.
        if let print = ContentPrint.of(file) { try f.store.setContentPrint(print, forFile: try fileId(f, id)) }
        return id
    }

    func damagedBook(_ f: F, _ title: String = "Broken", seconds: Double = 6) throws -> Int64 {
        try book(f, title, seconds: seconds) { try L.damage($0, packets: try L.middle($0)) }
    }

    /// A damaged book that has been listened to.
    func heardBook(_ f: F, _ title: String = "Broken") throws -> Int64 {
        let id = try damagedBook(f, title)
        #expect(try f.service.listenThrough(bookId: id).damaged.count == 1)
        return id
    }

    /// The same, with the file as another program made it: one VoxCarrel wrote can come out
    /// the same when only its tags are put back, and would not show that it was kept whole.
    func foreignBook(_ f: F, _ title: String = "Broken") throws -> Int64 {
        let id = try book(f, title) {
            try FileManager.default.removeItem(at: $0)
            try M.makeAAC(at: $0, seconds: 6)
            try L.damage($0, packets: try L.middle($0))
        }
        #expect(try f.service.listenThrough(bookId: id).damaged.count == 1)
        return id
    }

    func mend(_ f: F, _ ids: [Int64], _ kinds: Set<AudioMendKind>) throws -> MendReport {
        try f.service.mendAudio(fileIds: try ids.map { try fileId(f, $0) }, kinds: kinds)
    }

    func retitle(_ f: F, _ id: Int64, _ title: String) throws {
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = title
        guard case .saved? = try f.service.save([edit]).first else { throw CocoaError(.fileWriteUnknown) }
    }

    /// The names of all files under the library folder, hidden ones too.
    func names(_ f: F) -> [String] {
        (try? FileManager.default.subpathsOfDirectory(atPath: f.root.path)) ?? []
    }

    /// What is kept to undo operations of these kinds.
    func kept(_ f: F, _ ending: String) -> [String] { f.hiddenTree().filter { $0.hasPrefix("undo/") && $0.hasSuffix(ending) } }

    /// Gives an M4B a broken QuickTime chapter list and a whole Nero one.
    func chapters(_ url: URL) throws { try M.setDisagreeingChapters(url) }

    func overstate(_ url: URL) throws { try M.overstateLength(url) }

    /// The results the engine was asked to mend by.
    final class Asked { var listens: [ListenResult?] = []; var only: [Set<Mend>] = [] }

    func watching(_ f: F, before: @escaping (URL) throws -> Void = { _ in }) -> Asked {
        let asked = Asked()
        let real = f.service.audioMender
        f.service.audioMender = { url, only, listen, undoFile in
            asked.listens.append(listen)
            asked.only.append(only)
            try before(url)
            return try real(url, only, listen, undoFile)
        }
        return asked
    }

    func countingListens(_ f: F) -> () -> Int {
        final class Count { var made = 0 }
        let count = Count()
        let real = f.service.listening.listen
        f.service.listening.listen = { count.made += 1; return try real($0, $1, $2, $3) }
        return { count.made }
    }

    // MARK: Each mend, and its undo

    /// Between the listen and the mend the whole sound is read for its print, which takes a
    /// while on a network drive. A file changed in that time is not mended by the old listen.
    @Test(arguments: [AudioMendKind.silence, .index]) func AM20g_aFileChangedRightBeforeItsMendIsRefused(kind: AudioMendKind) throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), before = try row(f, id), asked = watching(f)
        final class Once { var hash: String? }
        let once = Once()
        let report = try ContentPrint.$willRead.withValue({ _, _ in
            guard once.hash == nil else { return }
            try L.damage(file, packets: [20])
            once.hash = try sha(file)
        }) { try mend(f, [id], [kind]) }
        #expect(report.mended.isEmpty && report.refused.map(\.0) == [before.id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        #expect(asked.only.isEmpty)
        #expect(try sha(file) == #require(once.hash) && row(f, id) == before && kept(f, "").isEmpty)
    }

    @Test func AM20_silenceMendsTheDamageAndUndoPutsItBack() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id)
        let (before, size, print) = (try sha(file), try Data(contentsOf: file).count, try row(f, id).contentPrint)

        let report = try mend(f, [id], [.silence])
        #expect(report.mended.map(\.fileId) == [try fileId(f, id)] && report.mended.first?.kinds == [.silence])
        #expect(report.refused.isEmpty && !report.stopped)
        #expect(try f.service.undoLabel() == "Mend 1 file")
        #expect(try ListenThrough.findings(for: file).findings.isEmpty)
        #expect(try Data(contentsOf: file).count == size && sha(file) != before)
        let mended = try row(f, id)
        #expect(mended.contentPrint == ContentPrint.of(file) && mended.contentPrint != print)
        #expect(mended.earlierPrints == [print])
        // The listen goes with the file, with nothing found.
        let listen = try #require(mended.checked?.listen)
        #expect(listen.describes(fileAt: file) && listen.findings.isEmpty && listen.damagedPackets == [])
        #expect(try f.service.tidyFindings()[.audioDamaged] ?? [] == [])

        let undone = try f.service.undoLastReporting()
        #expect(undone == UndoReport(label: "Mend 1 file"))
        #expect(try sha(file) == before)
        let back = try row(f, id)
        #expect(back.contentPrint == print && back.checked?.listen?.hasDamage == true)
        #expect(back.earlierPrints.contains(try #require(print)))
    }

    @Test func AM20b_anMP3IsMendedAndPutBack() throws {
        let f = try F()
        let id = try f.importNew([try f.makeMP3("a.mp3", tags: F.meta("x", "y"), seconds: 4)], F.meta("Spoken", "Ann Author"))
        let file = try url(f, id)
        let frames = try MP3Audio(file).frames
        let handle = try FileHandle(forUpdating: file)
        for frame in frames[60..<63] {
            try handle.seek(toOffset: UInt64(frame.offset + 4))
            try handle.write(contentsOf: Data(repeating: 0xFF, count: frame.size - 4))
        }
        try handle.close()
        #expect(try f.service.listenThrough(bookId: id).damaged.count == 1)
        let before = try sha(file)
        #expect(try mend(f, [id], [.silence]).mended.count == 1)
        #expect(try ListenThrough.findings(for: file).findings.isEmpty)
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
    }

    @Test func AM21_indexMendsAndUndoRestoresTheBytes() throws {
        let f = try F()
        let id = try book(f) { try M.moveIndexToEnd($0) }
        let file = try url(f, id)
        let (before, print) = (try sha(file), try row(f, id).contentPrint)
        #expect(try MP4Audio(file).indexAtEnd)
        #expect(try mend(f, [id], [.index]).mended.first?.kinds == [.index])
        #expect(try MP4Audio(file).indexAtEnd == false)
        #expect(try row(f, id).contentPrint == print && row(f, id).earlierPrints.isEmpty)
        _ = try f.service.undoLast()
        #expect(try sha(file) == before)
    }

    @Test func AM21b_aListenIsKeptByAMendThatDoesNotTouchTheSound() throws {
        let f = try F()
        let id = try book(f) {
            try M.moveIndexToEnd($0)
            try L.damage($0, packets: try L.middle($0))
        }
        try f.service.listenThrough(bookId: id)
        let file = try url(f, id)
        let heard = try #require(try row(f, id).checked?.listen?.result(for: file))
        #expect(try mend(f, [id], [.index]).mended.count == 1)
        let listen = try #require(try row(f, id).checked?.listen)
        #expect(listen.hasDamage && listen.result(for: file) == heard)
        #expect(try ListenThrough.findings(for: file) == heard)
        // So the sound can be mended after it without listening again, and both taken back.
        let count = countingListens(f)
        #expect(try mend(f, [id], [.silence]).mended.count == 1 && count() == 0)
        #expect(try ListenThrough.findings(for: file).findings.isEmpty)
    }

    @Test func AM21c_aListenOfAnotherFileIsNotGivenToTheMendedOne() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id)
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 5)
        try M.moveIndexToEnd(file)
        #expect(try mend(f, [id], [.index]).mended.count == 1)
        #expect(try row(f, id).checked?.listen?.result(for: file) == nil)
    }

    @Test func AM21d_allMendsOfAFileAreOneOperation() throws {
        let f = try F()
        let id = try book(f) {
            try chapters($0)
            try overstate($0)
            try M.moveIndexToEnd($0)
            try L.damage($0, packets: try L.middle($0))
        }
        try f.service.listenThrough(bookId: id)
        let file = try url(f, id)
        let before = try sha(file)
        #expect(try mend(f, [id], Set(AudioMendKind.allCases)).mended.first?.kinds == AudioMendKind.allCases)
        #expect(try row(f, id).checked?.allFindings == [])
        #expect(try row(f, id).contentPrint == ContentPrint.of(file))
        _ = try f.service.undoLast()
        #expect(try sha(file) == before)
    }

    /// The titles of the list that is written are added to the file as sound is: its print
    /// is another, and the book is not one that changed since it came in.
    @Test func AM21e_aChaptersMendIsNotAChangeSinceTheFileCameIn() throws {
        let f = try F()
        let id = try book(f) { try chapters($0) }
        let file = try url(f, id), before = try sha(file)
        let print = try row(f, id).contentPrint
        #expect(try mend(f, [id], [.chapters]).mended.first?.kinds == [.chapters])
        let mended = try row(f, id)
        #expect(mended.contentPrint == ContentPrint.of(file) && mended.contentPrint != print)
        #expect(mended.earlierPrints == [print] && mended.checked?.findings == [])
        #expect(try f.service.checkFiles(again: true).booksWithFaults.isEmpty)
        _ = try f.service.undoLast()
        #expect(try sha(file) == before && row(f, id).contentPrint == print)
        #expect(try !f.service.checkFiles().booksWithFaults.isEmpty)
        #expect(try f.service.fileFindings(ofBook: id).flatMap(\.findings).allSatisfy { $0.fault != .changed })
    }

    /// A file that was changed before it was mended is still one that changed since it came in.
    @Test(arguments: [false, true]) func AM21f_aMendDoesNotHideAnEarlierChange(known: Bool) throws {
        let f = try F()
        let id = try book(f) { _ in }
        let file = try url(f, id), print = try row(f, id).contentPrint
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 5)
        try M.moveIndexToEnd(file)
        try L.damage(file, packets: try L.middle(file))
        let before = try sha(file)
        if known { try f.service.checkFiles() }
        #expect(try mend(f, [id], [.index]).mended.count == 1)
        #expect(try row(f, id).contentPrint == print)
        for again in [false, true] {
            _ = try f.service.checkFiles(again: again)
            #expect(try f.service.fileFindings(ofBook: id).flatMap(\.findings).contains(FileFinding(.changed)))
        }
        _ = try f.service.undoLast()
        #expect(try sha(file) == before && row(f, id).contentPrint == print)
    }

    @Test func AM22_theUndoRecordIsKeptInTheUndoDataNotBesideTheBook() throws {
        let f = try F()
        let id = try heardBook(f)
        let folder = try url(f, id).deletingLastPathComponent()
        func beside() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("bookmend") }
        }
        _ = try mend(f, [id], [.silence])
        let state = try #require(try f.snapshot().books.first?.audioMends.first)
        #expect(try beside().isEmpty && kept(f, ".bookmend-undo.json") == ["undo/\(try f.snapshot().token)/\(state.undoFile)"])
        _ = try f.service.undoLast()
        #expect(try beside().isEmpty && kept(f, ".bookmend-undo.json").isEmpty)
    }

    @Test func AM65_settingTheLengthCorrectsTheBooksLength() throws {
        let f = try F()
        let id = try book(f) { try overstate($0) }
        let file = try url(f, id)
        var stated = try #require(try f.store.book(id: id))
        stated.durationSeconds = 3606
        try f.store.update(stated)
        let before = try sha(file)
        #expect(try mend(f, [id], [.length]).mended.first?.kinds == [.length])
        #expect(abs(try #require(try f.store.book(id: id)?.durationSeconds) - 6) < 1)
        _ = try f.service.undoLast()
        #expect(try f.store.book(id: id)?.durationSeconds == 3606 && sha(file) == before)
    }

    // MARK: What is refused

    @Test func AM26_silenceWithoutAListenIsRefused() throws {
        let f = try F()
        let id = try damagedBook(f)
        let before = try sha(try url(f, id))
        let asked = watching(f), count = countingListens(f)
        let report = try mend(f, [id], [.silence])
        #expect(report.mended.isEmpty && report.refused.map(\.reason) == ["Listen through it first."])
        #expect(asked.only.isEmpty && count() == 0)
        #expect(try sha(try url(f, id)) == before && kept(f, "").isEmpty)
    }

    @Test func AM26b_whySilenceIsRefusedIsSaid() throws {
        let f = try F()
        let id = try damagedBook(f)
        f.service.listening.silenceRefused = { _, _ in "HE-AAC is not mended yet" }
        try f.service.listenThrough(bookId: id)
        let asked = watching(f)
        #expect(try mend(f, [id], [.silence]).refused.map(\.reason) == ["HE-AAC is not mended yet"])
        #expect(asked.only.isEmpty)
    }

    @Test func AM27_aBookKeptOutsideIsRefused() throws {
        let f = try F()
        let id = try heardBook(f)
        try f.store.setKeptOutside(true, bookIds: [id])
        let before = try sha(try url(f, id))
        let report = try mend(f, [id], Set(AudioMendKind.allCases))
        #expect(report.mended.isEmpty && report.refused.map(\.reason) == [MendReason.keptOutside])
        #expect(try sha(try url(f, id)) == before)
    }

    @Test func AM27b_aRefusedFileDoesNotStopTheOthersAndIsNamedByItsRow() throws {
        let f = try F()
        let paths = ["1.m4a", "2.m4a"].map { "Ann Author/Two/\($0)" }
        try FileManager.default.createDirectory(at: f.lib("Ann Author/Two"), withIntermediateDirectories: true)
        for path in paths {
            try M.makeAAC(at: f.lib(path), seconds: 4)
            try L.damage(f.lib(path), packets: try L.middle(f.lib(path)))
        }
        let files = paths.enumerated().map { BookFile(path: $1, format: .m4a, role: .audio, position: $0) }
        let id = try #require(try f.store.insert([(VoxCarrelCore.Book(metadata: F.meta("Two", "Ann Author")), files)]).first?.id)
        try f.service.listenThrough(bookId: id)
        let real = f.service.audioMender
        f.service.audioMender = { url, only, listen, undoFile in
            url.lastPathComponent == "1.m4a"
                ? MendOutcome(refused: [(.soundDamaged, "the sound is not AAC")]) : try real(url, only, listen, undoFile)
        }
        let ids = try f.store.files(bookId: id).compactMap(\.id)
        let report = try f.service.mendAudio(fileIds: ids + ids, kinds: [.silence])
        let now = try f.store.files(bookId: id).compactMap(\.id)
        #expect(report.refused.map(\.fileId) == [now[0]] && report.refused.map(\.reason) == ["the sound is not AAC"])
        #expect(report.mended.map(\.fileId) == [now[1]])
    }

    // MARK: Which listen a mend rests on

    @Test func AM50_silenceAfterARelaunchUsesTheKeptListen() throws {
        let f = try F()
        let id = try heardBook(f)
        let first = try ListenThrough.findings(for: try url(f, id))
        let again = LibraryService(store: try LibraryStore(libraryRoot: f.root))
        var asked: [ListenResult?] = []
        let real = again.audioMender
        again.audioMender = { asked.append($2); return try real($0, $1, $2, $3) }
        again.listening.listen = { _, _, _, _ in throw Boom() }
        #expect(try again.mendAudio(fileIds: [try fileId(f, id)], kinds: [.silence]).mended.count == 1)
        #expect(asked == [first])
    }

    @Test func AM57_aFileChangedSinceTheListenIsListenedToAgain() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id)
        let old = try #require(try row(f, id).checked?.listen?.damagedPackets)
        func replace(_ damaged: [Int]) throws {
            try FileManager.default.removeItem(at: file)
            try M.makeAAC(at: file, seconds: 6)
            try L.damage(file, packets: damaged)
        }
        try replace([40, 41])
        let fresh = try ListenThrough.findings(for: file)
        let asked = watching(f)
        var steps: [Double] = []
        let report = try f.service.mendAudio(fileIds: [try fileId(f, id)], kinds: [.silence], progress: { steps.append($0) })
        #expect(report.mended.count == 1 && asked.listens == [fresh] && fresh.damagedPackets != old.flatMap { Array($0) })
        #expect(steps == steps.sorted() && steps.last == 1 && steps.count > 2)
        #expect(try ListenThrough.findings(for: file).findings.isEmpty)

        // Replaced with a file whose sound is whole.
        let other = try heardBook(f, "Other")
        let whole = try url(f, other)
        try FileManager.default.removeItem(at: whole)
        try M.makeAAC(at: whole, seconds: 6)
        let before = try sha(whole)
        let second = try mend(f, [other], [.silence])
        #expect(second.mended.isEmpty && second.refused.map(\.reason) == [MendReason.soundNow])
        #expect(try sha(whole) == before && asked.listens.count == 1)
        #expect(try row(f, other).checked?.allFindings == [])
    }

    @Test func AM57b_aFileChangedWhileAnotherIsMendedIsListenedToAgain() throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let later = try url(f, second)
        var changed = false
        let asked = watching(f) { _ in
            guard !changed else { return }
            changed = true
            try FileManager.default.removeItem(at: later)
            try M.makeAAC(at: later, seconds: 6)
            try L.damage(later, packets: [50])
        }
        #expect(try mend(f, [first, second], [.silence]).mended.count == 2)
        #expect(asked.listens.count == 2 && asked.listens.last??.damagedPackets.contains(50) == true)
        #expect(asked.listens.last??.damagedPackets != asked.listens.first??.damagedPackets)
        #expect(try ListenThrough.findings(for: later).findings.isEmpty)
    }

    @Test func AM57c_aListenTooLongToKeepIsMadeAgainAndUsed() throws {
        let f = try F()
        let id = try heardBook(f)
        let full = try ListenThrough.findings(for: try url(f, id))
        try f.store.changeChecked(ofFiles: [try fileId(f, id)]) { _, checked in
            var listen = checked?.listen
            listen?.damagedPackets = nil
            checked?.listen = listen
        }
        let asked = watching(f), count = countingListens(f)
        #expect(try mend(f, [id], [.silence]).mended.count == 1)
        #expect(count() == 1 && asked.listens == [full])
    }

    @Test func AM57d_aStopWhileListeningAgainMendsNothingMore() throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let later = try url(f, second)
        try L.damage(later, packets: [50])
        let before = try sha(later)
        var heard = 0.0
        let ids = [try fileId(f, first), try fileId(f, second)]
        let report = try f.service.mendAudio(
            fileIds: ids, kinds: [.silence], progress: { heard = $0 }, isCancelled: { heard > 0.8 })
        #expect(report.stopped && report.mended.count == 1)
        #expect(try sha(later) == before && f.service.undoLabel() == "Mend 1 file")
    }

    @Test func AM57e_aFileHeardSoundAndChangedSinceIsListenedToAgain() throws {
        let f = try F()
        let id = try book(f) { _ in }
        try f.service.listenThrough(bookId: id)
        let file = try url(f, id)
        #expect(try row(f, id).checked?.listen?.hasDamage == false)
        let count = countingListens(f)
        // Nothing changed: nothing to do, and nothing to say.
        let idle = try mend(f, [id], [.silence])
        #expect(idle.mended.isEmpty && idle.refused.isEmpty && count() == 0)
        try L.damage(file, packets: try L.middle(file))
        #expect(try mend(f, [id], [.silence]).mended.count == 1 && count() == 1)
        #expect(try ListenThrough.findings(for: file).findings.isEmpty)
    }

    // MARK: Failures

    @Test func AM24_aMendThatFailsChangesNothing() throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let urls = [try url(f, first), try url(f, second)]
        let before = try urls.map(sha)
        let label = try f.service.undoLabel()
        let rows = [try row(f, first), try row(f, second)]
        let real = f.service.audioMender
        var made = 0
        f.service.audioMender = { url, only, listen, undoFile in
            made += 1
            if made == 2 { throw POSIXError(.EIO) }
            return try real(url, only, listen, undoFile)
        }
        #expect(throws: POSIXError.self) { try mend(f, [first, second], [.silence]) }
        #expect(made == 2)
        #expect(try urls.map(sha) == before && f.service.undoLabel() == label)
        #expect(try [row(f, first), row(f, second)] == rows)
        #expect(kept(f, "").isEmpty && !names(f).contains { $0.contains(".bookmend") })
    }

    /// The engine itself fails to read the second file, which was readable until then.
    @Test func AM24h_aFileLostAsItIsMendedChangesNothing() throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let urls = [try url(f, first), try url(f, second)]
        let before = try urls.map(sha), rows = [try row(f, first), try row(f, second)]
        let label = try f.service.undoLabel()
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: urls[1].path) }
        defer { try? set(0o644) }
        let asked = watching(f) { if $0 == urls[1] { try set(0) } }
        let thrown = #expect(throws: CocoaError.self) { try mend(f, [first, second], [.silence]) }
        // Said as other files that cannot be read are, with the file's name.
        #expect(thrown?.code == .fileReadNoPermission && thrown?.localizedDescription.contains(urls[1].lastPathComponent) == true)
        try set(0o644)
        #expect(asked.only.count == 2)
        #expect(try urls.map(sha) == before && f.service.undoLabel() == label)
        #expect(try [row(f, first), row(f, second)] == rows)
        #expect(kept(f, "").isEmpty && !names(f).contains { $0.contains(".bookmend") })
    }

    /// A mend listens first where the kept listen no longer holds; the file loses its end then.
    @Test func AM24i_aFileCutShortWhileAMendListensIsNotMended() throws {
        let f = try F()
        let id = try damagedBook(f, seconds: 240)
        try f.service.listenThrough(bookId: id)
        let file = try url(f, id)
        // Touched, so that what was heard is of another file.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
        let before = try row(f, id), label = try f.service.undoLabel()
        var cut = false
        #expect(throws: CocoaError.self) {
            try f.service.mendAudio(fileIds: [try fileId(f, id)], kinds: [.silence], progress: { done in
                guard !cut, done > 0 else { return }
                cut = true
                #expect(truncate(file.path, 1000) == 0)
            })
        }
        #expect(cut && QuickFileStamp(of: file)?.size == 1000)
        #expect(try row(f, id) == before && f.service.undoLabel() == label)
        #expect(kept(f, "").isEmpty && !names(f).contains { $0.contains(".bookmend") })
    }

    @Test func AM24j_aReadErrorOfTheEnginesNamesTheFileInPlainWords() {
        func said(_ code: POSIXErrorCode, _ path: String?) -> String {
            LibraryService.describeMend(POSIXError(code, userInfo: path.map { [NSFilePathErrorKey: $0] } ?? [:]))
        }
        #expect(said(.EIO, "/Books/A Book.m4b").contains("A Book.m4b"))
        #expect(!said(.EIO, "/Books/A Book.m4b").contains("nput/output"))
        #expect(said(.ENOENT, "/Books/A Book.m4b") != said(.EIO, "/Books/A Book.m4b"))
        // A working copy's name means nothing to anyone.
        #expect(!said(.EIO, "/Books/.bookmend-\(UUID().uuidString).m4b").contains("bookmend"))
        // One that names no file is not known to be of reading one.
        #expect(LibraryService.plainMendError(POSIXError(.ENOSPC)) is POSIXError)
        // The disk is full is said as it is.
        #expect(LibraryService.plainMendError(POSIXError(.ENOSPC, userInfo: [NSFilePathErrorKey: "/a"])) is POSIXError)
    }

    @Test(arguments: [POSIXErrorCode.EHOSTDOWN, .EHOSTUNREACH, .ENETDOWN, .ENETUNREACH, .ECONNRESET])
    func AM24k_aNetworkDriveThatWentIsSaidInPlainWords(code: POSIXErrorCode) {
        let error = LibraryService.plainMendError(POSIXError(code, userInfo: [NSFilePathErrorKey: "/Books/A Book.m4b"]))
        #expect((error as? CocoaError)?.code == .fileReadUnknown)
        #expect(error.localizedDescription.contains("A Book.m4b"))
    }

    @Test func AM24b_aMendThatCannotBeRecordedIsTakenBack() throws {
        let f = try F()
        let id = try heardBook(f)
        let before = try sha(try url(f, id))
        f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try mend(f, [id], [.silence]) }
        #expect(try sha(try url(f, id)) == before && kept(f, "").isEmpty)
    }

    /// The drive goes while the second file is mended, and the first cannot be put back:
    /// the catalogue says what is there, and Undo can still put it back later.
    @Test func AM24c_aFileThatCannotBePutBackIsRecordedAsMended() throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let one = try url(f, first), two = try url(f, second)
        let before = [try sha(one), try sha(two)]
        let away = one.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("away")
        let folder = one.deletingLastPathComponent()
        let real = f.service.audioMender
        f.service.audioMender = { url, only, listen, undoFile in
            if url == two {
                try FileManager.default.moveItem(at: folder, to: away)
                throw POSIXError(.EIO)
            }
            return try real(url, only, listen, undoFile)
        }
        let thrown = #expect(throws: LibraryError.self) { try mend(f, [first, second], [.silence]) }
        guard case .rollbackIncomplete(_, let stranded)? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(stranded.count == 1 && stranded.first?.contains(one.path) == true)
        try FileManager.default.moveItem(at: away, to: folder)
        #expect(try sha(one) != before[0] && sha(two) == before[1])
        #expect(try row(f, first).contentPrint == ContentPrint.of(one))
        #expect(try f.service.undoLabel() == "Mend 1 file")
        #expect(try f.service.undoLastReporting().leftMended.isEmpty)
        #expect(try sha(one) == before[0])
    }

    @Test(arguments: ["changed", "gone", "record"]) func AM24g_onlyWhatIsTrueIsSaidOfAFileLeftMended(how: String) throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let one = try url(f, first), two = try url(f, second)
        let real = f.service.audioMender
        f.service.audioMender = { url, only, listen, undoFile in
            guard url == two else { return try real(url, only, listen, undoFile) }
            switch how {
            case "changed": try L.damage(one, packets: [20])
            case "gone": try FileManager.default.removeItem(at: one)
            default:
                let folder = undoFile.deletingLastPathComponent()
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix("undo.json") {
                    try Data("{".utf8).write(to: folder.appendingPathComponent(name))
                }
            }
            throw POSIXError(.EIO)
        }
        let thrown = #expect(throws: LibraryError.self) { try mend(f, [first, second], [.silence]) }
        guard case .rollbackIncomplete(_, let stranded)? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        let words = ["changed": "changed since", "gone": "not there now", "record": "cannot be used"]
        #expect(stranded.count == 1 && stranded[0].contains(one.path) && stranded[0].contains(words[how]!))
        #expect(stranded[0].contains("Undo can put it back") == (how == "gone"))
    }

    /// The mend is made, and then the file cannot be read to be looked at.
    @Test(arguments: [false, true]) func AM24e_aFileThatCannotBeReadOnceMendedIsTakenBackOrRecorded(gone: Bool) throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), before = try sha(file), print = try row(f, id).contentPrint
        let folder = file.deletingLastPathComponent(), away = f.root.appendingPathComponent("away")
        let real = f.service.checkAudio
        f.service.checkAudio = { _, _, _, _ in
            if gone { try FileManager.default.moveItem(at: folder, to: away) }
            throw POSIXError(.EIO)
        }
        #expect(throws: (any Error).self) { try mend(f, [id], [.silence]) }
        f.service.checkAudio = real
        guard gone else {
            #expect(try sha(file) == before && f.service.undoLabel() == "Import 1 book" && kept(f, "").isEmpty)
            return
        }
        try FileManager.default.moveItem(at: away, to: folder)
        // Nothing is claimed of the file but that it was another before.
        let now = try row(f, id)
        #expect(now.contentPrint == nil && now.checked == nil && now.earlierPrints == [print])
        try f.service.fillInContentPrints()
        #expect(try f.service.checkFiles().booksWithFaults.isEmpty)
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
        #expect(try row(f, id).contentPrint == print)
    }

    @Test func AM24f_theEnginesErrorsAreSaidInPlainWordsAndOthersLeftAlone() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        #expect(throws: MetadataIOError.locked(file.lastPathComponent)) { try mend(f, [id], [.silence]) }
        #expect(LibraryService.plainMendError(Boom()) is Boom)
        #expect(LibraryService.plainMendError(UndoError.notProven) is MetadataIOError)
    }

    // MARK: Cut short

    struct Stopped: Error {}

    func reopened(_ f: F) throws -> LibraryService {
        LibraryService(store: try LibraryStore(libraryRoot: f.root)) {
            try FileManager.default.createDirectory(at: trash(f), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: $0, to: trash(f).appendingPathComponent($0.lastPathComponent))
        }
    }

    /// Stands in for the Trash.
    func trash(_ f: F) -> URL { f.base.appendingPathComponent("Trash", isDirectory: true) }
    func trashed(_ f: F) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: trash(f).path)) ?? [])
    }

    /// Three heard books whose mend stops dead at a stage, and their files with their hashes
    /// before. `beforeSwap`: the engine stops in the first file with its record written and
    /// the file not yet replaced.
    func cutShort(_ f: F, at stage: MendCheckpoint, beforeSwap: Bool = false) throws -> (ids: [Int64], files: [URL], before: [String]) {
        let ids = try ["First", "Second", "Third"].map { try heardBook(f, $0) }
        let files = try ids.map { try url(f, $0) }
        let before = try files.map(sha)
        if beforeSwap {
            let real = f.service.audioMender
            f.service.audioMender = { url, only, listen, undoFile in
                let bytes = try Data(contentsOf: url)
                defer { try? bytes.write(to: url) }
                return try real(url, only, listen, undoFile)
            }
        }
        f.service.mendCheckpoint = { if $0 == stage { throw Stopped() } }
        #expect(throws: Stopped.self) { try mend(f, ids, [.silence]) }
        return (ids, files, before)
    }

    @Test(arguments: [0, 1, 2, 3]) func AM66_aMendCutShortIsPutBackAtTheNextStart(mended: Int) throws {
        let f = try F()
        let s = try cutShort(f, at: mended == 0 ? .recorded : .mended(mended))
        let rows = try s.ids.map { try row(f, $0) }
        #expect(try zip(s.files, s.before).filter { try sha($0) != $1 }.count == mended)
        #expect(kept(f, "/mend.json").count == 1)

        let next = try reopened(f)
        #expect(next.hasInterruptedMend)
        // Nothing else is changed before it is put right, and what would undo it is kept.
        #expect(throws: LibraryError.mendInterrupted) { _ = try next.undoLast() }
        #expect(throws: LibraryError.mendInterrupted) { _ = try next.mergeBooks(s.ids, keep: s.ids[0], roles: [:]) }
        next.discardUndoData(except: nil)
        next.forgetUndoData()
        let report = try next.reconcile()
        #expect(report.recoveredMend == (mended > 0) && report.mendProblem == nil && report.mendFilesLeft.isEmpty)
        #expect(try s.files.map(sha) == s.before && s.ids.map { try row(f, $0) } == rows)
        #expect(!next.hasInterruptedMend && kept(f, "").isEmpty)
        #expect(try next.undoLabel() == "Import 1 book")
        #expect(try next.reconcile() == ReconcileReport())
        // And the mend can then be made.
        _ = try next.listenThrough(bookId: s.ids[0])
        #expect(try next.mendAudio(fileIds: [try fileId(f, s.ids[0])], kinds: [.silence]).mended.count == 1)
        #expect(kept(f, "/mend.json").isEmpty && !next.hasInterruptedMend)
    }

    @Test func AM66b_aMendCutShortBeforeTheFirstSwapChangedNothing() throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(1), beforeSwap: true)
        #expect(try s.files.map(sha) == s.before && kept(f, ".bookmend-undo.json").count == 1)
        let report = try reopened(f).reconcile()
        #expect(report == ReconcileReport() && kept(f, "").isEmpty)
        #expect(try s.files.map(sha) == s.before)
    }

    @Test func AM66c_aMendCutShortOnceItWasRecordedStands() throws {
        let f = try F()
        let s = try cutShort(f, at: .committed)
        let mended = try s.files.map(sha)
        let next = try reopened(f)
        #expect(next.hasInterruptedMend)
        #expect(try next.reconcile() == ReconcileReport())
        #expect(try !next.hasInterruptedMend && s.files.map(sha) == mended && next.undoLabel() == "Mend 3 files")
        #expect(try next.undoLastReporting().leftMended.isEmpty && s.files.map(sha) == s.before)
    }

    @Test func AM66d_aFileOutOfReachAtTheNextStartKeepsTheRecord() throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(2))
        let folder = s.files[0].deletingLastPathComponent(), away = f.root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: folder, to: away)
        let next = try reopened(f)
        for _ in 1...2 {
            let report = try next.reconcile()
            #expect(report.mendProblem?.hasPrefix("Mending audio files was interrupted") == true)
            #expect(report.mendFilesOutOfReach.map(\.lastPathComponent) == [s.files[0].lastPathComponent])
            #expect(report.booksWithMissingFiles.isEmpty && next.hasInterruptedMend)
            #expect(throws: LibraryError.mendInterrupted) { _ = try next.save([]) ; _ = try next.undoLast() }
        }
        // The one that could be reached is back already.
        #expect(try sha(s.files[1]) == s.before[1])
        try FileManager.default.moveItem(at: away, to: folder)
        let report = try next.reconcile()
        #expect(try report.recoveredMend && report.mendProblem == nil && s.files.map(sha) == s.before)
        #expect(!next.hasInterruptedMend)
    }

    @Test func AM66e_aFileThatCanNeverBePutBackIsLeftAndSaid() throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(2))
        try L.damage(s.files[0], packets: [20])
        let changed = try sha(s.files[0])
        let next = try reopened(f)
        let report = try next.reconcile()
        #expect(report.mendFilesLeft.map(\.lastPathComponent) == [s.files[0].lastPathComponent] && report.mendProblem == nil)
        #expect(try sha(s.files[0]) == changed && sha(s.files[1]) == s.before[1])
        #expect(!next.hasInterruptedMend)
    }

    @Test func AM66f_givingUpLeavesTheFilesAsTheyAre() throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(1))
        let now = try s.files.map(sha)
        try Data("{".utf8).write(to: f.service.layout.hiddenFolder.appendingPathComponent(try #require(kept(f, "/mend.json").first)))
        let next = try reopened(f)
        #expect(try next.reconcile().mendProblem?.contains("cannot be read") == true)
        try next.discardInterruptedMend()
        #expect(try !next.hasInterruptedMend && next.reconcile().mendProblem == nil)
        #expect(try s.files.map(sha) == now)
    }

    func copyURL(beside file: URL, _ ending: String = ".m4b") -> URL {
        file.deletingLastPathComponent().appendingPathComponent(".bookmend-\(UUID().uuidString)\(ending)")
    }

    /// What the engine was making when the app stopped is cleared away with the rest.
    @Test(arguments: [0, 1], ["trash", "no trash", "trash fails"])
    func AM66h_theWorkingCopyOfAMendCutShortIsCleared(mended: Int, how: String) throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), before = try sha(file)
        let older = copyURL(beside: file), mine = [copyURL(beside: file), copyURL(beside: file, ".m4b.rebuild")]
        let other = copyURL(beside: file, ".mp3")
        try M.makeAAC(at: older, seconds: 3)
        f.service.mendCheckpoint = { stage in
            guard stage == (mended == 0 ? .recorded : .mended(mended)) else { return }
            for copy in mine + [other] { try Data("half made".utf8).write(to: copy) }
            // Something touches the older copy after the record was written.
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: older.path)
            throw Stopped()
        }
        #expect(throws: Stopped.self) { try mend(f, [id], [.silence]) }
        let next = try reopened(f)
        if how == "no trash" { next.trashItem = { _ in throw CocoaError(.featureUnsupported) } }
        if how == "trash fails" { next.trashItem = { _ in throw CocoaError(.fileWriteNoPermission) } }
        let report = try next.reconcile()
        let names = Set(mine.map(\.lastPathComponent))
        #expect(try report.mendProblem == nil && sha(file) == before)
        #expect(report.mendCopiesTrashed == (how == "trash" ? 2 : 0) && trashed(f) == (how == "trash" ? names : []))
        #expect(report.removedWorkingCopies == (how == "no trash" ? 2 : 0))
        #expect(Set(report.mendCopies.map(\.lastPathComponent)) == (how == "trash fails" ? names : []))
        let there = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        #expect(mine.allSatisfy { there($0) == (how == "trash fails") } && there(older) && there(other))
    }

    /// The same copy may be the book itself where a file of its folder is not at its name, or
    /// is not the one it was.
    @Test(arguments: ["missing", "changed", "neighbour"]) func AM66i_aWorkingCopyIsKeptWhereAFileIsNotWhole(how: String) throws {
        let f = try F()
        let paths = ["1.m4a", "2.m4a"].map { "Ann Author/Two/\($0)" }
        try FileManager.default.createDirectory(at: f.lib("Ann Author/Two"), withIntermediateDirectories: true)
        for path in paths { try M.makeAAC(at: f.lib(path), seconds: 4) }
        let rows = paths.enumerated().map { BookFile(path: $1, format: .m4a, role: .audio, position: $0) }
        let id = try #require(try f.store.insert([(VoxCarrelCore.Book(metadata: F.meta("Two", "Ann Author")), rows)]).first?.id)
        let copy = copyURL(beside: f.lib(paths[0]), ".m4a")
        f.service.mendCheckpoint = { stage in
            guard stage == .recorded else { return }
            switch how {
            case "changed": try L.damage(f.lib(paths[0]), packets: [20])
            case "missing": try FileManager.default.removeItem(at: f.lib(paths[0]))
            default: try FileManager.default.removeItem(at: f.lib(paths[1]))
            }
            try M.makeAAC(at: copy, seconds: 3)
            throw Stopped()
        }
        #expect(throws: Stopped.self) {
            try f.service.mendAudio(fileIds: try f.store.files(bookId: id).compactMap(\.id), kinds: [.index])
        }
        let report = try reopened(f).reconcile()
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(report.mendCopies.map(\.lastPathComponent) == [copy.lastPathComponent] && report.mendCopiesTrashed == 0)
        // Changed by another program before the mend came to it, or not there: not mended.
        #expect(report.mendFilesLeft.isEmpty)
    }

    /// Another program mended another book of the folder before the next start, and could not
    /// give it its name: the copy is that book, and stays.
    @Test(arguments: ["catalogue", "stray", "added later", "added later, spelt otherwise", "old record"])
    func AM66o_aWorkingCopyThatMayBeAnotherBookIsKept(how: String) throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), folder = file.deletingLastPathComponent()
        let other = folder.appendingPathComponent("Other.m4b"), copy = copyURL(beside: file)
        let place = try #require(f.service.layout.relativeComponents(of: other)).joined(separator: "/")
        func add() throws { try M.makeAAC(at: other, seconds: 3) }
        func catalogue(_ path: String) throws {
            let row = BookFile(path: path, format: .m4b, role: .audio, position: 0)
            _ = try f.store.insert([(VoxCarrelCore.Book(metadata: F.meta("Other", "Ann Author")), [row])])
        }
        if how == "catalogue" || how == "stray" { try add() }
        if how == "catalogue" { try catalogue(place) }
        f.service.mendCheckpoint = { if $0 == .mended(1) { throw Stopped() } }
        #expect(throws: Stopped.self) { try mend(f, [id], [.silence]) }

        switch how {
        case "added later":
            try add()
            try catalogue(place)
        case "added later, spelt otherwise":
            // The catalogue may spell a place another way than the record does.
            try add()
            try catalogue(place.uppercased().replacingOccurrences(of: ".M4B", with: ".m4b"))
        case "old record":
            try add()
            let record = f.service.layout.hiddenFolder.appendingPathComponent(try #require(kept(f, "/mend.json").first))
            var intent = try JSONDecoder().decode(MendIntent.self, from: try Data(contentsOf: record))
            for index in intent.folders?.indices ?? 0..<0 { intent.folders?[index].audio = nil }
            try JSONEncoder().encode(intent).write(to: record)
        default: break
        }
        let book = try sha(other)
        try FileManager.default.moveItem(at: other, to: copy)
        let report = try reopened(f).reconcile()
        #expect(report.recoveredMend && report.mendCopiesTrashed == 0 && report.removedWorkingCopies == 0)
        #expect(report.mendCopies.map(\.lastPathComponent) == [copy.lastPathComponent])
        #expect(try sha(copy) == book && trashed(f).isEmpty)
        // Nor at a later start.
        _ = try reopened(f).reconcile()
        #expect(try sha(copy) == book)
    }

    /// A file kept by its whole path may be in the mend's folder all the same.
    @Test func AM66q_aBookRecordedByItsWholePathKeepsTheCopyToo() throws {
        let f = try F()
        let id = try heardBook(f)
        let folder = try url(f, id).deletingLastPathComponent(), copy = copyURL(beside: try url(f, id))
        let link = f.base.appendingPathComponent("Way In")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.deletingLastPathComponent())
        f.service.mendCheckpoint = { if $0 == .mended(1) { throw Stopped() } }
        #expect(throws: Stopped.self) { try mend(f, [id], [.silence]) }
        let place = link.appendingPathComponent(folder.lastPathComponent).appendingPathComponent("Other.m4b")
        let row = BookFile(path: place.path, format: .m4b, role: .audio, position: 0)
        _ = try f.store.insert([(VoxCarrelCore.Book(metadata: F.meta("Other", "Ann Author")), [row])])
        try M.makeAAC(at: copy, seconds: 3)
        let report = try reopened(f).reconcile()
        #expect(report.recoveredMend && report.mendCopies.map(\.lastPathComponent) == [copy.lastPathComponent])
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    /// The rest of the library is not asked about: on a network drive each question is a wait.
    @Test func AM66r_clearingACopyAsksNothingOfTheOtherFolders() throws {
        func asked(inside: Int, outside: Int) throws -> [String] {
            let f = try F()
            let id = try heardBook(f)
            let copy = copyURL(beside: try url(f, id))
            f.service.mendCheckpoint = { if $0 == .mended(1) { throw Stopped() } }
            #expect(throws: Stopped.self) { try mend(f, [id], [.silence]) }
            try Data("half made".utf8).write(to: copy)
            let paths = (0..<inside).map { "Bo Writer/Book \($0 / 2)/\($0 % 2).m4b" }
                + (0..<outside).map { f.base.path + "/Elsewhere/Book \($0 / 2)/\($0 % 2).m4b" }
            let books = paths.enumerated().map { number, path in
                (VoxCarrelCore.Book(metadata: F.meta("Other \(number)", "Bo Writer")),
                 [BookFile(path: path, format: .m4b, role: .audio, position: 0)])
            }
            if !books.isEmpty { _ = try f.store.insert(books) }
            final class Asked { var paths: [String] = [] }
            let asked = Asked(), next = try reopened(f)
            next.willAskDisk = { asked.paths.append($0) }
            #expect(try next.recoverInterruptedMend().copiesTrashed == 1)
            return asked.paths
        }
        let alone = try asked(inside: 0, outside: 0), among = try asked(inside: 400, outside: 800)
        #expect(!alone.isEmpty && among.count == alone.count)
        #expect(!among.contains { $0.contains("Bo Writer") || $0.contains("Elsewhere") })
    }

    /// A place made from a path with a folder at it: one that asked the disk would say so.
    @Test func AM66s_aRecordedPlaceIsMadeWithoutAskingTheDisk() throws {
        let f = try F()
        try FileManager.default.createDirectory(at: f.lib("Ann/Book"), withIntermediateDirectories: true)
        for path in ["Ann/Book", f.lib("Ann/Book").path] {
            #expect(!f.service.recordURL(path).hasDirectoryPath)
            #expect(f.service.recordURL(path).path == f.lib("Ann/Book").path)
        }
    }

    /// While a file of the mend is out of reach its copies wait too, and then go.
    @Test func AM66p_copiesWaitUntilTheMendIsPutRight() throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(2))
        let copy = copyURL(beside: s.files[1])
        try Data("half made".utf8).write(to: copy)
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: s.files[0].path) }
        try set(0o444)
        let waiting = try reopened(f).reconcile()
        #expect(waiting.mendProblem != nil && waiting.mendCopiesTrashed == 0)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        try set(0o644)
        let done = try reopened(f).reconcile()
        #expect(try done.mendProblem == nil && s.files.map(sha) == s.before && trashed(f) == [copy.lastPathComponent])
    }

    /// A folder that cannot be looked into is no interrupted mend, and is not cleared away.
    @Test func AM66j_anUndoFolderThatCannotBeSearchedRefusesNothing() throws {
        let f = try F()
        let id = try heardBook(f)
        let locked = f.service.undoFolder("another")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: locked.appendingPathComponent("kept"))
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: locked.path) }
        try set(0)
        defer { try? set(0o755) }
        #expect(!f.service.hasInterruptedMend)
        #expect(try f.service.reconcile().mendProblem == nil)
        try retitle(f, id, "Another Title")
        try f.service.discardInterruptedMend()
        try set(0o755)
        #expect(FileManager.default.fileExists(atPath: locked.appendingPathComponent("kept").path))
    }

    /// A record that is seen and cannot be removed does not hold the library for good.
    @Test(arguments: [false, true]) func AM66k_givingUpAlwaysWorks(putRight: Bool) throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(1))
        let record = f.service.layout.hiddenFolder.appendingPathComponent(try #require(kept(f, "/mend.json").first))
        let folder = record.deletingLastPathComponent()
        if !putRight { try Data("{".utf8).write(to: record) }
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path) }
        try set(0o555)
        defer { try? set(0o755) }
        let next = try reopened(f)
        #expect(next.hasInterruptedMend)
        let report = try next.reconcile()
        if putRight {
            #expect(try report.recoveredMend && s.files.map(sha) == s.before)
        } else {
            #expect(report.mendProblem != nil)
            try next.discardInterruptedMend()
        }
        #expect(try !next.hasInterruptedMend && !reopened(f).hasInterruptedMend)
        #expect(try next.reconcile().mendProblem == nil)
        try retitle(f, s.ids[2], "Another Title")
    }

    /// A record names files by their place in the library. One that leads out is not followed.
    @Test(arguments: ["whole", "dots", "link", "name"]) func AM66l_aRecordCannotReachOutsideTheLibrary(how: String) throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(1))
        let fm = FileManager.default
        let record = f.service.layout.hiddenFolder.appendingPathComponent(try #require(kept(f, "/mend.json").first))
        var intent = try JSONDecoder().decode(MendIntent.self, from: try Data(contentsOf: record))
        let outside = f.root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        let target = outside.appendingPathComponent("a.m4b")
        try fm.copyItem(at: s.files[0], to: target)
        let mended = try sha(target)
        switch how {
        case "whole": intent.files[0].path = target.path
        case "dots": intent.files[0].path = "../\(outside.lastPathComponent)/a.m4b"
        case "link":
            try fm.createSymbolicLink(at: f.lib("Linked"), withDestinationURL: outside)
            intent.files[0].path = "Linked/a.m4b"
        default:
            // A good undo file, but not in the operation's own folder.
            let name = intent.files[0].undoFile
            try fm.moveItem(at: record.deletingLastPathComponent().appendingPathComponent(name), to: f.service.layout.undoFolder.appendingPathComponent(name))
            intent.files[0].undoFile = "../" + name
        }
        try JSONEncoder().encode(intent).write(to: record)
        let next = try reopened(f)
        let report = try next.reconcile()
        #expect(try sha(target) == mended)
        #expect(report.mendFilesLeft.map(\.lastPathComponent) == [how == "name" ? s.files[0].lastPathComponent : "a.m4b"])
        #expect(report.mendProblem == nil && !next.hasInterruptedMend)
        if how == "name" { #expect(try sha(s.files[0]) != s.before[0]) }
    }

    /// Nor is such a file mended, as it could not be put back.
    @Test func AM66m_aFileThroughALinkOutOfTheLibraryIsNotMended() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), before = try sha(file)
        let folder = file.deletingLastPathComponent()
        let outside = f.root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.moveItem(at: folder, to: outside)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
        let report = try mend(f, [id], [.silence])
        #expect(report.mended.isEmpty && report.refused.map(\.reason) == [MendReason.keptOutside])
        #expect(try sha(file) == before && kept(f, "/mend.json").isEmpty)
    }

    /// What would undo a mend is gone, and the file is not the one it was: it is named.
    @Test func AM66n_aMendedFileWhoseUndoFileIsGoneIsNamed() throws {
        let f = try F()
        let s = try cutShort(f, at: .mended(2))
        for name in kept(f, ".bookmend-undo.json") {
            try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent(name))
        }
        // Another program changes one the mend never came to.
        let handle = try FileHandle(forWritingTo: s.files[2])
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: 8))
        try handle.close()
        let now = try s.files.map(sha)
        let report = try reopened(f).reconcile()
        // The third was never touched, and the first two were begun.
        #expect(report.mendFilesLeft.map(\.lastPathComponent) == s.files[0...1].map(\.lastPathComponent))
        #expect(try !report.recoveredMend && s.files.map(sha) == now)
    }

    /// The catalogue cannot be written, and the file cannot be put back: it is at the next start.
    @Test func AM66g_aMendNeitherRecordedNorTakenBackIsPutBackAtTheNextStart() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), before = try sha(file)
        f.service.beforeCommit = {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
            throw Boom()
        }
        let thrown = #expect(throws: LibraryError.self) { try mend(f, [id], [.silence]) }
        guard case .rollbackIncomplete? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(try sha(file) != before && f.service.hasInterruptedMend)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(try reopened(f).reconcile().recoveredMend && sha(file) == before)
    }

    /// The engine could not put the mended file in its place, and says where it is.
    @Test func AM24d_aMendedFileLeftUnderAnotherNameIsSaidAndCanBeUndone() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id)
        let before = try sha(file)
        let hidden = file.deletingLastPathComponent().appendingPathComponent(".bookmend-\(UUID().uuidString).m4b")
        let real = f.service.audioMender
        f.service.audioMender = { url, only, listen, undoFile in
            _ = try real(url, only, listen, undoFile)
            try FileManager.default.moveItem(at: url, to: hidden)
            throw SafeUpdateError.swapUncertain(hidden.path, reason: "gone")
        }
        let thrown = #expect(throws: LibraryError.self) { try mend(f, [id], [.silence]) }
        guard case .rollbackIncomplete(_, let stranded)? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(stranded.first?.contains(hidden.path) == true)
        // It is the only copy of the book there is: never cleared away, however old.
        f.service.today = { Date().addingTimeInterval(30 * 86400) }
        _ = try f.service.reconcile()
        #expect(try f.service.reconcile().mendCopies.map(\.lastPathComponent) == [hidden.lastPathComponent])
        #expect(FileManager.default.fileExists(atPath: hidden.path))
        try FileManager.default.moveItem(at: hidden, to: file)
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
    }

    // MARK: Undo

    @Test func AM23_aFileChangedAfterTheMendIsLeftAloneByUndo() throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let one = try url(f, first), two = try url(f, second)
        let before = try sha(two)
        _ = try mend(f, [first, second], [.silence])
        #expect(try f.service.undoLabel() == "Mend 2 files")
        let mended = try row(f, first)
        try L.damage(one, packets: [20])
        let changed = try sha(one)
        let report = try f.service.undoLastReporting()
        #expect(report.label == "Mend 2 files" && report.leftMended.map(\.name) == [one.lastPathComponent])
        #expect(report.leftMended.first?.fileId == (try fileId(f, first)))
        #expect(try sha(one) == changed && sha(two) == before)
        // Its row says what it is.
        #expect(try row(f, first).contentPrint == mended.contentPrint && row(f, first).checked == mended.checked)
        #expect(try row(f, second).checked?.listen?.hasDamage == true)
    }

    @Test func AM23b_aFileThatIsAwayIsNamedByUndo() throws {
        let f = try F()
        let id = try heardBook(f)
        _ = try mend(f, [id], [.silence])
        try FileManager.default.removeItem(at: try url(f, id))
        #expect(try f.service.undoLastReporting().leftMended.count == 1)
    }

    /// A failure that passes keeps the operation: Undo is made again, and what was already
    /// put back counts as undone.
    @Test(arguments: ["locked", "unreadable", "record", "away"]) func AM23d_aPassingFailureKeepsTheOperation(how: String) throws {
        let f = try F()
        let first = try heardBook(f, "First"), second = try heardBook(f, "Second")
        let files = [try url(f, first), try url(f, second)]
        let before = try files.map(sha)
        _ = try mend(f, [first, second], [.silence])
        let fm = FileManager.default
        let folder = files[1].deletingLastPathComponent(), drive = f.root.appendingPathComponent("drive")
        let name = try #require(kept(f, ".bookmend-undo.json").sorted().last)
        let record = f.service.layout.hiddenFolder.appendingPathComponent(name)
        func set(_ mode: Int, _ url: URL) throws { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        let mended = try sha(files[1])
        switch how {
        case "locked": try set(0o444, files[1])
        case "unreadable": try set(0, files[1])
        case "record": try set(0, record)
        default:
            // The book's folder is a link to another drive, which is not there now.
            try fm.moveItem(at: folder, to: drive)
            try fm.createSymbolicLink(at: folder, withDestinationURL: f.root.appendingPathComponent("not there"))
        }
        let thrown = #expect(throws: LibraryError.self) { try f.service.undoLastReporting() }
        guard case .undoUnfinished? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(try f.service.undoLabel() == "Mend 2 files" && sha(files[0]) == before[0])
        #expect(kept(f, ".bookmend-undo.json").count == 2)
        switch how {
        case "locked", "unreadable": try set(0o644, files[1])
        case "record": try set(0o644, record)
        default:
            try fm.removeItem(at: folder)
            try fm.moveItem(at: drive, to: folder)
        }
        #expect(try sha(files[1]) == mended)
        #expect(try f.service.undoLastReporting() == UndoReport(label: "Mend 2 files"))
        #expect(try files.map(sha) == before)
    }

    @Test func AM23e_nothingPutBackYetIsAnUndoThatWasBlocked() throws {
        let f = try F()
        let id = try heardBook(f)
        _ = try mend(f, [id], [.silence])
        let file = try url(f, id)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let thrown = #expect(throws: LibraryError.self) { try f.service.undoLast() }
        guard case .undoBlocked(let why)? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(why.contains("locked") && why.contains(file.lastPathComponent))
    }

    @Test(arguments: ["gone", "spoilt", "elsewhere"]) func AM23c_aRecordThatCannotBeUsedLeavesTheFile(how: String) throws {
        let f = try F()
        let id = try heardBook(f)
        _ = try mend(f, [id], [.silence])
        let file = try url(f, id), mended = try sha(file)
        var snapshot = try f.snapshot()
        let state = try #require(snapshot.books.first?.audioMends.first)
        let record = f.service.undoFolder(snapshot.token).appendingPathComponent(state.undoFile)
        switch how {
        case "gone": try FileManager.default.removeItem(at: record)
        case "spoilt": try Data("{".utf8).write(to: record)
        default:
            // A good record, but not in the operation's own folder.
            try FileManager.default.moveItem(at: record, to: f.service.layout.undoFolder.appendingPathComponent("x.json"))
            snapshot.books[0].audioMends[0].undoFile = "../x.json"
            let label = try #require(try f.store.lastBatch()).label
            var change = LibraryChange()
            change.popsJournal = true
            try f.store.apply(change)
            change = LibraryChange()
            change.batch = .init(label: label, moves: [], snapshot: try JSONEncoder().encode(snapshot))
            try f.store.apply(change)
        }
        #expect(try f.service.undoLastReporting().leftMended.map(\.name) == [file.lastPathComponent])
        #expect(try sha(file) == mended)
    }

    @Test func AM65b_theLengthOfAFileLeftMendedStays() throws {
        let f = try F()
        let id = try book(f) { try overstate($0) }
        var stated = try #require(try f.store.book(id: id))
        stated.durationSeconds = 3606
        try f.store.update(stated)
        _ = try mend(f, [id], [.length])
        try L.damage(try url(f, id), packets: [20])
        #expect(try f.service.undoLastReporting().leftMended.count == 1)
        #expect(abs(try #require(try f.store.book(id: id)?.durationSeconds) - 6) < 1)
    }

    @Test func AM51_aMendIsWrittenAsVersion6() throws {
        let f = try F()
        let id = try heardBook(f)
        _ = try mend(f, [id], [.silence])
        #expect(try f.snapshot().version == 6 && OperationSnapshot.currentVersion == 6)
        try retitle(f, id, "Another Title")
        #expect(try f.snapshot().version == 4)
    }

    @Test func AM51b_aMendOfAnotherLibrarysFilesIsNotUndoneHere() throws {
        let f = try F()
        let id = try heardBook(f)
        let book = try #require(try f.store.book(id: id))
        let state = AudioMendState(path: "/Volumes/Elsewhere/a.m4b", undoFile: "1.bookmend-undo.json", printBefore: nil)
        var change = LibraryChange()
        change.batch = .init(label: "Mend 1 file", moves: [], snapshot: try JSONEncoder().encode(OperationSnapshot(token: "t", books: [
            BookSnapshot(bookId: id, bookBefore: book, filesBefore: [], fileStates: [], storedCoverBefore: nil, audioMends: [state])])))
        try f.store.apply(change)
        #expect(try f.service.undoLabel() == nil)
        #expect(throws: LibraryError.nothingToUndo) { try f.service.undoLast() }
    }

    /// An undo that was cut short after the file was put back is simply made again.
    @Test func AM52_anUndoneMendThatNeverFinishedIsNotAnError() throws {
        let f = try F()
        let id = try heardBook(f)
        let file = try url(f, id), before = try sha(file)
        _ = try mend(f, [id], [.silence])
        f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try f.service.undoLast() }
        #expect(try sha(file) == before)
        f.service.beforeCommit = nil
        #expect(try f.service.undoLastReporting() == UndoReport(label: "Mend 1 file"))
        #expect(try sha(file) == before && row(f, id).checked?.listen?.describes(fileAt: file) == true)
    }

    // MARK: What is known again after an undo

    /// The row of a file that was put back says what it said before, of the file as it is now.
    func isBack(_ f: F, _ now: BookFile, _ before: BookFile) throws {
        let (checked, known) = (try #require(now.checked), try #require(before.checked)), file = f.store.url(for: now)
        #expect(checked.findings == known.findings && checked.audioChecks == known.audioChecks)
        #expect(checked.describes(fileAt: file))
        guard let listen = known.listen else { return #expect(checked.listen == nil) }
        #expect(checked.listen?.findings == listen.findings && checked.listen?.damagedPackets == listen.damagedPackets)
        #expect(checked.listen?.silenceRefused == listen.silenceRefused && checked.listen?.describes(fileAt: file) == true)
    }

    @Test func AM20c_undoBringsBackWhatWasFound() throws {
        let f = try F()
        let id = try book(f) {
            try chapters($0)
            try overstate($0)
            try M.moveIndexToEnd($0)
            try L.damage($0, packets: try L.middle($0))
        }
        try f.service.checkFiles()
        try f.service.listenThrough(bookId: id)
        let known = try row(f, id)
        #expect(known.checked?.allFindings.contains { $0.fault == .soundDamaged } == true)
        #expect(try mend(f, [id], Set(AudioMendKind.allCases)).mended.count == 1)
        #expect(try row(f, id).checked?.allFindings == [])
        _ = try f.service.undoLast()
        let back = try row(f, id)
        try isBack(f, back, known)

        // Check Files agrees, and has nothing to read.
        let check = try f.service.checkFiles()
        #expect(check.read == 0 && check.unchanged == 1 && check.booksWithFaults == [id])
        #expect(try row(f, id).checked == back.checked)
        #expect(try f.service.checkFiles(again: true).read == 1)
        #expect(try row(f, id).checked?.allFindings == back.checked?.allFindings)
        // And the sound can be mended again without a listen.
        let count = countingListens(f)
        #expect(try mend(f, [id], [.silence]).mended.count == 1 && count() == 0)
    }

    /// What comparing a book's files found is kept on the first of them, with what they were
    /// then: the others changing and coming back changes nothing in it.
    @Test(arguments: [1, 0]) func AM20d_soDoesWhatWasFoundOfTheBooksParts(mended index: Int) throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        try M.moveIndexToEnd(try urls(f, id)[index])
        try f.service.checkFiles()
        let known = try rows(f, id)
        #expect(Set(try faults(f, id)) == [.mixedFormats, .indexAtEnd])
        #expect(try f.service.mendAudio(fileIds: [try #require(known[index].id)], kinds: [.index]).mended.count == 1)
        _ = try f.service.undoLast()
        for (now, before) in zip(try rows(f, id), known) { try isBack(f, now, before) }
        var compared = 0
        let real = f.service.readParts
        f.service.readParts = { compared += 1; return try real($0, $1) }
        #expect(try f.service.checkFiles().read == 0 && compared == 0)
        #expect(Set(try faults(f, id)) == [.mixedFormats, .indexAtEnd])
    }

    /// Another part that changed meanwhile is another matter: the files are compared again.
    @Test func AM20e_partsThatChangedMeanwhileAreComparedAgain() throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id)
        try M.moveIndexToEnd(files[0])
        try f.service.checkFiles()
        #expect(try f.service.mendAudio(fileIds: [try #require(try rows(f, id)[0].id)], kinds: [.index]).mended.count == 1)
        try FileManager.default.removeItem(at: files[2])
        try M.makeAAC(at: files[2], seconds: 4)
        _ = try f.service.undoLast()
        #expect(try f.service.checkFiles().read == 1)
        #expect(try faults(f, id).contains(.indexAtEnd) && !faults(f, id).contains(.mixedFormats))
    }

    /// What was known was of an earlier file already: it is not passed off as of this one.
    @Test func AM20f_whatHeldNoLongerBeforeTheMendDoesNotHoldAfterItsUndo() throws {
        let f = try F()
        let id = try heardBook(f)
        try f.service.checkFiles()
        let file = try url(f, id)
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 5)
        try M.moveIndexToEnd(file)
        #expect(try mend(f, [id], [.index]).mended.count == 1)
        _ = try f.service.undoLast()
        let back = try #require(try row(f, id).checked)
        #expect(!back.describes(fileAt: file) && back.listen?.describes(fileAt: file) == false)
        #expect(try f.service.checkFiles().read == 1)
        #expect(try faults(f, id).contains(.indexAtEnd) && !faults(f, id).contains(.soundDamaged))
    }

    @Test(arguments: [false, true]) func AM63g_itIsKnownAgainAfterAnEditWasUndoneToo(renamed: Bool) throws {
        let f = try F()
        let id = try foreignBook(f)
        try f.service.checkFiles()
        let known = try row(f, id), file = try url(f, id), before = try sha(file)
        _ = try mend(f, [id], [.silence])
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        if renamed { edit.metadata.title = "Another Title" } else { edit.metadata.narrators = ["Nan Narrator"] }
        _ = try f.service.save([edit])
        _ = try f.service.undoLast()
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
        try isBack(f, try row(f, id), known)
        #expect(try f.service.checkFiles().read == 0 && faults(f, id) == [.soundDamaged])
    }

    @Test func AM23f_theReportSaysWhatIsGoneAndWhetherAnythingWasUndone() throws {
        let f = try F()
        let one = try heardBook(f, "One"), two = try heardBook(f, "Two")
        let file = try url(f, one)
        _ = try mend(f, [one], [.silence])
        try L.damage(file, packets: [20])
        var report = try f.service.undoLastReporting()
        #expect(report.leftMended.map(\.isGone) == [false] && report.undidNothing)
        _ = try mend(f, [two], [.silence])
        try FileManager.default.removeItem(at: try url(f, two))
        report = try f.service.undoLastReporting()
        #expect(report.leftMended.map(\.isGone) == [true] && report.undidNothing)

        let three = try heardBook(f, "Three"), four = try heardBook(f, "Four")
        _ = try mend(f, [three, four], [.silence])
        try FileManager.default.removeItem(at: try url(f, three))
        report = try f.service.undoLastReporting()
        #expect(report.leftMended.map(\.isGone) == [true] && !report.undidNothing)
    }

    @Test func AM28z_howManyOriginalsAreInTheTrashIsCounted() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 44_100, 22_050, 22_050], seconds: [5, 6, 7, 2, 3]), sent = trashing(f)
        let real = f.service.trashItem
        f.service.trashItem = { if $0.lastPathComponent.hasPrefix("5") { throw CocoaError(.fileWriteNoPermission) }; try real($0) }
        let report = try await reencode(f, id)
        #expect(report.reencoded.count == 2 && report.refused.map(\.1) == [])
        #expect(report.keptAt.map(\.lastPathComponent) == ["5.before-bookmend.m4a"])
        #expect(report.trashed == 1 && sent.urls.count == 1)
    }

    // MARK: Afterwards

    @Test func AM25_checkFilesAfterAMendDoesNotReportChanged() throws {
        let f = try F()
        let id = try heardBook(f)
        _ = try mend(f, [id], [.silence])
        let report = try f.service.checkFiles()
        #expect(report.read == 0 && report.unchanged == 1 && report.booksWithFaults.isEmpty)
        #expect(try f.service.checkFiles(again: true).read == 1)
        #expect(try f.service.fileFindings(ofBook: id).isEmpty)
    }

    @Test func AM25b_whatTheBooksPartsShowedIsKeptInStep() throws {
        let f = try F()
        let paths = ["1.m4a", "2.m4a"].map { "Ann Author/Two/\($0)" }
        try FileManager.default.createDirectory(at: f.lib("Ann Author/Two"), withIntermediateDirectories: true)
        for (index, path) in paths.enumerated() { try M.makeAAC(at: f.lib(path), seconds: Double(3 + index)) }
        try M.moveIndexToEnd(f.lib(paths[0]))
        let files = paths.enumerated().map { BookFile(path: $1, format: .m4a, role: .audio, position: $0) }
        let id = try #require(try f.store.insert([(VoxCarrelCore.Book(metadata: F.meta("Two", "Ann Author")), files)]).first?.id)
        f.service.readParts = { _, _ in [FileFinding(.partMissing)] }
        try f.service.checkFiles()
        #expect(try mend(f, [id], [.index]).mended.count == 1)
        #expect(try row(f, id).checked?.findings == [FileFinding(.partMissing)])
        var compared = 0
        f.service.readParts = { _, _ in compared += 1; return [] }
        #expect(try f.service.checkFiles().read == 0 && compared == 0)
    }

    @Test func AM53_aBookMendWorkingCopyIsClearedOnlyWhenOld() throws {
        let f = try F()
        let id = try heardBook(f)
        let folder = try url(f, id).deletingLastPathComponent()
        let file = try url(f, id)
        let bytes = try Data(contentsOf: file)
        // A copy of the file, one cut off while it was made, and one just begun.
        let copies = [(".m4b", bytes), (".m4b", bytes.prefix(bytes.count / 2)), (".m4b.rebuild", Data())].map { ending, data in
            (url: folder.appendingPathComponent(".bookmend-\(UUID().uuidString)\(ending)"), data: data)
        }
        for copy in copies {
            // As a clone is: with the date of the file it was made from.
            try copy.data.write(to: copy.url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: copy.url.path)
        }
        let young = try f.service.reconcile()
        #expect(young.removedWorkingCopies == 0 && young.mendCopies.isEmpty)
        #expect(copies.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
        f.service.today = { Date().addingTimeInterval(86400 + 60) }
        #expect(try f.service.reconcile().removedWorkingCopies == 3)
        #expect(!copies.contains { FileManager.default.fileExists(atPath: $0.url.path) })
        #expect(try Data(contentsOf: file) == bytes)
    }

    /// A working copy that holds sound no file beside it holds is never cleared away: it may
    /// be the only copy of a file VoxCarrel does not know of.
    @Test func AM53b_aWorkingCopyThatMayBeTheOnlyCopyIsLeftAndReported() throws {
        let f = try F()
        _ = try heardBook(f)
        f.service.today = { Date().addingTimeInterval(30 * 86400) }
        let folder = f.lib("Loose")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(".bookmend-\(UUID().uuidString).m4b"), beside = folder.appendingPathComponent("b.m4b")
        try M.makeAAC(at: copy, seconds: 4)
        let bytes = try Data(contentsOf: copy)
        // Alone; beside another file; beside the same file with a piece of its sound spoilt.
        for step in 0...2 {
            if step == 1 { try M.makeAAC(at: beside, seconds: 5) }
            if step == 2 {
                try bytes.write(to: beside)
                try L.damage(beside, packets: try L.middle(beside))
            }
            let report = try f.service.reconcile()
            #expect(report.removedWorkingCopies == 0 && report.mendCopies.map(\.lastPathComponent) == [copy.lastPathComponent] && report.strandedFiles.isEmpty)
            #expect(try Data(contentsOf: copy) == bytes)
        }
        // The same sound is in the file beside it, whose index is elsewhere.
        try bytes.write(to: beside)
        try M.moveIndexToEnd(beside)
        let report = try f.service.reconcile()
        #expect(report.removedWorkingCopies == 1 && report.mendCopies.isEmpty)
    }

    /// A re-encode that was killed leaves its copy, and the system writer's, beside the file,
    /// which was never touched: nothing of the book is lost with them.
    @Test(arguments: ["at its name", "gone", "no book of the library"])
    func AM53c_whatAKilledReencodeLeftIsNotCalledTheOnlyCopy(how: String) throws {
        let f = try F()
        let file = try url(f, try heardBook(f))
        let folder = how == "no book of the library" ? f.lib("Loose") : file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let copy = folder.appendingPathComponent(".bookmend-\(id).m4b")
        let writer = folder.appendingPathComponent(".bookmend-\(id).m4b.sb-6f1c2a3b-Ab12Cd")
        // Like the writer's, and not its.
        let others = [".bookmend-notes.m4b.sb-6f1c2a3b-Ab12Cd", ".bookmend-\(id).m4b.sb-", ".\(id).m4b.sb-6f1c2a3b-Ab12Cd"]
            .map(folder.appendingPathComponent)
        try M.makeAAC(at: copy, seconds: 4)
        for url in [writer] + others { try Data("half made".utf8).write(to: url) }
        if how == "gone" { try FileManager.default.removeItem(at: file) }
        let young = try f.service.reconcile()
        #expect(young.mendCopies.isEmpty && young.mendCopiesNotNeeded.isEmpty)

        f.service.today = { Date().addingTimeInterval(2 * 86400) }
        let report = try f.service.reconcile()
        let both = [copy, writer].map(\.lastPathComponent)
        #expect(report.mendCopiesNotNeeded.map(\.lastPathComponent) == (how == "at its name" ? both : []))
        #expect(report.mendCopies.map(\.lastPathComponent)
            == (how == "gone" ? both : how == "at its name" ? [] : [copy.lastPathComponent]))
        #expect(report.removedWorkingCopies == 0 && report.strandedFiles.isEmpty)
        #expect(([copy, writer] + others).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    // MARK: Edits after a mend

    @Test(arguments: [false, true]) func AM63_aMendIsUndoneAfterATagEditIsUndone(renamed: Bool) throws {
        let f = try F()
        let id = try foreignBook(f)
        let file = try url(f, id), before = try sha(file)
        _ = try mend(f, [id], [.silence])
        let mended = try sha(file)
        if renamed {
            try retitle(f, id, "Another Title")
            #expect(try url(f, id) != file)
        } else {
            var edit = BookEdit(book: try #require(try f.store.book(id: id)))
            edit.metadata.narrators = ["Nan Narrator"]
            _ = try f.service.save([edit])
            #expect(try url(f, id) == file)
        }
        #expect(kept(f, ".orig").count == 1)
        #expect(try sha(try url(f, id)) != mended)
        _ = try f.service.undoLast()
        #expect(try sha(file) == mended && row(f, id).checked?.listen?.describes(fileAt: file) == true)
        #expect(try f.service.undoLastReporting().leftMended.isEmpty)
        #expect(try sha(file) == before)
    }

    @Test func AM63b_everyEditOfAMendedBookIsTakenBackWhole() throws {
        let f = try F()
        let id = try foreignBook(f)
        let file = try url(f, id), before = try sha(file)
        _ = try mend(f, [id], [.silence])
        _ = try f.service.rewriteTags(for: [id])
        try retitle(f, id, "Another Title")
        _ = try f.importNewFile(try f.makeM4B("more.m4b", tags: F.meta("x", "y")), into: id)
        while try f.service.undoLabel() != "Mend 1 file" { _ = try f.service.undoLast() }
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
    }

    @Test func AM63c_anEditThatCannotPutTheFileBackWholeLeavesTheMendNamed() throws {
        let f = try F()
        let id = try foreignBook(f)
        _ = try mend(f, [id], [.silence])
        try retitle(f, id, "Another Title")
        for name in kept(f, ".orig") { try FileManager.default.removeItem(at: f.service.layout.hiddenFolder.appendingPathComponent(name)) }
        _ = try f.service.undoLast()
        let now = try sha(try url(f, id))
        #expect(try f.service.undoLastReporting().leftMended.map(\.name) == [try url(f, id).lastPathComponent])
        #expect(try sha(try url(f, id)) == now)
    }

    @Test func AM63d_anEditOfABookThatTookInAMendedOneIsTakenBackWhole() throws {
        let f = try F()
        let audio = try foreignBook(f, "Dune")
        let file = try url(f, audio), before = try sha(file)
        _ = try mend(f, [audio], [.silence])
        let ebook = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune Text", "Ann Author"))
        _ = try f.service.mergeBooks([ebook, audio], keep: ebook, roles: [:])
        try retitle(f, ebook, "Another Title")
        while try f.service.undoLabel() != "Mend 1 file" { _ = try f.service.undoLast() }
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
    }

    func problems(_ outcomes: [SaveOutcome]) -> [FileProblem] {
        outcomes.flatMap { if case .saved(_, _, _, let problems) = $0 { problems } else { [FileProblem]() } }
    }

    func narrated(_ f: F, _ id: Int64) throws -> [SaveOutcome] {
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.narrators = ["Nan Narrator"]
        return try f.service.save([edit])
    }

    @Test func AM63e_anEditThatCouldNotKeepAMendedFileWholeSaysSo() throws {
        let f = try F()
        let id = try foreignBook(f)
        _ = try mend(f, [id], [.silence])
        f.service.keepWhole = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let said = problems(try narrated(f, id))
        #expect(said.map(\.file) == [try url(f, id).lastPathComponent])
        #expect(said.first?.reason == MendReason.mendNotUndoable && said.first?.isNote == true)
        // What is said is of the edit: the file itself has no fault that stays with it.
        #expect(try row(f, id).writeProblem == nil)
    }

    @Test func AM63f_aJournalThatCannotBeReadIsNotOneWithNoMends() throws {
        let f = try F()
        let id = try foreignBook(f)
        let file = try url(f, id), before = try sha(file)
        _ = try mend(f, [id], [.silence])
        f.service.readMends = { throw CocoaError(.fileReadUnknown) }
        // Kept whole all the same, so there is nothing to say.
        #expect(problems(try narrated(f, id)).isEmpty && kept(f, ".orig").count == 1)
        _ = try f.service.undoLast()
        #expect(try f.service.undoLastReporting().leftMended.isEmpty && sha(file) == before)
        // Nor could it be kept.
        f.service.keepWhole = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(problems(try narrated(f, id)).map(\.reason) == [MendReason.mendMaybeNotUndoable])
    }

    @Test func AM64_anEditOfABookWithNoMendKeepsNoCopy() throws {
        let f = try F()
        let mended = try heardBook(f), other = try damagedBook(f, "Other")
        try retitle(f, other, "Before Any Mend")
        #expect(kept(f, ".orig").isEmpty)
        _ = try mend(f, [mended], [.silence])
        try retitle(f, other, "After A Mend Elsewhere")
        #expect(kept(f, ".orig").isEmpty)
        // Nor once the mend is undone.
        _ = try f.service.undoLast()
        _ = try f.service.undoLast()
        try retitle(f, mended, "Not Mended Now")
        #expect(kept(f, ".orig").isEmpty)
    }

    @Test func AM64b_theMendsAreLookedUpOnceForAnOperation() throws {
        let f = try F()
        let ids = try (1...4).map { try heardBook(f, "Book \($0)") }
        _ = try mend(f, ids, [.silence])
        f.service.mendLookups = 0
        let edits = try ids.map { id -> BookEdit in
            var edit = BookEdit(book: try #require(try f.store.book(id: id)))
            edit.metadata.narrators = ["Nan Narrator"]
            return edit
        }
        _ = try f.service.save(edits)
        #expect(f.service.mendLookups == 1 && kept(f, ".orig").count == 4)
    }
}

/// Re-encoding the files of a book that differ in format.
extension LibraryServiceMendTests {
    typealias Content = VoxCarrelCore.ContentPrint

    /// What was sent to the Trash, in order. Each is moved to `trash(f)`.
    final class Sent { var urls: [URL] = [] }

    func trashing(_ f: F) -> Sent {
        let sent = Sent(), folder = trash(f)
        f.service.trashItem = {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: $0, to: folder.appendingPathComponent($0.lastPathComponent))
            sent.urls.append($0)
        }
        return sent
    }

    struct Box<Value>: @unchecked Sendable { let value: Value }

    /// Runs `work` on a thread of its own. An encode blocks, and waits on work that needs the
    /// threads tests run on: enough of them at once would wait for each other for ever.
    func onThread<T>(_ work: @escaping () throws -> T) async throws -> T {
        let box = Box(value: work)
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Box<T>, any Error>) in
            Thread.detachNewThread { done.resume(with: Result { Box(value: try box.value()) }) }
        }.value
    }

    func reencode(_ f: F, _ id: Int64) async throws -> ReencodeReport {
        try await onThread { try f.service.reencodeMixed(bookId: id) }
    }

    /// A book whose files lie in "Ann Author/<folder>", each with its sample rate and as long as its
    /// place: filed as they are, with their prints.
    /// `seconds`: how long each is, where that matters.
    func parts(
        _ f: F, _ rates: [Double], folder: String = "Mixed", from first: Int = 1, seconds: [Double]? = nil
    ) throws -> Int64 {
        try FileManager.default.createDirectory(at: f.lib("Ann Author/\(folder)"), withIntermediateDirectories: true)
        let files = try rates.enumerated().map { index, rate in
            let path = "Ann Author/\(folder)/\(first + index).m4a"
            try M.makeAAC(at: f.lib(path), seconds: seconds?[index] ?? Double(2 + index), sampleRate: rate)
            var file = BookFile(path: path, format: .m4a, role: .audio, position: index)
            file.contentPrint = Content.of(f.lib(path))
            return file
        }
        let book = VoxCarrelCore.Book(metadata: F.meta("Mixed \(first)", "Ann Author"))
        return try #require(try f.store.insert([(book, files)]).first?.id)
    }

    func rows(_ f: F, _ id: Int64) throws -> [BookFile] { try f.store.files(bookId: id) }
    func urls(_ f: F, _ id: Int64) throws -> [URL] { try rows(f, id).map(f.store.url(for:)) }
    func faults(_ f: F, _ id: Int64) throws -> [FileFault] { try f.service.fileFindings(ofBook: id).flatMap(\.findings).map(\.fault) }
    func rate(_ url: URL) throws -> Int? { try MP4Audio(url).config?.sampleRate }
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func originals(_ f: F) -> [String] { names(f).filter { $0.contains(".before-bookmend.") } }

    /// Describes the sound of an M4A a second time, as a file joined from two formats does.
    func describeTwice(_ url: URL) throws {
        try M.moveIndexToEnd(url)
        var bytes = try Data(contentsOf: url)
        func at(_ name: String) throws -> Int { try #require(bytes.range(of: Data(name.utf8), options: .backwards)).lowerBound - 4 }
        func word(_ offset: Int) -> Int { bytes[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) } }
        func set(_ offset: Int, _ value: Int) {
            bytes.replaceSubrange(offset..<(offset + 4), with: withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) })
        }
        let table = try at("stsd"), entry = bytes[(table + 16)..<(table + 16 + word(table + 16))]
        for name in ["moov", "trak", "mdia", "minf", "stbl", "stsd"] { set(try at(name), word(try at(name)) + entry.count) }
        set(table + 12, 2)
        bytes.insert(contentsOf: Data(entry), at: table + 16 + entry.count)
        try bytes.write(to: url)
    }

    // MARK: What is re-encoded

    @Test func AM28_aPartAt22kIsReencodedAndTheOriginalTrashed() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id), before = try files.map(sha), sent = trashing(f)
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.mixedFormats])
        let report = try await reencode(f, id)
        // Named by the rows as they are now.
        #expect(try report.reencoded == [#require(try rows(f, id)[2].id)] && report.refused.isEmpty && report.keptAt.isEmpty)
        let found = try Parts.findings(for: BookMend.Book(root: files[0].deletingLastPathComponent(), files: files))
        #expect(!found.contains { $0.fault == .mixedFormats })
        #expect(try rate(files[2]) == 44_100 && files.prefix(2).map(sha) == Array(before.prefix(2)))
        #expect(sent.urls.map(\.lastPathComponent) == ["3.before-bookmend.m4a"] && originals(f).isEmpty)
        #expect(try sha(trash(f).appendingPathComponent("3.before-bookmend.m4a")) == before[2])
        // Nothing is said of the formats any longer, and Check Files finds nothing.
        #expect(try faults(f, id).isEmpty)
        #expect(try f.service.checkFiles().booksWithFaults.isEmpty && faults(f, id).isEmpty)
    }

    @Test func AM28b_onlyTheReencodedFilesRowChanges() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        _ = trashing(f)
        try f.service.listenThrough(bookId: id)
        var all = try rows(f, id)
        all[2].lengthMeasured = MeasuredLength(fileAt: f.store.url(for: all[2]), seconds: 4)
        try f.store.replaceFiles(bookId: id, files: all)
        let before = try rows(f, id)
        _ = try await reencode(f, id)
        let after = try rows(f, id), file = after[2]
        #expect(file.contentPrint == Content.of(f.store.url(for: file)) && file.contentPrint != before[2].contentPrint)
        #expect(file.earlierPrints == [before[2].contentPrint])
        #expect(file.checked == nil && file.lengthMeasured == nil)
        for index in 0...1 {
            #expect(after[index].checked?.listen != nil && after[index].checked?.listen == before[index].checked?.listen)
            #expect(after[index].contentPrint == before[index].contentPrint && after[index].earlierPrints.isEmpty)
        }
    }

    /// The words that were lost before it are lost in the new file too, at the same times.
    @Test func AM28o_whatWasFilledWithSilenceIsStillToldOfAfterAReencode() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050], seconds: [4, 5, 6])
        let file = try urls(f, id)[2]
        try L.damage(file, packets: try L.middle(file))
        let first = try Data(contentsOf: file), third = try #require(try rows(f, id)[2].id)
        try f.store.setContentPrint(try #require(Content.of(file)), forFile: third)
        try f.service.listenThrough(bookId: id)
        #expect(try f.service.mendAudio(fileIds: [third], kinds: [.silence]).mended.count == 1)
        let filled = try #require(try rows(f, id)[2].checked?.filled)
        _ = trashing(f)
        #expect(try await reencode(f, id).reencoded.count == 1)
        func now() throws -> FileFinding? { try rows(f, id)[2].checked?.filled?.damage }
        #expect(try now() == filled.damage && rows(f, id)[2].checked?.listen == nil)
        for other in 0...1 { #expect(try rows(f, id)[other].checked?.filled == nil) }
        try f.service.checkFiles()
        #expect(try now() == filled.damage && faults(f, id).isEmpty)
        // The file from the Trash is the filled one, and is known again by its print.
        func putBack(_ bytes: Data) throws {
            try FileManager.default.removeItem(at: file)
            try bytes.write(to: file)
            try f.service.checkFiles()
        }
        try putBack(try Data(contentsOf: trash(f).appendingPathComponent("3.before-bookmend.m4a")))
        #expect(try now() == filled.damage && !faults(f, id).contains(.changed))
        // One from before it was filled has its damage again.
        try putBack(first)
        #expect(try now() == nil && !faults(f, id).contains(.changed))
    }

    @Test func AM28c_aSingleFileOfTwoFormatsIsReencodedWhole() async throws {
        let f = try F()
        let id = try book(f) { try describeTwice($0) }
        let file = try url(f, id), before = try sha(file), sent = trashing(f)
        #expect(try MP4Audio(file).sampleEntryCount == 2)
        #expect(try f.service.reencodePlan(bookId: id).files == [try fileId(f, id)])
        #expect(try sha(file) == before && originals(f).isEmpty)
        let report = try await reencode(f, id)
        #expect(try report.reencoded == [fileId(f, id)] && report.refused.isEmpty && report.keptAt.isEmpty)
        #expect(try MP4Audio(file).sampleEntryCount == 1 && sent.urls.count == 1)
        #expect(try f.service.checkFiles().booksWithFaults.isEmpty)
        // There is nothing left to do.
        #expect(try f.service.reencodePlan(bookId: id).files.isEmpty)
        #expect(try await reencode(f, id).reencoded.isEmpty)
    }

    @Test func AM28d_thePlanChangesNothingAndMP3sAreRefused() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050])
        let files = try urls(f, id), before = try files.map(sha), known = try rows(f, id)
        let plan = try f.service.reencodePlan(bookId: id)
        #expect(plan.files.count == 1 && plan.refused.isEmpty)
        #expect(try files.map(sha) == before && rows(f, id) == known && originals(f).isEmpty)

        // An MP3 book of two rates.
        let folder = f.lib("Ann Author/Spoken")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try M.makeSilentMP3(seconds: 9).write(to: folder.appendingPathComponent("1.mp3"))
        try M.makeAAC(at: folder.appendingPathComponent("2.m4a"), seconds: 2)
        let mixed = [BookFile(path: "Ann Author/Spoken/1.mp3", format: .mp3, role: .audio, position: 0),
                     BookFile(path: "Ann Author/Spoken/2.m4a", format: .m4a, role: .audio, position: 1)]
        let other = try #require(try f.store.insert([(VoxCarrelCore.Book(metadata: F.meta("Spoken", "Ann Author")), mixed)]).first?.id)
        let refused = try f.service.reencodePlan(bookId: other)
        #expect(refused.files.isEmpty && refused.refused.map(\.1) == ["MP3 books are not re-encoded"])
        let report = try await reencode(f, other)
        #expect(report.reencoded.isEmpty && report.refused.map(\.1) == ["MP3 books are not re-encoded"])
    }

    /// One file is refused, and the other that was re-encoded is recorded all the same.
    @Test func AM28e_whatWasDoneIsRecordedWhateverWasRefused() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050, 22_050, 44_100, 44_100])
        let files = try urls(f, id), before = try files.map(sha), sent = trashing(f)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: files[1].path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: files[1].path) }
        let report = try await reencode(f, id)
        let now = try rows(f, id)
        #expect(report.reencoded == [now[2].id] && report.refused.map(\.0) == [now[1].id])
        #expect(report.refused.first?.1.contains("locked") == true && report.refused.first?.1.contains("BookMend") == false)
        #expect(try sha(files[1]) == before[1] && sent.urls.count == 1)
        #expect(now[2].contentPrint == Content.of(files[2]) && now[2].earlierPrints.count == 1)
    }

    @Test func AM28f_aBookKeptOutsideIsRefused() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050])
        let before = try urls(f, id).map(sha)
        try f.store.setKeptOutside(true, bookIds: [id])
        #expect(try f.service.reencodePlan(bookId: id).refused.map(\.1) == [MendReason.keptOutside, MendReason.keptOutside])
        let report = try await reencode(f, id)
        #expect(report.reencoded.isEmpty && report.refused.map(\.1) == [MendReason.keptOutside, MendReason.keptOutside])
        #expect(try urls(f, id).map(sha) == before)
        // Nor one whose files a link leads out to.
        try f.store.setKeptOutside(false, bookIds: [id])
        let folder = f.lib("Ann Author/Mixed"), away = f.base.appendingPathComponent("Elsewhere")
        try FileManager.default.moveItem(at: folder, to: away)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: away)
        #expect(try await reencode(f, id).refused.map(\.1) == [MendReason.keptOutside, MendReason.keptOutside])
        #expect(try urls(f, id).map(sha) == before)
    }

    /// A file that was another one before it was re-encoded is still one that changed.
    @Test func AM28g_reencodingDoesNotHideAnEarlierChange() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], print = try rows(f, id)[2].contentPrint
        _ = trashing(f)
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 3, sampleRate: 22_050)
        #expect(try await reencode(f, id).reencoded.count == 1)
        #expect(try rows(f, id)[2].contentPrint == print)
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.changed])
    }

    @Test func AM28h_aPartThatCannotBeReadNowStopsItBeforeAnyChange() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id), before = try files.map(sha), known = try rows(f, id)
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: files[1].path) }
        try set(0)
        defer { try? set(0o644) }
        let thrown = await #expect(throws: CocoaError.self) { try await reencode(f, id) }
        #expect(thrown?.localizedDescription.contains("2.m4a") == true)
        try set(0o644)
        #expect(try files.map(sha) == before && rows(f, id) == known && originals(f).isEmpty)
    }

    @Test func AM28i_whyAFileWasNotReencodedIsSaidInPlainWords() {
        let plain = AudioFaults.plainReencodeRefusal
        #expect(plain("MP3 books are not re-encoded") == "MP3 books are not re-encoded")
        #expect(plain("the chapters cannot be written") == "the chapters cannot be written")
        #expect(!plain("the rest of the book is not AAC-LC, so no part is re-encoded to it").contains("AAC-LC"))
        let left = plain("the new file could not take the original's name (POSIXError 5), and the copy of the original at /a/b could not be removed")
        #expect(left.contains("a copy of the file as it was is left beside it") && !left.contains("POSIX"))
        #expect(plain("AAC at 8000 Hz with 2 channels cannot be written") == "it could not be re-encoded")
    }

    @Test func AM29_anotherBooksFileInTheFolderIsNotReencoded() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let other = try parts(f, [22_050], from: 4)
        let file = try url(f, other), before = try sha(file), row = try row(f, other)
        _ = trashing(f)
        #expect(try await reencode(f, id).reencoded.count == 1)
        #expect(try sha(file) == before && rate(file) == 22_050 && self.row(f, other) == row)
    }

    @Test func AM30_reencodingForgetsTheUndoOfThatBook() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        _ = trashing(f)
        try M.moveIndexToEnd(try urls(f, id)[2])
        let third = try #require(try rows(f, id)[2].id)
        #expect(try f.service.mendAudio(fileIds: [third], kinds: [.index]).mended.count == 1)
        // A later operation on another book stays.
        let other = try heardBook(f, "Other")
        try retitle(f, other, "Another")
        let label = try f.service.undoLabel()
        #expect(try f.service.undoLabels().contains("Mend 1 file") && !kept(f, ".bookmend-undo.json").isEmpty)
        #expect(try await reencode(f, id).reencoded.count == 1)
        #expect(try !f.service.undoLabels().contains("Mend 1 file") && f.service.undoLabel() == label)
        #expect(kept(f, ".bookmend-undo.json").isEmpty)
    }

    /// The names are those the engine and the system really use.
    @Test func AM53d_theNamesOfAReencodeAtWorkAreKnown() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050], seconds: [300, 200])
        let folder = try urls(f, id)[1].deletingLastPathComponent()
        _ = trashing(f)
        func working() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".") }
        }
        final class Seen { var names: [String] = [] }
        let seen = Seen()
        _ = try await reencode(f, id, when: {
            seen.names = working()
            return seen.names.contains { $0.contains(".sb-") }
        }) {}
        #expect(seen.names.contains(where: LibraryService.isBookMendWriterFile))
        #expect(seen.names.allSatisfy { LibraryService.isBookMendCopy($0) || LibraryService.isBookMendWriterFile($0) }, "\(seen.names)")
    }

    // MARK: Changed while it is re-encoded

    struct TooLate: Error {}

    /// Re-encodes a book, and does `change` from another thread as soon as `when` holds. The
    /// catalogue is not written before that is done.
    func reencode(_ f: F, _ id: Int64, when: @escaping () -> Bool, _ change: @escaping () throws -> Void) async throws -> ReencodeReport {
        let done = DispatchSemaphore(value: 0)
        f.service.afterReencode = { if done.wait(timeout: .now() + 100) == .timedOut { throw TooLate() } }
        async let report = reencode(f, id)
        async let changed: Void = onThread {
            defer { done.signal() }
            let end = Date(timeIntervalSinceNow: 100)
            while !when() {
                guard Date() < end else { throw TooLate() }
                usleep(500)
            }
            try change()
        }
        let (made, _) = try await (report, changed)
        return made
    }

    /// Whether BookMend is at work on a file of the folder: it has read the sound's index by then.
    func isEncoding(in folder: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0.hasPrefix(".bookmend-") }
    }

    @Test func AM28j_aFileWhoseTagsAreEditedMeanwhileIsPutBack() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050], seconds: [1200, 1000])
        // Filed under its title, so that the edit moves nothing.
        try retitle(f, id, "Settled")
        let file = try urls(f, id)[1], first = try rows(f, id)[1].contentPrint, sent = trashing(f), other = try reopened(f)
        var edited: String?
        let report = try await reencode(f, id, when: { isEncoding(in: file.deletingLastPathComponent()) }) {
            var edit = BookEdit(book: try #require(try other.store.book(id: id)))
            edit.metadata.publisher = "Edited"
            guard case .saved? = try other.save([edit]).first else { throw CocoaError(.fileWriteUnknown) }
            edited = try sha(file)
        }
        let now = try rows(f, id)[1]
        #expect(report.reencoded.isEmpty && report.keptAt.isEmpty)
        #expect(report.refused.map(\.0) == [now.id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        // The file that was edited is the one that is there.
        #expect(try sha(file) == #require(edited) && rate(file) == 22_050)
        #expect(sent.urls.isEmpty && originals(f).isEmpty)
        #expect(now.contentPrint == first && now.earlierPrints.isEmpty)
        try f.service.checkFiles()
        let found = try faults(f, id)
        #expect(found.contains(.mixedFormats) && !found.contains(.changed), "\(found)")
    }

    /// As after a mend of its sound: the catalogue knows the new file too.
    @Test func AM28k_aFileReplacedMeanwhileIsPutBackAndTheOthersAreRecorded() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050, 22_050], seconds: [600, 200, 5])
        let files = try urls(f, id), sent = trashing(f), other = try reopened(f)
        let new = f.base.appendingPathComponent("new.m4a")
        try M.makeAAC(at: new, seconds: 201, sampleRate: 22_050)
        let hash = try sha(new), print = try #require(Content.of(new)), row = try #require(try rows(f, id)[1].id)
        let report = try await reencode(f, id, when: { isEncoding(in: files[1].deletingLastPathComponent()) }) {
            _ = try FileManager.default.replaceItemAt(files[1], withItemAt: new)
            try other.store.replacePrint(ofFile: row, with: print)
        }
        let now = try rows(f, id)
        #expect(report.reencoded == [now[2].id] && report.keptAt.isEmpty)
        #expect(report.refused.map(\.0) == [now[1].id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        #expect(try sha(files[1]) == hash && now[1].contentPrint == print)
        #expect(sent.urls.map(\.lastPathComponent) == ["3.before-bookmend.m4a"] && originals(f).isEmpty)
        #expect(try rate(files[2]) == 44_100 && now[2].contentPrint == Content.of(files[2]))
        try f.service.checkFiles()
        let found = try faults(f, id)
        #expect(found.contains(.mixedFormats) && !found.contains(.changed), "\(found)")
    }

    /// The file edited meanwhile cannot take its name again: it stays, and is told of.
    @Test func AM28l_aFileThatCannotBePutBackStaysAndIsToldOf() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050, 22_050], seconds: [600, 5, 200])
        let files = try urls(f, id), kept = Reencode.keptURL(for: files[1]), sent = trashing(f)
        let before = try rows(f, id)[1].contentPrint
        // Part 2 is done. Its original is written to, and something that is no file of sound
        // has taken the place of the new one.
        let report = try await reencode(f, id, when: { isOnToTheNext(after: files[1]) }) {
            try lengthen(kept)
            try FileManager.default.removeItem(at: files[1])
            try FileManager.default.createDirectory(at: files[1], withIntermediateDirectories: true)
        }
        let now = try rows(f, id)
        #expect(report.reencoded == [now[2].id] && report.keptAt.map(\.lastPathComponent) == ["2.changed.before-bookmend.m4a"])
        #expect(report.refused.map(\.0) == [now[1].id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        #expect(!exists(kept) && exists(setAside(files[1])) && sent.urls.map(\.lastPathComponent) == ["3.before-bookmend.m4a"])
        #expect(now[1].contentPrint == before && now[1].earlierPrints.isEmpty)
    }

    /// The new file is gone by the time the catalogue is to be written, as when another copy of
    /// VoxCarrel is in the middle of moving it: nothing is recorded of a file that is not there.
    @Test func AM28n_aFileThatIsNotThereAfterwardsIsNotRecorded() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id), known = try rows(f, id), before = try sha(files[2]), sent = trashing(f)
        f.service.afterReencode = { try FileManager.default.moveItem(at: files[2], to: f.base.appendingPathComponent("elsewhere.m4a")) }
        let report = try await reencode(f, id)
        #expect(report.reencoded.isEmpty && report.refused.map(\.0) == [known[2].id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        #expect(try report.keptAt.map(\.lastPathComponent) == ["3.before-bookmend.m4a"] && sha(Reencode.keptURL(for: files[2])) == before)
        #expect(try rows(f, id) == known && sent.urls.isEmpty)
    }

    /// Whether the new file has taken the place of the one at `url`.
    func swapped(_ url: URL) -> Bool {
        guard let kept = QuickFileStamp(of: Reencode.keptURL(for: url)), let now = QuickFileStamp(of: url) else { return false }
        return kept != now
    }

    /// Whether the new file is in place and BookMend is at work on another: what is changed
    /// from here on is changed after the swap was noted.
    func isOnToTheNext(after url: URL) -> Bool { swapped(url) && isEncoding(in: url.deletingLastPathComponent()) }

    /// Writes to the end of a file as it is, its sound left alone.
    func lengthen(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0, 0, 0, 8] + Array("free".utf8)))
    }

    /// The name of an original that stays beside a file the re-encode did not make.
    func setAside(_ url: URL) -> URL {
        Reencode.keptURL(for: url.deletingPathExtension().appendingPathExtension("changed").appendingPathExtension(url.pathExtension))
    }

    /// Puts another file of sound at `url`, and gives its hash.
    func replace(_ f: F, _ url: URL, seconds: Double = 9) throws -> String {
        let new = f.base.appendingPathComponent("another.m4a")
        try M.makeAAC(at: new, seconds: seconds)
        let hash = try sha(new)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: new)
        return hash
    }

    /// The part was edited, re-encoded, and replaced again before the last part was done.
    @Test func AM28q_aFileReplacedAfterItsSwapIsNeverOverwritten() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050, 22_050], seconds: [600, 5, 300])
        let files = try urls(f, id), kept = Reencode.keptURL(for: files[1]), sent = trashing(f)
        var hash: String?
        let report = try await reencode(f, id, when: { isOnToTheNext(after: files[1]) }) {
            try lengthen(kept)
            hash = try replace(f, files[1])
        }
        let now = try rows(f, id)
        #expect(try sha(files[1]) == #require(hash))
        #expect(report.reencoded == [now[2].id] && report.keptAt.map(\.lastPathComponent) == ["2.changed.before-bookmend.m4a"])
        #expect(report.refused.map(\.0) == [now[1].id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        #expect(!exists(kept) && exists(setAside(files[1])) && sent.urls.map(\.lastPathComponent) == ["3.before-bookmend.m4a"])
    }

    /// Nothing but the replacement: it is not the re-encoded file, and the original is the only
    /// copy of its sound. The same when the original itself was put back, as a sync program does.
    @Test(arguments: ["another", "the original"]) func AM28r_aFileReplacedAfterItsSwapIsNotRecorded(by what: String) async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], before = try sha(file), known = try rows(f, id), sent = trashing(f)
        let first = f.base.appendingPathComponent("first.m4a")
        try FileManager.default.copyItem(at: file, to: first)
        var hash: String?
        f.service.afterReencode = {
            if what == "another" {
                hash = try replace(f, file)
            } else {
                _ = try FileManager.default.replaceItemAt(file, withItemAt: first)
                hash = before
            }
        }
        let report = try await reencode(f, id)
        #expect(try sha(file) == #require(hash))
        #expect(report.reencoded.isEmpty && report.refused.map(\.0) == [known[2].id] && report.refused.map(\.1) == [MendReason.keepsChanging])
        #expect(try report.keptAt.map(\.lastPathComponent) == ["3.changed.before-bookmend.m4a"] && sha(setAside(file)) == before)
        #expect(try rows(f, id) == known && sent.urls.isEmpty)
        // Nor does the next start take it for the re-encoded one.
        let check = try reopened(f).reconcile()
        #expect(check.reencodesRecorded == 0 && check.untrackedFiles.isEmpty)
        #expect(check.reencodeOriginals.map(\.lastPathComponent) == ["3.changed.before-bookmend.m4a"])
        #expect(try rows(f, id) == known)
        try f.service.checkFiles()
        #expect(try faults(f, id).contains(.changed) == (what == "another"))
    }

    /// The name an original would be set aside under is another file's: neither is overwritten.
    @Test func AM28w_anOriginalIsNotSetAsideOverAnother() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], before = try sha(file), sent = trashing(f)
        try Data("an earlier one".utf8).write(to: setAside(file))
        f.service.afterReencode = { _ = try replace(f, file) }
        let report = try await reencode(f, id)
        #expect(report.reencoded.isEmpty && report.keptAt.map(\.lastPathComponent) == ["3.before-bookmend.m4a"])
        #expect(try sha(Reencode.keptURL(for: file)) == before && Data(contentsOf: setAside(file)) == Data("an earlier one".utf8))
        #expect(sent.urls.isEmpty)
    }

    /// Changed while it was encoded, and not to be put back, as its row is elsewhere by then.
    @Test func AM28x_aChangedFileThatCannotBePutBackIsSetAside() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050], seconds: [600, 300])
        let file = try urls(f, id)[1], other = try reopened(f), sent = trashing(f)
        var edited: String?
        let report = try await reencode(f, id, when: { isEncoding(in: file.deletingLastPathComponent()) }) {
            var files = try other.store.files(bookId: id)
            files[1].path = "Ann Author/Mixed/9.m4a"
            try other.store.replaceFiles(bookId: id, files: files)
            try lengthen(file)
            edited = try sha(file)
        }
        #expect(report.reencoded.isEmpty && report.refused.map(\.1) == [MendReason.keepsChanging] && sent.urls.isEmpty)
        #expect(report.keptAt.map(\.lastPathComponent) == ["2.changed.before-bookmend.m4a"])
        #expect(try sha(setAside(file)) == #require(edited) && rate(file) == 44_100)
    }

    /// A program that had the file open since before its swap wrote to it later.
    @Test func AM28y_anOriginalWrittenToAfterItsSwapIsNotTrashed() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], kept = Reencode.keptURL(for: file), sent = trashing(f)
        f.service.afterReencode = { try lengthen(kept) }
        let report = try await reencode(f, id)
        #expect(try report.reencoded == [#require(try rows(f, id)[2].id)] && report.refused.isEmpty)
        #expect(sent.urls.isEmpty && exists(kept) && report.keptAt.map(\.lastPathComponent) == ["3.before-bookmend.m4a"])
    }

    /// Only its tags: its sound is the re-encode's, so it is recorded, and they stay.
    @Test func AM28s_aFileTaggedAfterItsSwapIsRecordedAsItIs() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        try retitle(f, id, "Settled")
        let file = try urls(f, id)[2], sent = trashing(f), other = try reopened(f)
        var edited: String?
        f.service.afterReencode = {
            var edit = BookEdit(book: try #require(try other.store.book(id: id)))
            edit.metadata.publisher = "Edited"
            guard case .saved? = try other.save([edit]).first else { throw CocoaError(.fileWriteUnknown) }
            edited = try sha(file)
        }
        let report = try await reencode(f, id), now = try rows(f, id)
        #expect(report.reencoded == [now[2].id] && report.refused.isEmpty && report.keptAt.isEmpty)
        #expect(try sha(file) == #require(edited) && now[2].contentPrint == Content.of(file))
        #expect(sent.urls.count == 1 && originals(f).isEmpty)
    }

    /// A refusal is said whatever became of the file's row: by the row at its path, or, when it
    /// is the book's no longer, by the one it had.
    @Test(arguments: ["print", "gone"]) func AM28t_aRefusalIsNeverDropped(what: String) async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050, 22_050, 44_100, 44_100])
        let files = try urls(f, id), old = try #require(try rows(f, id)[1].id)
        _ = trashing(f)
        // In the way of part 2, which is refused.
        try Data("x".utf8).write(to: Reencode.keptURL(for: files[1]))
        f.service.afterReencode = {
            if what == "print" {
                try f.store.setContentPrint("m4b:1:1:another", forFile: old)
            } else {
                var left = try rows(f, id)
                left.remove(at: 1)
                try f.store.replaceFiles(bookId: id, files: left)
            }
        }
        let report = try await reencode(f, id), now = try rows(f, id)
        #expect(report.reencoded.count == 1 && report.refused.count == 1)
        #expect(report.refused.first?.0 == (what == "print" ? now[1].id : old))
        #expect(report.refused.first?.1.contains("beside") == true)
    }

    /// The part the others were made like is another by the time they are done.
    @Test func AM28u_aPartThatStillDiffersIsSaidTo() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050], seconds: [600, 300])
        let files = try urls(f, id), new = f.base.appendingPathComponent("new.m4a"), sent = trashing(f)
        try M.makeAAC(at: new, seconds: 600, sampleRate: 48_000)
        let report = try await reencode(f, id, when: { isEncoding(in: files[0].deletingLastPathComponent()) }) {
            _ = try FileManager.default.replaceItemAt(files[0], withItemAt: new)
        }
        let now = try rows(f, id)
        #expect(report.reencoded == [now[1].id] && sent.urls.count == 1)
        #expect(report.refused.map(\.0) == [now[1].id] && report.refused.map(\.1) == [AudioFaults.stillDiffers])
    }

    /// The first part is no sound that can be read: the others are made like the next.
    @Test func AM28v_aPartThatIsNoSoundIsPassedOver() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050], seconds: [6, 5, 3])
        let files = try urls(f, id)
        _ = trashing(f)
        try Data("no sound at all".utf8).write(to: files[0])
        let report = try await reencode(f, id), now = try rows(f, id)
        #expect(report.reencoded == [now[2].id] && report.refused.isEmpty)
        #expect(try rate(files[2]) == 44_100)
    }

    @Test func AM28m_aBookMovedBetweenTwoPartsIsRecordedWhereItIsNow() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 22_050, 22_050], seconds: [1300, 5, 1200])
        let files = try urls(f, id), before = try rows(f, id), hash = try sha(files[1]), sent = trashing(f), other = try reopened(f)
        let report = try await reencode(f, id, when: { isOnToTheNext(after: files[1]) }) {
            var edit = BookEdit(book: try #require(try other.store.book(id: id)))
            edit.metadata.title = "Moved"
            guard case .saved? = try other.save([edit]).first else { throw CocoaError(.fileWriteUnknown) }
        }
        let now = try rows(f, id), moved = try urls(f, id)
        #expect(moved[1].path != files[1].path && moved.allSatisfy(exists))
        // Part 2 was done before the move and part 3 was not: only what was recorded is listed,
        // under the rows there are now.
        #expect(report.reencoded == [now[1].id] && report.refused.map(\.0) == [now[2].id])
        #expect(now[1].contentPrint == Content.of(moved[1]) && now[1].earlierPrints == [before[1].contentPrint])
        #expect(now[2].contentPrint == before[2].contentPrint && now[2].earlierPrints.isEmpty)
        #expect(report.keptAt.isEmpty && originals(f).isEmpty && sent.urls.map(\.lastPathComponent) == ["2.before-bookmend.m4a"])
        #expect(try sha(trash(f).appendingPathComponent("2.before-bookmend.m4a")) == hash)
        #expect(!exists(files[1].deletingLastPathComponent()))
        // Nothing is "changed" for good.
        let check = try f.service.reconcile()
        #expect(check.booksWithMissingFiles.isEmpty && check.reencodeOriginals.isEmpty)
        try f.service.checkFiles()
        #expect(try !faults(f, id).contains(.changed))
    }

    // MARK: The originals

    @Test func AM58_anOriginalPutBackByHandIsNotReportedChanged() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], first = try rows(f, id)[2].contentPrint
        _ = trashing(f)
        _ = try await reencode(f, id)
        try f.service.checkFiles()
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: trash(f).appendingPathComponent("3.before-bookmend.m4a"), to: file)
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.mixedFormats])
        #expect(try rows(f, id)[2].contentPrint == first)
        // And it can be re-encoded once more.
        #expect(try await reencode(f, id).reencoded.count == 1)
        #expect(try f.service.checkFiles(again: true).booksWithFaults.isEmpty)
    }

    /// A file put back by hand, and mended before any check has met it.
    @Test func AM58b_aMendOfAFilePutBackIsNotAChangeEither() throws {
        let f = try F()
        let id = try book(f) { try chapters($0) }
        let file = try url(f, id), before = try sha(file)
        try f.store.replacePrint(ofFile: try fileId(f, id), with: "the file made from it")
        #expect(try mend(f, [id], [.chapters]).mended.count == 1)
        try f.service.checkFiles(again: true)
        #expect(try faults(f, id).isEmpty && row(f, id).contentPrint == Content.of(file))
        _ = try f.service.undoLast()
        try f.service.checkFiles()
        #expect(try sha(file) == before && !faults(f, id).contains(.changed))
    }

    @Test(arguments: [false, true]) func AM54_anOriginalTheTrashWouldNotTakeIsSaidAndNotTakenIn(noTrash: Bool) async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id), before = try sha(files[2])
        f.service.trashItem = { _ in throw noTrash ? CocoaError(.featureUnsupported) : CocoaError(.fileWriteNoPermission) }
        let report = try await reencode(f, id)
        let kept = files[2].deletingLastPathComponent().appendingPathComponent("3.before-bookmend.m4a")
        #expect(report.reencoded.count == 1 && report.keptAt.map(\.standardizedFileURL.path) == [kept.standardizedFileURL.path])
        #expect(try sha(kept) == before)
        // It is no book, and no part of one.
        let known = try rows(f, id)
        let check = try f.service.reconcile()
        #expect(check.untrackedFiles.isEmpty && check.reencodeOriginals.map(\.lastPathComponent) == [kept.lastPathComponent])
        #expect(try rows(f, id) == known && f.service.checkFiles().booksWithFaults.isEmpty)
        #expect(try sha(kept) == before)
    }

    @Test func AM54b_aScanPassesOverAnOriginalLeftBehind() throws {
        let f = try F()
        let folder = f.inbox.appendingPathComponent("Discs")
        for disc in ["CD 1", "CD 2"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(disc), withIntermediateDirectories: true)
            for number in 1...2 { try M.makeAAC(at: folder.appendingPathComponent("\(disc)/\(number).m4a"), seconds: 1) }
        }
        let left = folder.appendingPathComponent("CD 1/1.before-bookmend.m4a")
        try M.makeAAC(at: left, seconds: 1)
        let scan = BookScanner().scan([folder])
        #expect(scan.candidates.map { $0.files.count + $0.copies.count } == [4] && scan.skipped.map(\.lastPathComponent) == [left.lastPathComponent])
        #expect(BookScanner().scan([left]).candidates.isEmpty)
        let found = [left, folder.appendingPathComponent("CD 1/1.m4a")]
        #expect(BookScanner().scan(files: found, under: f.inbox).candidates.flatMap(\.files).map(\.url.lastPathComponent) == ["1.m4a"])
    }

    /// The original is the only copy of its sound where the new file is not at its name.
    @Test(arguments: ["gone", "another"]) func AM54c_theOriginalStaysWhereTheNewFileIsNotAtItsName(how: String) async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], before = try sha(file), sent = trashing(f)
        f.service.beforeCommit = {
            try FileManager.default.removeItem(at: file)
            if how == "another" { try Data("something else".utf8).write(to: file) }
        }
        let report = try await reencode(f, id)
        #expect(sent.urls.isEmpty && report.keptAt.count == 1)
        #expect(try sha(try #require(report.keptAt.first)) == before)
    }

    // MARK: Cut short

    @Test func AM67_aReencodeThatCannotBeRecordedIsPutBack() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 44_100, 22_050, 22_050], seconds: [5, 6, 7, 2, 3])
        let files = try urls(f, id), before = try files.map(sha), known = try rows(f, id), sent = trashing(f)
        f.service.beforeCommit = { throw Boom() }
        await #expect(throws: Boom.self) { try await reencode(f, id) }
        #expect(try files.map(sha) == before && rows(f, id) == known)
        #expect(originals(f).isEmpty && sent.urls.isEmpty)
    }

    /// The catalogue cannot be written, and one of the files was replaced after its swap.
    @Test func AM67h_aFileReplacedBeforeAFailedWriteIsNotOverwritten() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 44_100, 22_050, 22_050], seconds: [6, 5, 4, 3, 2])
        let files = try urls(f, id), before = try files.map(sha), known = try rows(f, id), sent = trashing(f)
        var hash: String?
        f.service.afterReencode = { hash = try replace(f, files[4]) }
        f.service.beforeCommit = { throw Boom() }
        let thrown = await #expect(throws: LibraryError.self) { try await reencode(f, id) }
        guard case .rollbackIncomplete(_, let stranded)? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(stranded.count == 1 && stranded[0].contains("5.changed.before-bookmend.m4a") && stranded[0].contains("changed"))
        #expect(try sha(files[4]) == #require(hash) && sha(setAside(files[4])) == before[4])
        // The other is put back.
        #expect(try files.prefix(4).map(sha) == Array(before.prefix(4)) && rows(f, id) == known && sent.urls.isEmpty)
        let next = try reopened(f), check = try next.reconcile()
        #expect(check.reencodesRecorded == 0 && check.reencodeOriginals.map(\.lastPathComponent) == ["5.changed.before-bookmend.m4a"])
        #expect(try rows(f, id) == known)
        try next.checkFiles()
        #expect(try faults(f, id).contains(.changed))
    }

    /// Only tagged since its swap: the re-encode made it, so the next start still records it.
    @Test func AM67i_aFileTaggedBeforeAFailedWriteIsRecordedAtTheNextStart() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        try retitle(f, id, "Settled")
        let file = try urls(f, id)[2], other = try reopened(f)
        f.service.afterReencode = {
            var edit = BookEdit(book: try #require(try other.store.book(id: id)))
            edit.metadata.publisher = "Edited"
            guard case .saved? = try other.save([edit]).first else { throw CocoaError(.fileWriteUnknown) }
        }
        f.service.beforeCommit = { throw Boom() }
        await #expect(throws: LibraryError.self) { try await reencode(f, id) }
        #expect(exists(Reencode.keptURL(for: file)) && !exists(setAside(file)))
        #expect(try reopened(f).reconcile().reencodesRecorded == 1)
        #expect(try rows(f, id)[2].contentPrint == Content.of(file))
    }

    @Test func AM67b_anOriginalThatCannotBePutBackIsNamed() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], before = try sha(file), sent = trashing(f)
        f.service.beforeCommit = {
            try Data("something else".utf8).write(to: file)
            throw Boom()
        }
        let thrown = await #expect(throws: LibraryError.self) { try await reencode(f, id) }
        guard case .rollbackIncomplete(_, let stranded)? = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(stranded.count == 1 && stranded[0].contains("3.changed.before-bookmend.m4a"))
        #expect(try sha(file.deletingLastPathComponent().appendingPathComponent("3.changed.before-bookmend.m4a")) == before && sent.urls.isEmpty)
        #expect(try Data(contentsOf: file) == Data("something else".utf8))
    }

    /// The app stops once the engine has put the new file in place: the original is beside
    /// it, and the catalogue knows nothing of it.
    @Test func AM67c_aReencodeCutShortIsRecordedAtTheNextStart() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id), before = try sha(files[2]), first = try rows(f, id)[2].contentPrint
        try f.service.checkFiles()
        try f.service.listenThrough(bookId: id)
        let listens = try rows(f, id).map { $0.checked?.listen }
        try await onThread { _ = try Mender.reencodeParts(of: BookMend.Book(root: files[0].deletingLastPathComponent(), files: files)) }
        let new = try sha(files[2])

        let next = try reopened(f)
        for _ in 1...2 {
            let report = try next.reconcile()
            #expect(report.reencodeOriginals.map(\.lastPathComponent) == ["3.before-bookmend.m4a"])
            #expect(report.untrackedFiles.isEmpty && report.booksWithMissingFiles.isEmpty && report.mendProblem == nil)
        }
        let now = try rows(f, id)
        #expect(now[2].contentPrint == Content.of(files[2]) && now[2].earlierPrints == [first] && now[2].checked == nil)
        #expect(now[0].checked?.listen == listens[0] && now[1].checked?.listen == listens[1])
        #expect(try next.checkFiles().booksWithFaults.isEmpty)
        // Neither file was touched.
        #expect(try sha(files[2]) == new && sha(files[2].deletingLastPathComponent().appendingPathComponent("3.before-bookmend.m4a")) == before)
        #expect(trashed(f).isEmpty)
    }

    /// Where there is no Trash the originals stay for good: they are not read through at every start.
    @Test func AM67f_anOriginalOfAReencodeThatIsRecordedIsNotReadThroughAgain() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let files = try urls(f, id)
        try await onThread { _ = try Mender.reencodeParts(of: BookMend.Book(root: files[0].deletingLastPathComponent(), files: files)) }
        final class Reads { var counts: [Int] = [] }
        func start() throws -> (recorded: Int, sound: Int) {
            let reads = Reads()
            let report = try Content.$willRead.withValue({ _, count in reads.counts.append(count) }) { try reopened(f).reconcile() }
            #expect(report.reencodeOriginals.count == 1 && !reads.counts.isEmpty)
            // The heads of boxes are 8 or 16 bytes.
            return (report.reencodesRecorded, reads.counts.filter { $0 > 16 }.count)
        }
        let first = try start(), known = try rows(f, id), second = try start()
        #expect(first.recorded == 1 && first.sound > 0)
        #expect(second.recorded == 0 && second.sound == 0)
        #expect(try rows(f, id) == known && known[2].contentPrint == Content.of(files[2]))
    }

    /// Stopped between the original's second name and the swap, or while it was copied: the
    /// file at its name is the one the catalogue knows.
    @Test(arguments: [1.0, 0.5]) func AM67d_aSecondNameOrPartOfACopyChangesNothingInTheCatalogue(share: Double) async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2], bytes = try Data(contentsOf: file), known = try rows(f, id)
        let kept = file.deletingLastPathComponent().appendingPathComponent("3.before-bookmend.m4a")
        try bytes.prefix(Int(Double(bytes.count) * share)).write(to: kept)
        #expect(try reopened(f).reconcile().reencodeOriginals.count == 1)
        #expect(try rows(f, id) == known && Data(contentsOf: file) == bytes && exists(kept))
        // It is in the way of another go, which says so.
        let report = try await reencode(f, id)
        #expect(report.reencoded.isEmpty && report.refused.count == 1 && report.refused[0].1.contains("beside"))
    }

    /// An original that was left once its re-encode was recorded says nothing of a file that
    /// is changed later.
    @Test func AM67e_aLaterChangeIsNotTakenForAReencode() async throws {
        let f = try F()
        let id = try parts(f, [44_100, 44_100, 22_050])
        let file = try urls(f, id)[2]
        f.service.trashItem = { _ in throw CocoaError(.featureUnsupported) }
        _ = try await reencode(f, id)
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 6)
        let known = try rows(f, id)
        #expect(try f.service.reconcile().reencodeOriginals.count == 1)
        #expect(try rows(f, id) == known)
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.changed])
    }
}

private extension LibraryFixture {
    func importNewFile(_ url: URL, into id: Int64) throws -> Int64 {
        let result = try service.importItems(
            [ImportItem(candidate: candidate([url], Self.meta("x", "y")), target: .existing(bookId: id))], options: ImportOptions(mode: .move))
        return try importedId(try #require(result.outcomes.first))
    }
}
