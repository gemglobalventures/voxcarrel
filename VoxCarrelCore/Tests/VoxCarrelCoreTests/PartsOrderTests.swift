import BookMend
import CTagBridge
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// A file manager one of whose next moves fails.
private final class OneMoveFails: FileManager, @unchecked Sendable {
    /// Which move from now, the next being 1; nil once it has failed.
    var movesUntilOneFails: Int?

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if let left = movesUntilOneFails {
            movesUntilOneFails = left > 1 ? left - 1 : nil
            if left == 1 { throw CocoaError(.fileWriteUnknown) }
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}

/// Putting the audio parts of a book in order, and taking that back.
@Suite struct PartsOrderTests {
    typealias F = LibraryFixture
    typealias M = MediaFixtures

    let made = AudioFileCheckBookMendTests()

    /// A book of M4A parts of different lengths in the library, filed as the library files
    /// them, with these track numbers then put in by another program.
    func filed(_ f: F, _ title: String = "Parts", tracks: [String]) throws -> Int64 {
        let parts = try tracks.indices.map {
            try f.makeM4B("\(title)/\($0 + 1).m4a", tags: F.meta("x", "y"), seconds: 1 + Double($0) / 2)
        }
        let id = try f.importNew(parts, F.meta(title, "An Author"))
        for (index, file) in try f.store.files(bookId: id).enumerated() {
            try made.setTrack(tracks[index], in: f.store.url(for: file))
        }
        return id
    }

    func rows(_ f: F, _ id: Int64) throws -> [BookFile] { try f.store.files(bookId: id) }
    func ids(_ f: F, _ id: Int64) throws -> [Int64] { try rows(f, id).compactMap(\.id) }
    func names(_ f: F, _ id: Int64) throws -> [String] { try rows(f, id).map { f.store.url(for: $0).lastPathComponent } }
    func tracks(_ f: F, _ id: Int64) throws -> [String?] { try rows(f, id).map { try f.track(f.store.url(for: $0)) } }
    /// The sound of each part where the catalogue says it is: which part it really is.
    func sounds(_ f: F, _ id: Int64) throws -> [String?] { try rows(f, id).map { ContentPrint.of(f.store.url(for: $0)) } }
    func faults(_ f: F, _ id: Int64) throws -> [FileFault] { try f.service.fileFindings(ofBook: id).flatMap(\.findings).map(\.fault) }
    func stamps(_ f: F, _ id: Int64) throws -> [QuickFileStamp?] { try rows(f, id).map { QuickFileStamp(of: f.store.url(for: $0)) } }

    func reason(_ outcomes: [SaveOutcome]) -> String? {
        if case .failed(_, let reason)? = outcomes.first { return reason }
        return nil
    }

    func isSaved(_ outcomes: [SaveOutcome]) -> Bool {
        if case .saved(_, _, _, let problems)? = outcomes.first { return problems.isEmpty && outcomes.count == 1 }
        return false
    }

    // MARK: By track number

    @Test func AM31_partsAreRenumberedByTrackNumberAndUndoPutsThemBack() throws {
        let f = try F()
        let id = try filed(f, tracks: ["3", "1", "2"])
        let (before, was, tree, numbers) = (try ids(f, id), try sounds(f, id), f.libraryTree(), try tracks(f, id))
        #expect(Set(was).count == 3 && !was.contains(nil))
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.partsOrder])
        let order = try f.service.partsOrder(ofBook: id)
        #expect(order.byTracks == [before[1], before[2], before[0]] && order.byNames == before)

        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(try names(f, id) == ["01 - Parts.m4a", "02 - Parts.m4a", "03 - Parts.m4a"])
        #expect(try sounds(f, id) == [was[1], was[2], was[0]])
        #expect(try rows(f, id).map(\.contentPrint) == [was[1], was[2], was[0]])
        #expect(try tracks(f, id) == ["1/3", "2/3", "3/3"])
        #expect(f.libraryTree() == tree)
        #expect(try f.service.undoLabel() == "Put the parts of Parts in order")
        #expect(try faults(f, id) == [] && rows(f, id).allSatisfy { $0.checked?.partsKey == nil })
        #expect(try f.service.checkFiles().booksWithFaults == [])

        try f.service.undoLast()
        #expect(try ids(f, id) == before && sounds(f, id) == was && f.libraryTree() == tree)
        #expect(try tracks(f, id) == numbers)
        #expect(try f.service.checkFiles().booksWithFaults == [id])
        #expect(try faults(f, id) == [.partsOrder])
    }

    @Test func AM31b_aSwapCutShortAnywhereLeavesEveryFileWithItsName() throws {
        let files = OneMoveFails()
        let f = try F(organiser: Organiser(fileManager: files))
        let id = try filed(f, tracks: ["2", "1"])
        let (before, was, tree, numbers) = (try ids(f, id), try sounds(f, id), f.libraryTree(), try tracks(f, id))
        func isAsItWas() throws -> Bool {
            try ids(f, id) == before && sounds(f, id) == was && f.libraryTree() == tree && tracks(f, id) == numbers
                && names(f, id) == ["01 - Parts.m4a", "02 - Parts.m4a"]
        }
        // Each of the two names is the other's, so both are set aside first: four moves.
        for move in 1...4 {
            files.movesUntilOneFails = move
            #expect(reason(try f.service.putPartsInOrder(bookId: id, order: .tracks)) != nil)
            #expect(try files.movesUntilOneFails == nil && isAsItWas(), "move \(move)")
        }
        // Every file has moved and been written, and the catalogue cannot be.
        f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        f.service.beforeCommit = nil
        #expect(try isAsItWas())

        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(try sounds(f, id) == [was[1], was[0]] && tracks(f, id) == ["1/2", "2/2"])
        // So does the undo: all of it or nothing, and it can be asked for again.
        let mended = try stamps(f, id)
        for move in 1...4 {
            files.movesUntilOneFails = move
            #expect(throws: LibraryError.self) { try f.service.undoLast() }
            #expect(try sounds(f, id) == [was[1], was[0]] && stamps(f, id) == mended && f.libraryTree() == tree, "move \(move)")
        }
        // With the files back and the catalogue not, the next attempt must not swap them again,
        // be it after the app was opened anew.
        f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try f.service.undoLast() }
        #expect(try sounds(f, id) == was)
        try LibraryService(store: f.store, metadataIO: FileMetadataIO(), organiser: Organiser()).undoLast()
        #expect(try isAsItWas())
        #expect(f.hiddenTree().filter { $0.contains("moved-back") } == [])
    }

    /// The order as it was shown: where the tags give another now, nothing is written.
    @Test(arguments: [false, true]) func AM32f_onlyTheOrderThatWasShownIsWritten(byNames: Bool) throws {
        let f = try F()
        let id = try filed(f, tracks: ["3", "1", "2"])
        func shown() throws -> PartsOrderShown {
            let order = try f.service.partsOrder(ofBook: id)
            let paths = Dictionary(uniqueKeysWithValues: try rows(f, id).compactMap { row in row.id.map { ($0, row.path) } })
            return PartsOrderShown(
                byTracks: order.byTracks?.compactMap { paths[$0] }, byNames: order.byNames.compactMap { paths[$0] },
                namesGoAgainstDiscs: order.namesGoAgainstDiscs)
        }
        let order: PartOrder = byNames ? .names : .tracks, before = try shown()
        try made.setTrack("1", in: f.store.url(for: try rows(f, id)[0]))
        try made.setTrack("3", in: f.store.url(for: try rows(f, id)[1]))
        let (was, stamped, label) = (try sounds(f, id), try stamps(f, id), try f.service.undoLabel())
        #expect(reason(try f.service.putPartsInOrder(bookId: id, order: order, shown: before)) == MendReason.orderChanged)
        #expect(try sounds(f, id) == was && stamps(f, id) == stamped && f.service.undoLabel() == label)

        var read = 0
        let now = try shown(), real = f.service.readTrackNumber
        f.service.readTrackNumber = { read += 1; return real($0) }
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: order, shown: now)))
        #expect(read == 3)
    }

    @Test func AM31c_eachNumberIsReadOnceAndOnlyWhatIsWrongIsWritten() throws {
        let f = try F()
        let id = try filed(f, tracks: ["1/4", "3/4", "2/4", "4/4"])
        _ = try filed(f, "Another", tracks: ["2", "1"])
        let before = try stamps(f, id)
        var read: [String] = []
        let real = f.service.readTrackNumber
        f.service.readTrackNumber = { read.append($0.lastPathComponent); return real($0) }
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(read.sorted() == (1...4).map { "0\($0) - Parts.m4a" })
        // The two in the middle only change places: their numbers were right for it.
        #expect(try stamps(f, id) == [before[0], before[2], before[1], before[3]])
        #expect(try tracks(f, id) == ["1/4", "2/4", "3/4", "4/4"])

        // By name, the numbers of the two are what is wrong, and no file moves.
        let files = try rows(f, id).map { f.store.url(for: $0) }
        try made.setTrack("3/4", in: files[1])
        try made.setTrack("2/4", in: files[2])
        let (swapped, was) = (try stamps(f, id), try sounds(f, id))
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .names)))
        let after = try stamps(f, id)
        #expect(after[0] == swapped[0] && after[3] == swapped[3] && after[1] != swapped[1] && after[2] != swapped[2])
        #expect(try tracks(f, id) == ["1/4", "2/4", "3/4", "4/4"] && sounds(f, id) == was)
    }

    @Test func AM31d_anOrderThatIsAlreadySoChangesNothing() throws {
        let f = try F()
        // One number is missing, which is no matter of their order; nor are names of another pattern.
        for id in [try filed(f, tracks: ["1", "2", "4"]), try made.book(f, tracks: ["1", "2", "4"])] {
            try f.service.checkFiles()
            #expect(try faults(f, id) == [.partMissing])
            let holder = try #require(try ids(f, id).first)
            var checked = try #require(try rows(f, id).first?.checked)
            checked.findings.append(FileFinding(.partsOrder))
            try f.store.setChecked([holder: checked])
            let (before, was, tree, label) = (try ids(f, id), try stamps(f, id), f.libraryTree(), try f.service.undoLabel())
            for order in [PartOrder.tracks, .names] {
                #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: order)))
            }
            #expect(try ids(f, id) == before && stamps(f, id) == was && f.libraryTree() == tree)
            #expect(try f.service.undoLabel() == label)
            // What was said of the order goes all the same, to be looked at again.
            #expect(try faults(f, id) == [.partMissing] && rows(f, id).first?.checked?.partsKey == nil)
        }
    }

    @Test func AM31e_anOrderThatIsNotOfTheBooksPartsIsRefused() throws {
        let f = try F()
        let audio = try (1...2).map { try f.makeM4B("in/\($0).m4a", tags: F.meta("x", "y"), seconds: Double($0)) }
        let id = try f.importNew(audio + [try f.makeEPUB("in/b.epub")], F.meta("Parts", "An Author"))
        let other = try filed(f, "Another", tracks: ["1", "2"])
        let (all, strange) = (try rows(f, id), try ids(f, other))
        let parts = all.filter { $0.role == .audio }.compactMap(\.id)
        let ebook = try #require(all.first { $0.role == .ebook }?.id)
        let (was, label) = (try stamps(f, id), try f.service.undoLabel())
        func save(_ order: [Int64]) throws -> [SaveOutcome] {
            var edit = BookEdit(book: try #require(try f.store.book(id: id)))
            edit.metadata.title = "Not Saved"
            edit.audioOrder = order
            return try f.service.save([edit])
        }
        for order in [[], [parts[0]], [parts[0], parts[0]], parts + [parts[0]], [parts[0], strange[0]], [parts[1], ebook], parts + [ebook]] {
            #expect(reason(try save(order)) == MendReason.partsChanged, "\(order)")
        }
        #expect(try rows(f, id) == all && stamps(f, id) == was && f.service.undoLabel() == label)

        // With the rest of an edit: one save, and the ebook keeps its place.
        #expect(isSaved(try save(parts.reversed())))
        #expect(try names(f, id) == ["01 - Not Saved.m4a", "02 - Not Saved.m4a", "Not Saved.epub"])
        #expect(try rows(f, id).prefix(2).map(\.contentPrint) == [all[1].contentPrint, all[0].contentPrint])
        // The rows were written afresh: those numbers are no one's now.
        #expect(reason(try save(parts)) == MendReason.partsChanged)
    }

    @Test func AM31f_whatIsKnownOfAFileGoesWithIt() throws {
        let f = try F()
        let id = try filed(f, tracks: ["4", "1", "2"])
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.partMissing, .partsOrder])
        try f.service.listenThrough(bookId: id)
        let before = try rows(f, id)
        for row in before { try f.store.changeChecked(ofFiles: [try #require(row.id)]) { _, checked in checked?.findings.append(FileFinding(.indexAtEnd)) } }

        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        for row in try rows(f, id) { #expect(row.checked?.listen?.describes(fileAt: f.store.url(for: row)) == true) }
        #expect(try faults(f, id).filter { $0 == .indexAtEnd }.count == 3)
        // That a part is missing was found of the book: it is said until they are compared again,
        // and no longer by the part that was the first.
        #expect(try faults(f, id).contains(.partMissing) && !faults(f, id).contains(.partsOrder))
        try f.service.checkFiles()
        #expect(try faults(f, id) == [])

        try f.service.undoLast()
        for row in try rows(f, id) { #expect(row.checked?.listen?.describes(fileAt: f.store.url(for: row)) == true) }
        #expect(try rows(f, id).map(\.contentPrint) == before.map(\.contentPrint))
    }

    @Test func AM31g_whatStandsBesideTheBookIsLeftAlone() throws {
        let f = try F()
        let id = try made.book(f, tracks: ["2", "1"])
        let folder = f.lib("An Author/Parts")
        let beside = ["Part 1.before-bookmend.m4a", "01 - Someone Else's.m4a", "note.txt"]
        for name in beside { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        // A name the parts need is taken by a file that is none of them.
        let taken = folder.appendingPathComponent("02 - Parts.m4a")
        try Data("taken".utf8).write(to: taken)
        let (was, tree) = (try sounds(f, id), f.libraryTree())
        #expect(reason(try f.service.putPartsInOrder(bookId: id, order: .tracks))?.contains("02 - Parts.m4a") == true)
        #expect(try sounds(f, id) == was && f.libraryTree() == tree && read(taken) == "taken")

        try FileManager.default.removeItem(at: taken)
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(try sounds(f, id) == [was[1], was[0]] && names(f, id) == ["01 - Parts.m4a", "02 - Parts.m4a"])
        for name in beside { #expect(try read(folder.appendingPathComponent(name)) == name) }
    }

    @Test func AM31h_aDiscComesBeforeATrackAndAFolderCanNameIt() throws {
        let f = try F()
        let paths = ["B/CD 10/1.m4a", "B/CD 2/1.m4a", "B/CD 2/2.m4a", "B/Disc_1/5.m4a"]
        for (index, path) in paths.enumerated() {
            try made.makeM4A(f, path, track: ["1", "1", "2", "9"][index], seconds: 1 + Double(index) / 2)
        }
        let id = try made.shelve(f, "Discs", paths)
        let now = try ids(f, id)
        #expect(try f.service.partsOrder(ofBook: id).byTracks == [now[3], now[1], now[2], now[0]])
        // What the tags say counts before the folder.
        let changes = CTBChanges()
        changes.setItems = ["disk": ["11"]]
        try CTBTagFile.writeMP4(atPath: f.lib(paths[3]).path, changes: changes)
        #expect(try f.service.partsOrder(ofBook: id).byTracks == [now[1], now[2], now[0], now[3]])
    }

    // MARK: Numbers that run through the discs

    /// Writes a track and a disc number as another program would.
    func setNumbers(_ track: String, disc: String, in url: URL) throws {
        let changes = CTBChanges()
        changes.setItems = ["trkn": [track], "disk": [disc]]
        try CTBTagFile.writeMP4(atPath: url.path, changes: changes)
    }

    /// A book in the library as it is, each part given as its name, disc and track.
    func discs(_ f: F, _ title: String, _ parts: [(name: String, disc: String, track: String)]) throws -> Int64 {
        let paths = parts.map { "An Author/\(title)/\($0.name).m4a" }
        for (index, path) in paths.enumerated() {
            try made.makeM4A(f, path, seconds: 1 + Double(index) / 2)
            try setNumbers(parts[index].track, disc: parts[index].disc, in: f.lib(path))
        }
        return try made.shelve(f, title, paths)
    }

    @Test func AM31i_partsOfTwoDiscsPutInOrderAreNotSaidToBeMissing() throws {
        let f = try F()
        let id = try discs(f, "Discs", [("2a", "2", "1"), ("2b", "2", "2"), ("9a", "1", "1"), ("9b", "1", "2")])
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.partsOrder])
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(try tracks(f, id) == ["1/4", "2/4", "3/4", "4/4"])
        // The discs stay as they were in the files.
        #expect(try rows(f, id).map { TrackNumbers.read(f.store.url(for: $0)).disc } == [1, 1, 2, 2])
        #expect(try f.service.checkFiles().booksWithFaults == [])
        #expect(try faults(f, id) == [])
    }

    @Test func AM31j_norAreThoseOfAnImportedBook() throws {
        let f = try F()
        let parts = try (0..<4).map { index -> URL in
            let url = try f.makeM4B("D/CD \(index / 2 + 1)/\(index % 2 + 1).m4a", tags: F.meta("x", "y"), seconds: 1 + Double(index) / 2)
            try setNumbers("\(index % 2 + 1)", disc: "\(index / 2 + 1)", in: url)
            return url
        }
        let id = try f.importNew(parts, F.meta("Discs", "An Author"))
        #expect(try tracks(f, id) == ["1/4", "2/4", "3/4", "4/4"])
        #expect(try f.service.checkFiles().booksWithFaults == [])
        #expect(try faults(f, id) == [])
    }

    @Test func AM31k_aPartThatIsMissingIsStillSaid() throws {
        let f = try F()
        let ofDisc = try discs(f, "Of Disc 2", [("1", "1", "1"), ("2", "1", "2"), ("3", "2", "1"), ("4", "2", "3")])
        let butOne = try discs(f, "But One", [("1", "1", "1"), ("2", "1", "2"), ("3", "2", "3"), ("4", "2", "5")])
        // The numbers run through, and say themselves that there are more.
        let atTheEnd = try discs(f, "At the End", [("1", "1", "1/5"), ("2", "1", "2/5"), ("3", "2", "3/5"), ("4", "2", "4/5")])
        #expect(Set(try f.service.checkFiles().booksWithFaults) == [ofDisc, butOne, atTheEnd])
        for id in [ofDisc, butOne, atTheEnd] { #expect(try faults(f, id) == [.partMissing]) }
        let said = try f.service.fileFindings(ofBook: ofDisc).flatMap(\.findings).first?.detail
        #expect(said?.contains("disc 2") == true && said?.contains("disc 1") == false)
    }

    /// Only "part missing" is dropped. A player that goes by the disc plays this one wrong.
    @Test func AM31l_anOrderByNameAgainstTheDiscsIsSaidAgain() throws {
        let f = try F()
        let id = try discs(f, "Discs", [("1", "2", "1"), ("2", "2", "2"), ("3", "1", "1"), ("4", "1", "2")])
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .names)))
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.partsOrder])
    }

    @Test func AM31m_theNumbersAreReadAgainOnlyWhereADiscIsSaidToLackThem() throws {
        let f = try F()
        func reads(_ id: Int64) throws -> Int {
            let layout = try #require(f.service.partsLayout(of: try rows(f, id)))
            var read = 0
            _ = try AudioFaults.parts(root: layout.root, files: layout.urls) { read += 1; return TrackNumbers.read($0) }
            return read
        }
        #expect(try reads(discs(f, "Whole", [("1", "1", "1"), ("2", "1", "2"), ("3", "2", "1")])) == 0)
        #expect(try reads(made.book(f, tracks: ["1", "2", "4"])) == 0)
        #expect(try reads(discs(f, "Through", [("1", "1", "1"), ("2", "1", "2"), ("3", "2", "3")])) == 3)

        // A part that goes out of reach then is not one without a number.
        let id = try discs(f, "Gone", [("1", "1", "1"), ("2", "1", "2"), ("3", "2", "3")])
        let layout = try #require(f.service.partsLayout(of: try rows(f, id)))
        #expect(throws: CocoaError.self) {
            try AudioFaults.parts(root: layout.root, files: layout.urls) {
                try? FileManager.default.removeItem(at: $0)
                return TrackNumbers.read($0)
            }
        }
    }

    /// Where a part is there twice BookMend counts without the copy, whose number is then missed.
    @Test(arguments: [true, false]) func AM31n_theNumberOfACopyIsNotSaidToBeMissing(imported: Bool) throws {
        let f = try F()
        let id: Int64
        if imported {
            let parts = try [1.0, 2, 2, 3].enumerated().map { try f.makeM4B("C/\($0 + 1).m4a", tags: F.meta("x", "y"), seconds: $1) }
            id = try f.importNew(parts, F.meta("Copies", "An Author"))
        } else {
            let paths = (1...4).map { "An Author/Copies/Part \($0).m4a" }
            for (path, seconds) in zip(paths, [1.0, 2, 2, 3]) { try made.makeM4A(f, path, track: "1", seconds: seconds) }
            id = try made.shelve(f, "Copies", paths)
            #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .names)))
        }
        #expect(try tracks(f, id) == ["1/4", "2/4", "3/4", "4/4"])
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.partDuplicated])
    }

    /// Two discs of their own numbers that happen to follow on: the second lacks two parts.
    @Test func AM31o_discsWithTotalsOfTheirOwnAreCountedByThem() throws {
        let f = try F()
        let id = try discs(f, "Own", [("1", "1", "1/2"), ("2", "1", "2/2"), ("3", "2", "3/3")])
        try f.service.checkFiles()
        #expect(try faults(f, id) == [.partMissing])
    }

    // MARK: Names that differ in case

    /// A save leaves names as they are that differ from the title only in case.
    @Test func AM31p_partsSwapPlacesUnderNamesInAnotherCase() throws {
        let f = try F()
        let id = try filed(f, "the hobbit", tracks: ["2", "1"])
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.metadata.title = "The Hobbit"
        #expect(isSaved(try f.service.save([edit])))
        for (file, track) in zip(try rows(f, id), ["2", "1"]) { try made.setTrack(track, in: f.store.url(for: file)) }
        try swapsAndComesBack(f, id, names: ["01 - the hobbit.m4a", "02 - the hobbit.m4a"])
    }

    @Test func AM31q_soDoPartsWithAnEndingInCapitals() throws {
        let f = try F()
        let paths = ["An Author/Loud/01 - Loud.MP3", "An Author/Loud/02 - Loud.MP3"]
        try FileManager.default.createDirectory(at: f.lib("An Author/Loud"), withIntermediateDirectories: true)
        for (index, path) in paths.enumerated() {
            try M.makeSilentMP3(seconds: Double(index + 1)).write(to: f.lib(path))
            let changes = CTBChanges()
            changes.setItems = ["TRCK": ["\(2 - index)"]]
            try CTBTagFile.writeMP3(atPath: f.lib(path).path, changes: changes)
        }
        try swapsAndComesBack(f, try made.shelve(f, "Loud", paths), names: ["01 - Loud.MP3", "02 - Loud.MP3"])
    }

    func swapsAndComesBack(_ f: F, _ id: Int64, names wanted: [String]) throws {
        let (was, tree, numbers) = (try sounds(f, id), f.libraryTree(), try tracks(f, id))
        #expect(try names(f, id) == wanted && was[0] != was[1])
        let outcome = try f.service.putPartsInOrder(bookId: id, order: .tracks)
        #expect(isSaved(outcome), "\(outcome)")
        #expect(try sounds(f, id) == [was[1], was[0]] && tracks(f, id) == ["1/2", "2/2"] && names(f, id) == wanted)
        #expect(f.libraryTree() == tree)
        try f.service.undoLast()
        #expect(try sounds(f, id) == was && tracks(f, id) == numbers && f.libraryTree() == tree)
    }

    /// The save names another edition's folder afresh too, and writes that book last.
    @Test func AM31r_undoNamesTheBookWhosePartsWerePutInOrder() throws {
        let f = try F()
        let id = try filed(f, "Parts", tracks: ["2", "1"])
        let other = try filed(f, "Parts!", tracks: ["1", "2"])
        for (book, language) in [(id, "en"), (other, "de")] {
            var edit = BookEdit(book: try #require(try f.store.book(id: book)))
            edit.metadata.language = language
            #expect(isSaved(try f.service.save([edit])))
        }
        for (file, track) in zip(try rows(f, id), ["2", "1"]) { try made.setTrack(track, in: f.store.url(for: file)) }
        try f.store.setWorkKey("work", bookIds: [id, other])
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks)))
        #expect(try f.store.book(id: other)?.editionSuffix != nil)
        #expect(try f.service.undoLabel() == "Put the parts of Parts in order")
    }

    // MARK: By name

    @Test func AM32b_itIsKnownBeforehandThatTheNamesGoAgainstTheDiscs() throws {
        let f = try F()
        func against(_ title: String, _ parts: [(name: String, disc: String, track: String)]) throws -> Bool {
            let id = try discs(f, title, parts)
            var read = 0
            let real = f.service.readTrackNumber
            defer { f.service.readTrackNumber = real }
            f.service.readTrackNumber = { read += 1; return real($0) }
            let said = try f.service.partsOrder(ofBook: id).namesGoAgainstDiscs
            #expect(read == parts.count)
            // It is so when Check Files finds the order wrong again.
            try f.service.putPartsInOrder(bookId: id, order: .names)
            try f.service.checkFiles()
            #expect(try faults(f, id).contains(.partsOrder) == said)
            return said
        }
        #expect(try against("Against", [("1", "2", "1"), ("2", "2", "2"), ("3", "1", "1")]))
        // Within a disc the names go against the tracks, and not against the discs.
        #expect(try !against("Within", [("1", "1", "2"), ("2", "1", "1"), ("3", "2", "1")]))
        // A folder's number is in no tag, and gone once the book is filed.
        let paths = ["B/CD 2/a.m4a", "B/CD 1 b/b.m4a"]
        for path in paths { try made.makeM4A(f, path, track: "1") }
        #expect(try !f.service.partsOrder(ofBook: made.shelve(f, "Folders", paths)).namesGoAgainstDiscs)
    }

    @Test func AM32_byNamesUsesNaturalOrder() throws {
        let f = try F()
        let folder = f.lib("An Author/Natural")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["10 - x.mp3", "1 - x.mp3", "2 - x.mp3"]
        for (index, name) in files.enumerated() {
            try M.makeSilentMP3(seconds: Double(index + 1)).write(to: folder.appendingPathComponent(name))
        }
        let id = try made.shelve(f, "Natural", files.map { "An Author/Natural/\($0)" })
        let (now, was) = (try ids(f, id), try sounds(f, id))
        #expect(try f.service.partsOrder(ofBook: id).byNames == [now[1], now[2], now[0]])
        #expect(isSaved(try f.service.putPartsInOrder(bookId: id, order: .names)))
        #expect(try names(f, id) == ["01 - Natural.mp3", "02 - Natural.mp3", "03 - Natural.mp3"])
        #expect(try sounds(f, id) == [was[1], was[2], was[0]] && tracks(f, id) == ["1/3", "2/3", "3/3"])
        try f.service.undoLast()
        #expect(try names(f, id) == files && sounds(f, id) == was && tracks(f, id) == [nil, nil, nil])
    }

    // MARK: What is refused

    @Test func AM33_aBookKeptOutsideIsRefused() throws {
        let f = try F()
        let parts = try f.makeMP3Parts(folder: "Outside", tags: F.meta("Outside", "An Author"))
        let result = try f.service.importItems(
            [ImportItem(candidate: f.candidate(parts, F.meta("Outside", "An Author")), cover: .keep)],
            options: ImportOptions(leavesInPlace: true))
        guard case .imported(let id, _)? = result.outcomes.first else { Issue.record("not imported"); return }
        let (was, tree) = (try stamps(f, id), f.inboxTree())
        let why = "This book is kept where its files are, so its parts are left as they are."
        for order in [PartOrder.tracks, .names] {
            #expect(reason(try f.service.putPartsInOrder(bookId: id, order: order)) == why)
        }
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.audioOrder = try ids(f, id).reversed()
        #expect(reason(try f.service.save([edit])) == why)
        #expect(try stamps(f, id) == was && f.inboxTree() == tree)
    }

    @Test func AM55_aPartWithNoNumberLeavesOnlyTheOrderByName() throws {
        let f = try F()
        let paths = ["A/B/1.m4a", "A/B/2.m4a", "A/B/3.m4a"]
        for (index, path) in paths.enumerated() { try made.makeM4A(f, path, track: ["3", nil, "1"][index]) }
        let id = try made.shelve(f, "Some", paths)
        let order = try f.service.partsOrder(ofBook: id)
        #expect(order.byTracks == nil)
        #expect(try order.byNames == ids(f, id))
        let tree = f.libraryTree()
        #expect(reason(try f.service.putPartsInOrder(bookId: id, order: .tracks)) == MendReason.noTrackOrder)
        #expect(f.libraryTree() == tree)
    }

    /// Two parts with one number: which comes first would be a guess.
    @Test func AM55b_numbersThatRepeatLeaveOnlyTheOrderByName() throws {
        let f = try F()
        let id = try made.book(f, tracks: ["1", "2", "1"])
        #expect(try f.service.partsOrder(ofBook: id).byTracks == nil)
    }

    /// A file that cannot be read now is not one without a number.
    @Test func AM55c_aFileOutOfReachIsSaidAndNothingIsChanged() throws {
        let f = try F()
        let id = try filed(f, tracks: ["2", "1"])
        let gone = f.store.url(for: try rows(f, id)[1])
        let aside = f.base.appendingPathComponent("aside.m4a")
        try FileManager.default.moveItem(at: gone, to: aside)
        let tree = f.libraryTree()
        #expect(throws: CocoaError.self) { try f.service.partsOrder(ofBook: id) }
        #expect(throws: CocoaError.self) { try f.service.putPartsInOrder(bookId: id, order: .names) }
        #expect(f.libraryTree() == tree)

        // Nor can an order be held for a drive that is away.
        var edit = BookEdit(book: try #require(try f.store.book(id: id)))
        edit.audioOrder = try ids(f, id).reversed()
        #expect(reason(try f.service.saveHeld([edit])) == LibraryService.describe(LibraryError.booksNotReachable))
    }
}
