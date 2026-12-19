import BookMend
import CTagBridge
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Check Files with BookMend's quick check and its check of a book's parts.
@Suite struct AudioFileCheckBookMendTests {
    typealias F = LibraryFixture
    typealias M = MediaFixtures

    func setTrack(_ number: String, in url: URL) throws {
        let changes = CTBChanges()
        changes.setItems = ["trkn": [number]]
        try CTBTagFile.writeMP4(atPath: url.path, changes: changes)
    }

    /// A book whose files are in the library as they are, so that no import numbers them.
    @discardableResult
    func shelve(_ f: F, _ title: String, _ paths: [String]) throws -> Int64 {
        let files = paths.enumerated().map { index, path in
            BookFile(path: path, format: FileFormat(url: URL(fileURLWithPath: path))!, role: .audio, position: index)
        }
        let book = VoxCarrelCore.Book(metadata: BookMetadata(title: title, authors: ["An Author"]))
        return try #require(try f.store.insert([(book, files)]).first?.id)
    }

    func makeM4A(_ f: F, _ path: String, track: String? = nil, seconds: Double = 1) throws {
        let url = f.lib(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try M.makeAAC(at: url, seconds: seconds)
        if let track { try setTrack(track, in: url) }
    }

    /// Three parts of different lengths, numbered as given.
    func book(_ f: F, tracks: [String]) throws -> Int64 {
        let paths = tracks.indices.map { "An Author/Parts/Part \($0 + 1).m4a" }
        for (index, path) in paths.enumerated() {
            try makeM4A(f, path, track: tracks[index], seconds: 1 + Double(index) / 2)
        }
        return try shelve(f, "Parts", paths)
    }

    // MARK: One file

    @Test func AM5_anIndexAtTheEndIsFound() throws {
        let url = try makeTempDir().appendingPathComponent("a.m4b")
        try M.makeAAC(at: url, seconds: 3)
        #expect(try AudioFileCheck.findings(for: url, aloneInBook: true, arrivedWith: nil) == [])
        try M.moveIndexToEnd(url)
        #expect(try MP4Audio(url).indexAtEnd)
        #expect(try AudioFileCheck.findings(for: url, aloneInBook: true, arrivedWith: nil).contains(FileFinding(.indexAtEnd)))
    }

    @Test func AM6_anMP3HasNoIndexOrLengthFinding() throws {
        let url = try makeTempDir().appendingPathComponent("a.mp3")
        try M.makeSilentMP3(seconds: 3).write(to: url)
        #expect(try AudioFileCheck.findings(for: url, aloneInBook: true, arrivedWith: nil) == [])
    }

    @Test func AM9_changedIsStillFoundBesideAStructureFault() throws {
        let url = try makeTempDir().appendingPathComponent("a.m4b")
        try M.makeAAC(at: url, seconds: 3)
        let print = try #require(ContentPrint.of(url))
        try FileManager.default.removeItem(at: url)
        try M.makeAAC(at: url, seconds: 4)
        try M.moveIndexToEnd(url)
        let found = try AudioFileCheck.findings(for: url, aloneInBook: true, arrivedWith: print)
        #expect(found == [FileFinding(.indexAtEnd), FileFinding(.changed)])
    }

    @Test func AM9b_aFileThatCannotBeOpenedNowIsNotCalledBad() throws {
        let gone = try makeTempDir().appendingPathComponent("gone.m4b")
        #expect(throws: (any Error).self) { try AudioFileCheck.findings(for: gone, aloneInBook: true, arrivedWith: nil) }
        #expect(throws: (any Error).self) { try AudioFaults.quick(gone) }
        // One that opens and makes no sense is left to the other readers.
        try Data(repeating: 0x41, count: 4000).write(to: gone)
        #expect(try AudioFaults.quick(gone) == [])
    }

    // MARK: Parts

    @Test func AM7_aMissingPartIsFoundFromTheTrackNumbers() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        let report = try f.service.checkFiles()
        #expect(report.read == 3 && report.booksWithFaults == [id])
        let found = try f.service.fileFindings(ofBook: id)
        #expect(found.count == 1 && found.first?.file.position == 0)
        #expect(found.first?.findings.map(\.fault) == [.partMissing])
        #expect(found.first?.findings.first?.detail?.contains("3") == true)
    }

    @Test func AM7b_aPartThatMakesNoSenseIsNotCalledMissing() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "3"])
        try Data(repeating: 0x41, count: 4000).write(to: f.lib("An Author/Parts/Part 2.m4a"))
        try f.service.checkFiles()
        #expect(try f.service.fileFindings(ofBook: id).flatMap(\.findings) == [FileFinding(.unreadable)])
    }

    @Test func AM7c_theRootAndOrderOfABookInDiscFolders() throws {
        let f = try F()
        let paths = ["A/B/CD 10/1.m4a", "A/B/CD 2/10.m4a", "A/B/CD 2/9.m4a"]
        let files = paths.map { BookFile(path: $0, format: .m4a, role: .audio, position: 0) }
        let layout = try #require(f.service.partsLayout(of: files))
        #expect(layout.root.path == f.lib("A/B").standardizedFileURL.path)
        #expect(layout.paths == ["CD 2/9.m4a", "CD 2/10.m4a", "CD 10/1.m4a"])
        #expect(layout.files.map(\.path) == [paths[2], paths[1], paths[0]])
        #expect(f.service.partsLayout(of: []) == nil)
    }

    @Test func AM8_onlyTheBooksOwnFilesAreLookedAt() throws {
        let f = try F()
        try makeM4A(f, "Flat/a.m4a", track: "1")
        try makeM4A(f, "Flat/b.m4a", track: "2", seconds: 2)
        try makeM4A(f, "Flat/y.m4a", track: "9", seconds: 3)
        try shelve(f, "Ours", ["Flat/a.m4a", "Flat/b.m4a"])
        try shelve(f, "Another", ["Flat/y.m4a"])
        let report = try f.service.checkFiles()
        #expect(report.read == 3 && report.booksWithFaults == [])
    }

    @Test func AM45_partsAreReadAgainOnlyWhenTheBooksFilesChange() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        var calls = 0
        let real = f.service.readParts
        f.service.readParts = { calls += 1; return try real($0, $1) }
        var steps: [(Int, Int, String)] = []
        try f.service.checkFiles(progress: { steps.append(($0, $1, $2)) })
        // The comparing is a step of its own, after the book's files.
        #expect(steps.map(\.0) == [0, 1, 2, 3] && steps.allSatisfy { $0.1 == 4 } && steps.last?.2 == "Parts")
        let second = try f.service.checkFiles()
        #expect(calls == 1 && second.read == 0 && second.booksWithFaults == [id])

        // The last part is removed: the two left are whole.
        var files = try f.store.files(bookId: id)
        files.removeLast()
        try f.store.replaceFiles(bookId: id, files: files)
        #expect(try f.service.checkFiles().booksWithFaults == [])
        #expect(calls == 2)
        #expect(try f.service.fileFindings(ofBook: id).isEmpty)
    }

    @Test func AM45b_findingsFollowTheFirstFileAndLeaveABookOfOne() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        try f.service.checkFiles()
        // The second file comes first.
        var files = try f.store.files(bookId: id)
        files.swapAt(0, 1)
        for index in files.indices { files[index].position = index }
        try f.store.replaceFiles(bookId: id, files: files)
        // The order by name is the same, so what was found is, but it is kept on another file.
        try f.service.checkFiles()
        var now = try f.store.files(bookId: id)
        #expect(now.map { $0.checked?.partsKey != nil } == [true, false, false])
        #expect(now.map { $0.checked?.findings.map(\.fault) } == [[.partMissing], [], []])
        // One file is left: there are no parts to speak of.
        now.removeLast(2)
        try f.store.replaceFiles(bookId: id, files: now)
        #expect(try f.service.checkFiles().booksWithFaults == [])
        let last = try f.store.files(bookId: id).first?.checked
        #expect(last?.partsKey == nil && last?.findings == [])
    }

    @Test func AM45c_aPartOutOfReachLeavesWhatWasFoundAndIsTriedAgain() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        let real = f.service.readParts
        f.service.readParts = { _, _ in throw POSIXError(.EIO) }
        #expect(try f.service.checkFiles().away == 1)
        #expect(try f.store.files(bookId: id).first?.checked?.partsKey == nil)
        f.service.readParts = real
        let report = try f.service.checkFiles()
        #expect(report.read == 0 && report.away == 0 && report.booksWithFaults == [id])
    }

    @Test func AM45d_aPassStoppedBeforeThePartsComparesThemNextTime() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        var asked = 0
        let report = try f.service.checkFiles(isCancelled: { asked += 1; return asked > 3 })
        #expect(report.stopped && report.read == 3 && report.booksWithFaults == [])
        #expect(try f.service.checkFiles().booksWithFaults == [id])
    }

    @Test func AM61_checkFilesDoesNotReadMP3PartsThrough() throws {
        let f = try F()
        let paths = (1...3).map { "An Author/MP3/\($0).mp3" }
        try FileManager.default.createDirectory(at: f.lib("An Author/MP3"), withIntermediateDirectories: true)
        for (index, path) in paths.enumerated() { try M.makeSilentMP3(seconds: Double(index + 1)).write(to: f.lib(path)) }
        let id = try shelve(f, "MP3", paths)
        var calls = 0
        f.service.readParts = { _, _ in calls += 1; return [] }
        try f.service.checkFiles()

        // As a listen leaves them.
        let files = try f.store.files(bookId: id)
        let first = try #require(files.first), firstId = try #require(first.id)
        let layout = try #require(f.service.partsLayout(of: files))
        var checked = try #require(first.checked)
        checked.setParts([FileFinding(.partMissing, "x")], key: try #require(f.service.partsKey(layout)))
        try f.store.setChecked([firstId: checked])
        #expect(try f.service.checkFiles().booksWithFaults == [id])
        #expect(try f.service.checkFiles(again: true).booksWithFaults == [id])
        #expect(try f.store.file(id: firstId)?.checked == checked)

        // A part changes: what was found may no longer be so.
        try M.makeSilentMP3(seconds: 7).write(to: f.lib(paths[2]))
        #expect(try f.service.checkFiles().booksWithFaults == [])
        let after = try f.store.file(id: firstId)?.checked
        #expect(after?.partsKey == nil && after?.findings == [] && calls == 0)
    }

    // MARK: The pass

    @Test func AM43_aStampFromBeforeIsReadAgainOnce() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("x", "y"))], F.meta("Old", "An Author"))
        let first = try f.store.files(bookId: id).first
        let file = try #require(first), fileId = try #require(file.id)
        try f.store.setChecked([fileId: FileChecked(fileAt: f.store.url(for: file), findings: [])])
        #expect(try f.service.checkFiles().read == 1)
        let second = try f.service.checkFiles()
        #expect(second.read == 0 && second.unchanged == 1)
    }

    @Test func AM44_aReadErrorIsNotStamped() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("x", "y"))], F.meta("Away", "An Author"))
        let first = try f.store.files(bookId: id).first
        let file = try #require(first), fileId = try #require(file.id)
        let before = FileChecked(size: 1, modified: 2, findings: [FileFinding(.noChapters)])
        try f.store.setChecked([fileId: before])
        f.service.checkAudio = { _, _, _, _ in throw POSIXError(.EIO) }
        let report = try f.service.checkFiles()
        #expect(report.away == 1 && report.read == 0)
        #expect(try f.store.file(id: fileId)?.checked == before)
    }

    @Test func AM47_theNewFaultsAreListedInTidy() throws {
        let f = try F()
        var ids: [FileFault: Int64] = [:]
        let faults: [FileFault] = [
            .indexAtEnd, .soundDamaged, .wrongLength, .chaptersDisagree, .chaptersBroken, .mixedFormats,
            .partMissing, .partDuplicated, .partsOrder,
        ]
        for fault in faults {
            let path = "An Author/\(fault.rawValue)/a.m4b"
            try FileManager.default.createDirectory(at: f.lib(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: f.lib(path))
            ids[fault] = try shelve(f, fault.rawValue, [path])
        }
        f.service.checkAudio = { url, _, _, _ in
            [FileFinding(FileFault(rawValue: url.deletingLastPathComponent().lastPathComponent)!)]
        }
        let report = try f.service.checkFiles()
        let tidy = try f.service.tidyFindings()
        #expect(tidy[.audioDamaged] == [try #require(ids[.soundDamaged])])
        #expect(tidy[.audioFaults] == faults.dropFirst(2).compactMap { ids[$0] }.sorted())
        let noted = try #require(ids[.indexAtEnd])
        #expect(!report.booksWithFaults.contains(noted) && report.booksWithFaults.count == faults.count - 1)
        for check in [TidyCheck.filesWillNotOpen, .filesChanged, .ebookFaults, .audioNoChapters] { #expect(tidy[check] == nil) }
    }

    /// Every file of a big library is looked at again, and none is opened: the sizes
    /// and dates say that nothing has changed.
    @Test(.timeLimit(.minutes(5)))
    func AM46_aPassOverALargeLibraryThatDidNotChangeOpensNoFile() throws {
        let f = try F()
        // Fifty thousand files are not left behind.
        defer { try? FileManager.default.removeItem(at: f.base) }
        let each = BigLibrary.filesEach
        try f.store.insert((0..<BigLibrary.books).map { index in
            let folder = "Author \(index % 800)/Title \(index)"
            try FileManager.default.createDirectory(at: f.lib(folder), withIntermediateDirectories: true)
            let files = try (0..<each).map { part in
                let path = "\(folder)/Part \(part + 1).m4a"
                try Data("x".utf8).write(to: f.lib(path))
                return BookFile(path: path, format: .m4a, role: .audio, position: part)
            }
            return (VoxCarrelCore.Book(metadata: BookMetadata(title: "Title \(index)", authors: ["An Author"])), files)
        })
        var checks = 0
        var comparisons = 0
        f.service.checkAudio = { _, _, _, _ in checks += 1; return [] }
        f.service.readParts = { _, _ in comparisons += 1; return [] }
        let count = BigLibrary.books * each
        #expect(try f.service.checkFiles().read == count)
        #expect(checks == count && comparisons == BigLibrary.books)

        checks = 0
        comparisons = 0
        var second = FileCheckReport()
        let took = try ContinuousClock().measure { second = try f.service.checkFiles() }
        #expect(second.read == 0 && second.unchanged == count)
        #expect(checks == 0 && comparisons == 0)
        // Three times what it took when this was written.
        #expect(took < .seconds(13))
    }
}
