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

    /// An earlier mend of the parts, by the bookmend command say, did not finish or left a
    /// record that makes no sense: BookMend says only that, and nothing of the parts.
    @Test(arguments: [false, true]) func AM45h_partsWithAnUnfinishedMendAreNotCountedAsCompared(again: Bool) throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        let journal = f.lib("An Author/Parts/.bookmend-parts-undo.json")
        // Compared before, and then again with the files as they were.
        if again { try f.service.checkFiles() }
        try Data("{".utf8).write(to: journal)
        for _ in 1...2 {
            #expect(try f.service.checkFiles(again: again).away == 1)
            #expect(try f.store.files(bookId: id).allSatisfy { $0.checked != nil && $0.checked?.partsKey == nil })
        }
        // What was found before stays until they can be compared.
        #expect(try f.service.fileFindings(ofBook: id).flatMap(\.findings).map(\.fault) == (again ? [.partMissing] : []))
        try FileManager.default.removeItem(at: journal)
        let report = try f.service.checkFiles()
        #expect(report.away == 0 && report.booksWithFaults == [id])
        #expect(try f.store.files(bookId: id).first?.checked?.partsKey != nil)
    }

    @Test func AM45d_aPassStoppedBeforeThePartsComparesThemNextTime() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "4"])
        var asked = 0
        let report = try f.service.checkFiles(isCancelled: { asked += 1; return asked > 3 })
        #expect(report.stopped && report.read == 3 && report.booksWithFaults == [])
        #expect(try f.service.checkFiles().booksWithFaults == [id])
    }

    /// Three MP3 parts of different lengths, numbered as given.
    func mp3Book(_ f: F, _ title: String = "MP3", tracks: [String]) throws -> Int64 {
        let paths = tracks.indices.map { "An Author/\(title)/\($0 + 1).mp3" }
        try FileManager.default.createDirectory(at: f.lib("An Author/\(title)"), withIntermediateDirectories: true)
        for (index, path) in paths.enumerated() {
            try M.makeSilentMP3(seconds: Double(index + 1)).write(to: f.lib(path))
            let changes = CTBChanges()
            changes.setItems = ["TRCK": [tracks[index]]]
            try CTBTagFile.writeMP3(atPath: f.lib(path).path, changes: changes)
        }
        return try shelve(f, title, paths)
    }

    @Test func AM61_checkFilesComparesTheMP3PartsOnce() throws {
        let f = try F()
        let id = try mp3Book(f, tracks: ["1", "2", "4"])
        var calls = 0
        let real = f.service.readParts
        f.service.readParts = { calls += 1; return try real($0, $1) }
        var steps: [Int] = []
        let first = try f.service.checkFiles(progress: { done, total, _ in steps += [done, total] })
        #expect(first.read == 3 && first.booksWithFaults == [id] && calls == 1)
        #expect(steps == [0, 4, 1, 4, 2, 4, 3, 4])
        #expect(try f.service.fileFindings(ofBook: id).map { $0.findings.map(\.fault) } == [[.partMissing]])

        let second = try f.service.checkFiles()
        #expect(second.read == 0 && second.booksWithFaults == [id] && calls == 1)
        #expect(try f.service.checkFiles(again: true).booksWithFaults == [id])
        #expect(calls == 2)

        // A part changes: they are compared again, once.
        let last = f.lib("An Author/MP3/3.mp3")
        let changes = CTBChanges()
        changes.setItems = ["TRCK": ["3"]]
        try CTBTagFile.writeMP3(atPath: last.path, changes: changes)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: last.path)
        #expect(try f.service.checkFiles().booksWithFaults == [])
        #expect(try f.service.checkFiles().booksWithFaults == [])
        #expect(calls == 3)
    }

    /// A book with files of both kinds is compared too.
    @Test func AM61b_aBookOfMP3AndM4AIsCompared() throws {
        let f = try F()
        try makeM4A(f, "An Author/Mixed/1.m4a", track: "1", seconds: 3)
        try M.makeSilentMP3(seconds: 1).write(to: f.lib("An Author/Mixed/2.mp3"))
        let id = try shelve(f, "Mixed", ["An Author/Mixed/1.m4a", "An Author/Mixed/2.mp3"])
        #expect(try f.service.checkFiles().booksWithFaults == [id])
        #expect(try f.service.fileFindings(ofBook: id).flatMap(\.findings).map(\.fault) == [.mixedFormats])
    }

    @Test func AM61c_anEditedMP3BookIsFoundAgainToBeWhatItIs() throws {
        let f = try F()
        let id = try mp3Book(f, tracks: ["1", "2", "3"])
        // The same sound twice, which no edit of the details changes.
        let copy = f.lib("An Author/MP3/3.mp3")
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: f.lib("An Author/MP3/2.mp3"), to: copy)
        let faults = { try f.service.fileFindings(ofBook: id).flatMap(\.findings).map(\.fault) }
        try f.service.checkFiles()
        #expect(try faults().contains(.partDuplicated))

        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "Another Title"
        guard case .saved? = try f.service.save([edit]).first else { Issue.record("not saved"); return }
        let report = try f.service.checkFiles()
        #expect(report.read == 3 && report.booksWithFaults == [id])
        #expect(try faults().contains(.partDuplicated))
        #expect(try f.service.checkFiles().read == 0)
        #expect(try faults().contains(.partDuplicated))
    }

    /// A part that may no longer be read once its own check is done: the engine's own error.
    @Test(arguments: ["m4a", "mp3"]) func AM45g_aPartLostPartWayThroughTheCheckRecordsNothing(format: String) throws {
        let f = try F()
        let id = try format == "mp3" ? mp3Book(f, "Parts", tracks: ["1", "2", "4"]) : book(f, tracks: ["1", "2", "4"])
        let other = try mp3Book(f, "Whole", tracks: ["1", "2", "4"])
        let files = try f.store.files(bookId: id).map(f.store.url)
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: files[1].path) }
        defer { try? set(0o644) }
        let real = f.service.checkAudio
        f.service.checkAudio = { url, alone, print, reader in
            let found = try real(url, alone, print, reader)
            if url.path == files[2].path { try set(0) }
            return found
        }
        let report = try f.service.checkFiles()
        // Nothing is said of the parts, and the other book is gone on to.
        #expect(report.read == 6 && report.away == 1 && report.booksWithFaults == [other])
        #expect(try f.store.files(bookId: id).allSatisfy { $0.checked?.partsKey == nil && $0.checked?.findings == [] })
        #expect(throws: POSIXError.self) { try f.service.partsFindings(f.store.files(bookId: id)) }
        try set(0o644)
        let next = try f.service.checkFiles()
        #expect(next.read == 0 && next.away == 0 && next.booksWithFaults == [id, other].sorted())
    }

    @Test func AM45e_raisingTheChecksReachesABookThatDidNotChange() throws {
        let f = try F()
        let id = try book(f, tracks: ["1", "2", "3"])
        var calls = 0
        f.service.readParts = { _, _ in calls += 1; return [] }
        try f.service.checkFiles()
        // As the checks before these left it.
        let files = try f.store.files(bookId: id)
        let first = try #require(files.first), firstId = try #require(first.id)
        let layout = try #require(f.service.partsLayout(of: files))
        var checked = try #require(first.checked)
        checked.setParts([], key: f.service.partsKey(layout, checks: FileChecked.currentAudioChecks - 1))
        try f.store.setChecked([firstId: checked])
        #expect(try f.service.checkFiles().read == 0)
        #expect(calls == 2)
        try f.service.checkFiles()
        #expect(calls == 2)
    }

    // MARK: A read that fails

    /// The catalogue's record of the one file of a new book, checked while `fault`
    /// stands in for the drive, and checked again with the drive back.
    func checkedWhile(
        _ url: URL, _ format: FileFormat, _ fault: @escaping (UInt64, Int) throws -> Void, print: String? = nil
    ) throws -> (away: Int, during: FileChecked?, after: [FileFinding]?) {
        let f = try F()
        let path = "An Author/One/a.\(format.rawValue)"
        try FileManager.default.createDirectory(at: f.lib("An Author/One"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: f.lib(path))
        let id = try shelve(f, "One", [path])
        if let print { try f.store.setContentPrint(print, forFile: try #require(f.store.files(bookId: id).first?.id)) }
        let report = try ContentPrint.$willRead.withValue(fault) { try f.service.checkFiles() }
        let during = try f.store.files(bookId: id).first?.checked
        try f.service.checkFiles()
        return (report.away, during, try f.store.files(bookId: id).first?.checked?.findings)
    }

    @Test func AM44b_aReadThatFailsFurtherIntoAnM4BIsNotABadFile() throws {
        let url = try makeTempDir().appendingPathComponent("a.m4b")
        try M.makeAAC(at: url, seconds: 2)
        // The first box reads, the next does not.
        let walk = try checkedWhile(url, .m4b, { offset, _ in if offset > 0 { throw POSIXError(.EIO) } })
        #expect(walk.away == 1 && walk.during == nil && walk.after == [])
        // The boxes read, the sound does not.
        let sound = try checkedWhile(
            url, .m4b, { _, count in if count > 16 { throw POSIXError(.EIO) } }, print: ContentPrint.of(url))
        #expect(sound.away == 1 && sound.during == nil && sound.after == [])
    }

    @Test func AM44c_aReadThatFailsFurtherIntoAnMP3IsNotABadFile() throws {
        let url = try makeTempDir().appendingPathComponent("a.mp3")
        try M.makeSilentMP3(seconds: 2).write(to: url)
        let sound = try checkedWhile(url, .mp3, { offset, _ in if offset > 0 { throw POSIXError(.EIO) } })
        #expect(sound.away == 1 && sound.during == nil && sound.after == [])
        // The tag reader fails without saying why: the file is blamed only once all of
        // it has been read.
        try Data(repeating: 0x41, count: 3_000_000).write(to: url)
        let tags = try checkedWhile(url, .mp3, { offset, count in
            if offset > 0, count > 1000 { throw POSIXError(.EIO) }
        })
        #expect(tags.away == 1 && tags.during == nil && tags.after == [FileFinding(.unreadable)])
    }

    @Test func AM44d_aFileReplacedWhileItIsReadIsReadAgain() throws {
        let f = try F()
        try makeM4A(f, "An Author/One/a.m4a")
        let id = try shelve(f, "One", ["An Author/One/a.m4a"])
        let real = f.service.checkAudio
        f.service.checkAudio = { url, alone, print, reader in
            let found = try real(url, alone, print, reader)
            try M.moveIndexToEnd(url)
            return found
        }
        #expect(try f.service.checkFiles().read == 1)
        #expect(try f.store.files(bookId: id).first?.checked?.findings == [])
        f.service.checkAudio = real
        #expect(try f.service.checkFiles().read == 1)
        #expect(try f.store.files(bookId: id).first?.checked?.findings == [FileFinding(.indexAtEnd)])
    }

    @Test func AM45f_aPartOutOfReachIsThrownNotPassedOver() throws {
        let f = try F()
        _ = try book(f, tracks: ["1", "2", "4"])
        let root = f.lib("An Author/Parts")
        let files = (1...3).map { root.appendingPathComponent("Part \($0).m4a") }
        #expect(try AudioFaults.parts(root: root, files: files).map(\.fault) == [.partMissing])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: files[1].path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files[1].path) }
        #expect(throws: (any Error).self) { try AudioFaults.parts(root: root, files: files) }
    }

    // MARK: Details

    /// Details the engine itself gives, for files made to have each fault.
    @Test func AM4e_theEnginesDetailsArePutInPlainWords() throws {
        let f = try F()
        let root = f.lib("P")
        try makeM4A(f, "P/1.m4a", track: "2", seconds: 1)
        try makeM4A(f, "P/2.m4a", track: "1", seconds: 2)
        try M.makeSilentMP3(seconds: 1).write(to: f.lib("P/3.mp3"))
        try FileManager.default.copyItem(at: f.lib("P/1.m4a"), to: f.lib("P/4.m4a"))
        let files = ["1.m4a", "2.m4a", "3.mp3", "4.m4a"].map { root.appendingPathComponent($0) }
        let parts = try AudioFaults.parts(root: root, files: files)
        #expect(parts.first { $0.fault == .mixedFormats }?.detail == "most of the book is AAC, 44.1 kHz; 3.mp3 is MP3, 44.1 kHz")
        #expect(parts.first { $0.fault == .partDuplicated }?.detail == "4.m4a has the same sound as 1.m4a.")
        let order = try AudioFaults.parts(root: root, files: Array(files.prefix(2)))
        #expect(order.map(\.fault) == [.partsOrder] && order.first?.detail?.hasPrefix("By track number") == true)

        // The length in the file's first header, put wrong.
        var bytes = try Data(contentsOf: files[1])
        let header = try #require(bytes.range(of: Data("mvhd".utf8)))
        bytes.replaceSubrange(header.upperBound + 16..<header.upperBound + 20, with: [0x10, 0, 0, 0])
        try bytes.write(to: files[1])
        let length = try AudioFaults.quick(files[1])
        #expect(length.map(\.fault) == [.wrongLength] && length.first?.detail?.hasSuffix("sound is 0:00:02") == true)

        func lists(_ a: [Double]?, _ b: [Double]?, _ sound: Double) -> [String?] {
            func list(_ starts: [Double]?) -> [BookMend.Chapter]? { starts?.map { BookMend.Chapter(start: $0, title: "x") } }
            return AudioFaults.fileFindings(ChapterList.faults(quickTime: list(a), nero: list(b), soundDuration: sound)).map(\.detail)
        }
        #expect(lists([0, 10], [0], 60) == ["one of its two chapter lists has 2 chapters, the other 1"])
        #expect(lists([0, 10], [0, 20], 60)
            == ["chapter 2 starts at 0:00:10 in one of its two chapter lists, 0:00:20 in the other"])
        #expect(lists([0, 70], nil, 60) == ["chapter 2 starts after the end"])
        #expect(lists(nil, [0, 20, 10], 60) == ["chapter 3 starts before chapter 2"])
        #expect(lists([0, 20, 20], [0, 20, 20], 60) == ["in one of its two chapter lists, chapter 2 has no length"])
        #expect(lists([0, 80_000, 5_000], nil, 100_000) == ["chapter 3 is counted from zero again after 24 hours"])
    }

    @Test func AM4f_formatsInPlainWords() {
        func plain(_ text: String) -> String? { AudioFaults.plainDetail(text, of: .mixedFormats) }
        #expect(plain("Most of the book is mp4a.40.2, 44100 Hz, stereo; a (1), b.m4a (mp4a.40.2, 22050 Hz, stereo) differ.")
            == "most of the book is AAC, 44.1 kHz; a (1), b.m4a is AAC, 22.05 kHz")
        // The channels are said where they are what differs.
        #expect(plain("Most of the book is mp4a.40.2, 44100 Hz, stereo; a.m4a (mp4a.40.2, 44100 Hz, mono) differ.")
            == "most of the book is AAC, 44.1 kHz, stereo; a.m4a is AAC, 44.1 kHz, mono")
        // A kind of sound with no name here, as the one that differs and as the most.
        #expect(plain("Most of the book is mp4a.40.2, 48000 Hz, mono; a.m4a (zzzz, 0 Hz, 0 channels) differ.")
            == "most of the book is AAC, 48 kHz, mono; a.m4a is another format")
        #expect(plain("Most of the book is zzzz, 44100 Hz, mono; a.m4a (mp4a.40.5, 44100 Hz, mono) differ.")
            == "a.m4a is HE-AAC, 44.1 kHz")
        // Two kinds with one name.
        #expect(plain("Most of the book is mp4a.40.5, 44100 Hz, mono; a.m4a (mp4a.40.29, 44100 Hz, mono) differ.")
            == "most of the book is HE-AAC, 44.1 kHz; a.m4a is another format")
        // Many are counted, not all named.
        let many = (1...9).map { "\($0).m4a (mp4a.40.2, 22050 Hz, mono)" }.joined(separator: ", ")
        #expect(plain("Most of the book is mp4a.40.2, 44100 Hz, mono; \(many) differ.")?.hasSuffix("3.m4a is AAC, 22.05 kHz; and 6 more differ") == true)
        #expect(plain("2 sample descriptions") == "it holds 2 formats")
    }

    @Test func AM4g_aDetailInAnotherShapeIsDropped() {
        for fault in FileFault.allCases {
            #expect(AudioFaults.plainDetail("The moov of the Nero list is odd", of: fault) == nil, "\(fault)")
        }
        #expect(AudioFaults.plainDetail("Track number 3 missing on disc 0. The tags say 5 parts on disc 1 but only 4 files are there.", of: .partMissing)
            == "Track number 3 missing among the files with no disc number. The tags say 5 parts on disc 1 but only 4 files are there.")
        #expect(AudioFaults.plainDetail("Track numbers 1, 2 and 7 more missing.", of: .partMissing) != nil)
        #expect(AudioFaults.plainDetail("Track number 3 missing. moov", of: .partMissing) == nil)
        #expect(AudioFaults.plainDetail("Nero list cannot be read", of: .chaptersBroken) == "it cannot be read")
        #expect(AudioFaults.plainDetail("Nero list cannot be read", of: .chaptersBroken, hasTwoLists: true)
            == "one of its two chapter lists cannot be read")
        #expect(AudioFaults.plainDetail("Sorted plainly, \"10.mp3\" comes where \"2.mp3\" should. Track numbers start over at \"3.mp3\" with no disc number.", of: .partsOrder) != nil)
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
                // Every other book is of MP3 parts.
                let format: FileFormat = index.isMultiple(of: 2) ? .m4a : .mp3
                let path = "\(folder)/Part \(part + 1).\(format.rawValue)"
                try Data("x".utf8).write(to: f.lib(path))
                return BookFile(path: path, format: format, role: .audio, position: part)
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

/// The length an MP3 states is found twice over, by VoxCarrel and by BookMend, and said once.
@Suite struct MP3LengthSaidOnceTests {
    @Test func aWrongLengthOfAnMP3IsVoxCarrelsToSay() throws {
        let url = try makeTempDir().appendingPathComponent("a.mp3")
        try MediaFixtures.makeMP3(.wrongHeader()).data.write(to: url)
        #expect(try QuickCheck.findings(for: url).map(\.fault) == [.wrongLength])
        #expect(try AudioTagIO.read(url).lengthProblem?.repairable == true)
        #expect(try AudioFaults.quick(url).isEmpty)
        // Repaired here, it is right for both.
        #expect(try MP3HeaderRepair().repair(url) != nil)
        #expect(try QuickCheck.findings(for: url).isEmpty && AudioTagIO.read(url).lengthProblem == nil)
    }
}
