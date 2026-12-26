import Foundation
import Testing
import VoxCarrelFixtures

@testable import VoxCarrelAppCore
@testable import VoxCarrelCore

/// Mending a book's audio files from the inspector: which buttons there are, what is asked
/// before, and what is said after.
@MainActor
@Suite struct MendAppTests {
    typealias M = MediaFixtures

    private struct Unlocked: Entitlements {
        func isUnlocked(_ feature: ExtensionFeature) -> Bool { feature == .mendAudio }
    }

    /// What the model sends to the Trash is put here.
    private final class Trash: @unchecked Sendable {
        let folder: URL
        init() throws { folder = try makeTempDir() }
        var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func take(_ url: URL) throws {
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        }
    }

    private typealias Part = (name: String, make: (URL) throws -> Void)

    /// A started model on a library of these books, each file made as it is said, with Check
    /// Files run. The first book is shown in the inspector.
    private func library(
        _ books: [(title: String, parts: [Part])], unlocked: Bool = true, trash: Trash? = nil,
        change: (inout Book) -> Void = { _ in }
    ) async throws -> Harness {
        let root = try makeTempDir()
        let store = try LibraryStore(libraryRoot: root)
        for book in books {
            let folder = root.appendingPathComponent("Ann Author/\(book.title)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let rows = try book.parts.enumerated().map { index, part in
                let url = folder.appendingPathComponent(part.name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try part.make(url)
                return BookFile(
                    path: "Ann Author/\(book.title)/\(part.name)", format: try #require(FileFormat(url: url)), role: .audio,
                    position: index)
            }
            var made = Book(metadata: BookMetadata(title: book.title, authors: ["Ann Author"]))
            change(&made)
            try store.insert(made, files: rows)
        }
        let h = try Harness(root: root)
        if unlocked { h.model.extensions.entitlements = Unlocked() }
        if let trash { h.model.trashItem = { try trash.take($0) } }
        await h.model.start()
        await h.model.settle()
        h.model.libraryCheck = nil
        await h.model.checkFiles()
        h.model.alert = nil
        try await h.select(books[0].title)
        return h
    }

    /// The middle of the sound overwritten with what is no sound.
    private func damage(_ url: URL) throws {
        var bytes = try Data(contentsOf: url)
        let sound = try #require(bytes.range(of: Data("mdat".utf8))).upperBound
        let middle = sound + (bytes.count - sound) / 2
        bytes.replaceSubrange(middle..<(middle + 600), with: Data(repeating: 0xFF, count: 600))
        try bytes.write(to: url)
    }

    private func indexAtEnd(_ name: String, seconds: Double = 2) -> Part {
        (name, {
            try M.makeAAC(at: $0, seconds: seconds)
            try M.moveIndexToEnd($0)
        })
    }

    private func part(_ name: String, seconds: Double = 2, rate: Double = 44_100, track: String? = nil, disc: String? = nil) -> Part {
        (name, {
            try M.makeAAC(at: $0, seconds: seconds, sampleRate: rate)
            if let track { try M.setTrack(track, disc: disc, in: $0) }
        })
    }

    /// Everything that can be wrong with how a file is put together, and damaged sound.
    private let broken: Part = ("a.m4b", {
        try M.makeAAC(at: $0, seconds: 6)
        try M.setDisagreeingChapters($0)
        try M.overstateLength($0)
        try M.moveIndexToEnd($0)
    })

    private func url(_ h: Harness, _ index: Int = 0) throws -> URL { try #require(h.detail?.files[index].url) }
    private func buttons(_ h: Harness, _ index: Int = 0) -> [String] {
        h.detail?.files.dropFirst(index).first?.mendButtons.map(\.title) ?? []
    }
    /// What was found in the book but that a file is small for the length it states, which goes
    /// with a length that is set too high here.
    private func faults(_ h: Harness) -> [FileFault] {
        (h.detail?.files.flatMap { $0.file.checked?.allFindings ?? [] }.map(\.fault) ?? []).filter { $0 != .tooSmall }
    }

    private func press(_ h: Harness, _ title: String, _ index: Int = 0) async throws {
        let file = try #require(h.detail?.files[index])
        let button = try #require(file.mendButtons.first { $0.title == title }, "no button \(title)")
        await h.model.press(button, ofFile: file.id)
        await h.model.settle()
    }

    // MARK: Which buttons

    @Test func AM34_eachMendableFindingHasItsButton() async throws {
        let h = try await library([
            ("Broken", [broken]),
            ("Parts", [part("1.m4a", track: "2"), part("2.m4a", seconds: 2.5, track: "1"), part("3.m4a", seconds: 3, rate: 22_050, track: "3")]),
        ])
        try damage(try url(h))
        await h.model.listenThrough(for: [try h.id("Broken")])
        await h.model.settle()
        #expect(Set(buttons(h)) == [
            "Fill with Silence", "Move Index to Front", "Set Length", "Use One Chapter List…", "Tidy Chapters…",
        ])
        #expect(buttons(h).count == 5)
        let file = try #require(h.detail?.files.first)
        // Each is under the finding it is for, and the findings are all there.
        for line in file.findingLines {
            #expect(line.button?.fault == (line.fault == .tooSmall ? nil : line.fault) && line.note == nil)
        }
        #expect(file.findingLines.map(\.text) == file.checkFindingTexts && h.detail?.showsMendAll == true)
        #expect(h.detail?.mendNote(unlocked: true) == nil)

        try await h.select("Parts")
        #expect(Set(buttons(h)) == ["Re-encode…", "Put Parts in Order…"])
        #expect(h.detail?.files.dropFirst().allSatisfy(\.mendButtons.isEmpty) == true && h.detail?.showsMendAll == false)
    }

    /// The book's page keeps its files folded away: not when there is something to say of one.
    @Test func thePageOpensItsFilesWhenSomethingIsSaidOfOne() async throws {
        let h = try await library([("Broken", [broken]), ("Sound", [part("1.m4a", track: "1")])])
        #expect(h.detail?.filesNeedALook == true)
        try await h.select("Sound")
        #expect(h.detail?.files.first?.checkFindingTexts == [])
        #expect(h.detail?.filesNeedALook == false)
        // Filled with silence: nothing is left to do, and what was lost is still told of.
        try await h.select("Broken")
        try damage(try url(h))
        await h.model.listenThrough(for: [try h.id("Broken")])
        await h.model.settle()
        await h.model.mendAll()
        await h.model.writeChapters()
        await h.model.settle()
        #expect(h.detail?.files.first?.filledWithSilenceText != nil)
        #expect(h.detail?.filesNeedALook == true)
    }

    @Test func AM34n_whatWasFilledWithSilenceIsToldOfWithNoButton() async throws {
        let h = try await library([("Broken", [part("a.m4b", seconds: 6)])])
        try damage(try url(h))
        await h.model.listenThrough(for: [try h.id("Broken")])
        await h.model.settle()
        #expect(buttons(h) == ["Fill with Silence"] && h.detail?.files.first?.filledWithSilenceText == nil)
        try await press(h, "Fill with Silence")
        let file = try #require(h.detail?.files.first)
        #expect(file.filledWithSilenceText?.contains("filled with silence. A few words are lost.") == true)
        #expect(file.mendButtons.isEmpty && h.detail?.mendNote(unlocked: true) == nil && h.detail?.mendNote(unlocked: false) == nil)
        #expect(!file.checkFindingTexts.contains { $0.contains("damaged") })
        await h.model.undo()
        await h.model.settle()
        #expect(h.detail?.files.first?.filledWithSilenceText == nil && buttons(h) == ["Fill with Silence"])
    }

    @Test func AM34e_nothingIsReadAgainForAFileThatHasNotChanged() async throws {
        let h = try await library([
            ("Index", [indexAtEnd("a.m4b")]), ("Mixed", [part("1.m4a"), part("2.m4a", rate: 22_050)]), ("Fine", [part("a.m4b")]),
        ])
        try await h.select("Mixed")
        let worker = try #require(h.model.worker)
        #expect(await worker.mendPlansRead == 1)
        for title in ["Index", "Fine", "Mixed", "Index"] { try await h.select(title) }
        #expect(await worker.mendPlansRead == 1 && buttons(h) == ["Move Index to Front"])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: try url(h).path)
        try await h.select("Fine")
        try await h.select("Index")
        #expect(await worker.mendPlansRead == 2)
    }

    /// A book is shown without a look into the files for a re-encode, which can mean reading
    /// them through: that is done when it is asked for.
    @Test func AM35e_showingAMixedBookComparesNothingAndPressingDoesOnce() async throws {
        let h = try await library([
            ("Mixed", [part("1.m4a", seconds: 9), part("2.m4a", rate: 22_050), ("3.mp3", { try M.makeSilentMP3(seconds: 2).write(to: $0) })]),
        ])
        let worker = try #require(h.model.worker)
        await h.model.refreshInspector()
        await h.model.settle()
        #expect(await worker.reencodePlansRead == 0)
        #expect(await worker.mendPlansRead == 0)
        #expect(buttons(h) == ["Re-encode…"] && h.detail?.files[0].mends.notes == [:])
        h.recordBusyLabels()
        try await press(h, "Re-encode…")
        #expect(await worker.reencodePlansRead == 1)
        #expect(h.busyLabels == ["Comparing the files of this book… This can take a while."] && h.model.busyLabel == nil)
        let prompt = try #require(h.model.prompt)
        #expect(prompt.reencodeTitle == "Re-encode" && prompt.message.hasPrefix("This loses a little quality"))
        #expect(prompt.message.hasSuffix("\"3.mp3\" would be left as it is: MP3 books are not re-encoded."))
    }

    @Test func AM35f_whereNothingCanBeReencodedThatIsSaidAndNothingIsAsked() async throws {
        let h = try await library([
            ("Odd", [part("1.m4a", seconds: 9), ("2.mp3", { try M.makeSilentMP3(seconds: 2).write(to: $0) })]),
            ("Alike", [part("1.m4a"), part("2.m4a", seconds: 3)]),
        ])
        #expect(buttons(h) == ["Re-encode…"])
        try await press(h, "Re-encode…")
        #expect(h.model.prompt == nil)
        #expect(h.model.alert == "Nothing in this book can be re-encoded. \"2.mp3\" would be left as it is: MP3 books are not re-encoded.")
        h.model.alert = nil

        try await h.select("Alike")
        try h.store().changeChecked(ofFiles: [try #require(h.detail?.files.first?.id)]) { _, checked in
            checked?.findings = [FileFinding(.mixedFormats)]
        }
        await h.model.refreshInspector()
        await h.model.settle()
        try await press(h, "Re-encode…")
        #expect(h.model.prompt == nil && h.model.alert == MendText.noLongerFound)
    }

    /// Nothing is said under the first file of another that could not be read.
    @Test func AM35g_apartOutOfReachIsSaidWhenItIsAskedFor() async throws {
        let h = try await library([("Mixed", [part("1.m4a", seconds: 9), part("2.m4a", rate: 22_050)])])
        let file = try url(h, 1)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0, .modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        await h.model.refreshInspector()
        await h.model.settle()
        #expect(buttons(h) == ["Re-encode…"] && h.detail?.files.allSatisfy { $0.mends.away == nil } == true)
        try await press(h, "Re-encode…")
        #expect(h.model.prompt == nil && h.model.alert?.contains("2.m4a") == true)
    }

    @Test func AM34f_theFindingsAreThereFirstAndALateAnswerIsDropped() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")]), ("Other", [indexAtEnd("b.m4b")])])
        let other = try h.id("Other"), first = try h.id("Index")
        let gate = Gate()
        h.model.beforeUsingMends = { if $0 == other { await gate.wait() } }
        h.model.click(other, modifiers: [])
        await gate.arrival()
        #expect(h.detail?.row.id == other && faults(h).contains(.indexAtEnd) && buttons(h).isEmpty)
        h.model.click(first, modifiers: [])
        while h.detail?.row.id != first || buttons(h).isEmpty { await Task.yield() }
        let shown = h.detail
        await gate.release()
        await h.model.settle()
        #expect(h.detail == shown)

        // Nor is one shown that is of an earlier reading of the same book.
        let again = Gate(), file = try url(h)
        h.model.beforeUsingMends = { _ in await again.wait() }
        h.model.workOutMends()
        await again.arrival()
        h.model.beforeUsingMends = nil
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 3)
        await h.model.refreshInspector()
        while h.detail?.files.first?.mends.notes.isEmpty != false { await Task.yield() }
        #expect(buttons(h).isEmpty && h.detail?.files.first?.mends.notes == [.indexAtEnd: MendText.noLongerFound])
        await again.release()
        await h.model.settle()
        #expect(buttons(h).isEmpty)
    }

    @Test func AM35_damageTheEngineRefusesShowsWhyAndNoButton() async throws {
        let h = try await library([("Broken", [part("a.m4b", seconds: 6)])])
        try damage(try url(h))
        let id = try h.id("Broken")
        await h.model.listenThrough(for: [id])
        await h.model.settle()
        #expect(buttons(h) == ["Fill with Silence"])
        try h.store().changeChecked(ofFiles: [try #require(h.detail?.files.first?.id)]) { _, checked in
            checked?.listen?.silenceRefused = "the sound is not AAC"
        }
        await h.model.refreshInspector()
        await h.model.settle()
        let line = try #require(h.detail?.files.first?.findingLines.first { $0.fault == .soundDamaged })
        #expect(line.button == nil && line.note == "This cannot be mended here: the sound is not AAC.")

        // Not of the file as it is now: it would be listened to again.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: try url(h).path)
        await h.model.refreshInspector()
        await h.model.settle()
        #expect(buttons(h) == ["Fill with Silence"])
    }

    @Test func AM35b_anMP3BookIsNotAskedAboutAndSaysWhy() async throws {
        let mp3: (URL) throws -> Void = { try M.makeSilentMP3(seconds: 3).write(to: $0) }
        let h = try await library([("Mixed", [("1.mp3", mp3), ("2.mp3", mp3)])])
        try h.store().changeChecked(ofFiles: [try #require(h.detail?.files.first?.id)]) { _, checked in
            checked?.findings = [FileFinding(.mixedFormats)]
        }
        await h.model.refreshInspector()
        await h.model.settle()
        let line = try #require(h.detail?.files.first?.findingLines.first)
        #expect(line.button == nil && line.note == "This cannot be mended here: MP3 books are not re-encoded.")
        #expect(await h.model.worker?.mendPlansRead == 0)
        // Nor is Pro offered for it.
        #expect(h.detail?.mendNote(unlocked: false) == nil)
    }

    @Test func AM35d_aFileThatCannotBeReadNowIsSaidToBeAway() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")])])
        let file = try url(h), known = h.detail?.files.first?.file.checked
        // As one put there meanwhile, so that nothing kept of it holds.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0, .modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        await h.model.refreshInspector()
        await h.model.settle()
        let row = try #require(h.detail?.files.first)
        #expect(row.mendButtons.isEmpty && row.mends.away == MendText.away && row.file.checked == known)
        // It is asked again, and not remembered as bad.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await h.model.refreshInspector()
        await h.model.settle()
        #expect(buttons(h) == ["Move Index to Front"] && h.detail?.files.first?.mends.away == nil)
    }

    @Test func AM56_aBookKeptOutsideHasNoButtons() async throws {
        let first: Part = ("1.m4a", {
            try M.makeAAC(at: $0, seconds: 6)
            try M.setTrack("2", in: $0)
            try M.moveIndexToEnd($0)
            try self.damage($0)
        })
        let h = try await library([("Outside", [first, part("2.m4a", seconds: 2, track: "1")])]) { $0.keptOutside = true }
        await h.model.listenThrough(for: [try h.id("Outside")])
        h.model.alert = nil
        await h.model.settle()
        #expect(Set(faults(h)) == [.indexAtEnd, .partsOrder, .soundDamaged] && buttons(h).isEmpty)
        #expect(await h.model.worker?.mendPlansRead == 0)
        for unlocked in [true, false] {
            let note = try #require(h.detail?.mendNote(unlocked: unlocked))
            #expect(note == .keptOutside && note.text == "This book is kept where its files are, so it is reported and not changed.")
        }
        let before = try Data(contentsOf: try url(h))
        h.recordBusyLabels()
        let id = try #require(h.detail?.files.first?.id)
        await h.model.mend(fileId: id, kinds: [.index, .silence])
        for fault in [FileFault.soundDamaged, .chaptersBroken, .mixedFormats, .partsOrder] {
            await h.model.press(try #require(MendButton(fault)), ofFile: id)
        }
        await h.model.mendAll()
        await h.model.reencodeMixed()
        await h.model.putPartsInOrder(order: .tracks)
        #expect(try Data(contentsOf: try url(h)) == before && h.model.undoLabel == nil)
        // Not even asked of the library.
        #expect(h.busyLabels.isEmpty && h.model.result == nil && h.model.alert == nil && h.model.prompt == nil)
    }

    @Test func AM37_lockedShowsTheLineAndNoButtons() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")]), ("Fine", [part("a.m4b")])], unlocked: false)
        #expect(faults(h) == [.indexAtEnd] && buttons(h).isEmpty && h.detail?.showsMendAll == false)
        let note = try #require(h.detail?.mendNote(unlocked: h.model.mendsAudio))
        #expect(note == .locked && note.text == MendText.locked)
        #expect(MendText.locked == "Mending this is part of VoxCarrel Pro. The free bookmend command can do it too.")
        #expect(await h.model.worker?.mendPlansRead == 0)
        let before = try Data(contentsOf: try url(h))
        await h.model.mend(fileId: try #require(h.detail?.files.first?.id), kinds: [.index])
        #expect(try Data(contentsOf: try url(h)) == before)
        h.model.openAboutBookmend()
        #expect(h.opener.openedWeb.map(\.absoluteString) == ["https://gvdb.dev/apps/bookmend/"])

        // A licence that is put in shows the buttons without the book being shown again.
        h.model.extensions.entitlements = Unlocked()
        h.model.workOutMends()
        await h.model.settle()
        #expect(buttons(h) == ["Move Index to Front"] && h.detail?.mendNote(unlocked: h.model.mendsAudio) == nil)
        try await h.select("Fine")
        #expect(h.detail?.mendNote(unlocked: false) == nil)
    }

    @Test func AM37b_theLockHoldsForWhatIsOpenAlready() async throws {
        let h = try await library([
            ("Broken", [broken]), ("Parts", [part("1.m4a", seconds: 4, track: "2"), part("2.m4a", rate: 22_050, track: "1")]),
        ])
        let before = try Data(contentsOf: try url(h))
        try await press(h, "Tidy Chapters…")
        h.model.extensions.entitlements = NoEntitlements()
        await h.model.writeChapters()
        #expect(try Data(contentsOf: try url(h)) == before && h.model.undoLabel == nil)
        h.model.cancelChapters()

        h.model.extensions.entitlements = Unlocked()
        try await h.select("Parts")
        let names = h.detail?.files.map(\.name), bytes = try (0...1).map { try Data(contentsOf: try url(h, $0)) }
        try await press(h, "Put Parts in Order…")
        h.model.extensions.entitlements = NoEntitlements()
        await h.model.putPartsInOrder(order: .tracks)
        await h.model.reencodeMixed()
        await h.model.settle()
        #expect(h.detail?.files.map(\.name) == names && h.model.undoLabel == nil && h.model.alert == nil)
        #expect(try (0...1).map { try Data(contentsOf: try url(h, $0)) } == bytes)
    }

    @Test func AM37c_theButtonsGoWithTheLicence() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")])])
        #expect(buttons(h) == ["Move Index to Front"])
        h.model.extensions.entitlements = NoEntitlements()
        h.model.noteLicence()
        await h.model.settle()
        #expect(buttons(h).isEmpty && h.detail?.mendNote(unlocked: h.model.mendsAudio) == .locked)
        h.model.extensions.entitlements = Unlocked()
        h.model.noteLicence()
        await h.model.settle()
        #expect(buttons(h) == ["Move Index to Front"])
    }

    // MARK: Mending

    @Test func AM36_mendAllLeavesOutReencodeAndParts() async throws {
        let h = try await library([
            ("Parts", [
                ("1.m4a", { try M.makeAAC(at: $0, seconds: 2); try M.setTrack("2", in: $0); try M.moveIndexToEnd($0) }),
                ("2.m4a", {
                    try M.makeAAC(at: $0, seconds: 3, sampleRate: 22_050)
                    try M.setTrack("1", in: $0)
                    try M.overstateLength($0)
                }),
                part("3.m4a", seconds: 2.5, track: "3"),
            ]),
        ])
        #expect(Set(faults(h)) == [.indexAtEnd, .wrongLength, .mixedFormats, .partsOrder] && h.detail?.showsMendAll == true)
        let ids = h.detail?.files.map(\.id), names = h.detail?.files.map(\.name)
        await h.model.mendAll()
        await h.model.settle()
        #expect(h.model.alert == nil && h.model.result == nil && h.model.undoLabel == "Mend 2 files")
        #expect(Set(faults(h)) == [.mixedFormats, .partsOrder])
        #expect(h.detail?.files.map(\.name) == names && h.detail?.files.map(\.id) != ids)
        // The buttons are for the rows there are now.
        #expect(Set(buttons(h)) == ["Re-encode…", "Put Parts in Order…"] && h.detail?.showsMendAll == false)
        await h.model.undo()
        await h.model.settle()
        // The findings are back, and their buttons, without Check Files.
        #expect(Set(faults(h)) == [.indexAtEnd, .wrongLength, .mixedFormats, .partsOrder])
        #expect(Set(buttons(h)) == ["Move Index to Front", "Re-encode…", "Put Parts in Order…"] && h.detail?.showsMendAll == true)
    }

    @Test func AM26c_damagedSoundAndItsButtonAreBackAfterUndo() async throws {
        let h = try await library([("Broken", [("a.m4b", {
            try M.makeAAC(at: $0, seconds: 6)
            try self.damage($0)
        })])])
        await h.model.listenThrough(for: [try h.id("Broken")])
        h.model.alert = nil
        await h.model.settle()
        let before = try Data(contentsOf: try url(h))
        try await press(h, "Fill with Silence")
        #expect(faults(h).isEmpty && h.model.undoLabel == "Mend 1 file")
        await h.model.undo()
        await h.model.settle()
        #expect(try Data(contentsOf: try url(h)) == before)
        #expect(faults(h) == [.soundDamaged] && buttons(h) == ["Fill with Silence"])
    }

    @Test func AM36c_mendAllShowsTheChaptersBeforeItWritesThem() async throws {
        let h = try await library([("Broken", [broken])])
        let before = try Data(contentsOf: try url(h))
        #expect(h.detail?.mendAllTitle == "Mend All…")
        await h.model.mendAll()
        let sheet = try #require(h.model.mendChapters)
        #expect(sheet.heading == "Mend All" && sheet.writeTitle == "Mend All" && sheet.note.contains("chapters"))
        #expect(try Data(contentsOf: try url(h)) == before)
        await h.model.writeChapters()
        await h.model.settle()
        #expect(h.model.mendChapters == nil && h.model.result == nil && faults(h).isEmpty && buttons(h).isEmpty)
    }

    @Test func AM34b_theChapterSheetShowsThePlannedList() async throws {
        let h = try await library([("Broken", [broken])])
        let before = try Data(contentsOf: try url(h))
        try await press(h, "Tidy Chapters…")
        let sheet = try #require(h.model.mendChapters)
        #expect(sheet.files.map(\.name) == ["a.m4b"] && sheet.files[0].lines.map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(sheet.files[0].lines.map(\.startText) == ["0:00", "0:02", "0:04"])
        #expect(sheet.writeTitle == "Write These Chapters" && h.model.windowSheet(progressDue: false)?.id == "mendChapters")
        #expect(try Data(contentsOf: try url(h)) == before && h.model.busyLabel == nil)
        h.model.cancelChapters()
        #expect(h.model.mendChapters == nil && h.model.undoLabel == nil)

        try await press(h, "Use One Chapter List…")
        await h.model.writeChapters()
        await h.model.settle()
        #expect(h.model.mendChapters == nil && h.model.alert == nil && h.model.result == nil)
        #expect(Set(faults(h)) == [.indexAtEnd, .wrongLength] && h.detail?.chapters.map(\.title) == ["Alpha", "Beta", "Gamma"])
        await h.model.undo()
        #expect(try Data(contentsOf: try url(h)) == before)
    }

    @Test func AM34i_theSheetSaysWhenAListIsLeftAsItIs() async throws {
        let h = try await library([
            ("One", [("a.m4b", {
                try M.makeAAC(at: $0, seconds: 6)
                try M.setDisagreeingChapters($0)
                try M.spoilNeroChapters($0)
                try M.moveIndexToEnd($0)
            })]),
            ("Both", [broken]),
        ])
        try await press(h, "Tidy Chapters…")
        var sheet = try #require(h.model.mendChapters)
        #expect(sheet.note == "One of the chapter lists in the file will hold these chapters. The other cannot be written and stays "
            + "as it is, so some players can go on showing its chapters. The sound is not touched, and Undo puts the file back exactly.")
        h.model.cancelChapters()
        await h.model.mendAll()
        sheet = try #require(h.model.mendChapters)
        #expect(sheet.isAll && sheet.note.hasSuffix(
            "One of the chapter lists in \"a.m4b\" cannot be written and stays as it is, so some players can go on showing its chapters."))
        h.model.cancelChapters()
        try await h.select("Both")
        try await press(h, "Tidy Chapters…")
        #expect(h.model.mendChapters?.note.hasPrefix("Every chapter list in the file will hold these chapters.") == true)
    }

    @Test func AM34g_aListThatIsNoLongerTheOneShownIsNotWritten() async throws {
        let h = try await library([("Broken", [broken])])
        try await press(h, "Tidy Chapters…")
        let file = try url(h)
        try FileManager.default.removeItem(at: file)
        try M.makeAAC(at: file, seconds: 3)
        try M.setDisagreeingChapters(file)
        let before = try Data(contentsOf: file)
        await h.model.writeChapters()
        #expect(try Data(contentsOf: file) == before && h.model.undoLabel == nil)
        #expect(h.model.result?.headline == "Nothing was mended")
        #expect(h.model.result?.problems == [.init(title: "a.m4b", detail: MendText.chaptersChanged)])
    }

    @Test func AM24b_aFileThatChangedSinceItsListenIsListenedToFirst() async throws {
        let h = try await library([("Broken", [("a.m4b", {
            try M.makeAAC(at: $0, seconds: 6)
            try self.damage($0)
        })])])
        await h.model.listenThrough(for: [try h.id("Broken")])
        h.model.alert = nil
        await h.model.settle()
        let worker = try #require(h.model.worker), file = try #require(h.detail?.files.first)
        let wanted = MendWanted(bookId: try h.id("Broken"), file: file, kinds: [.silence])
        #expect(try await worker.listensBeforeMending([wanted]) == 0)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: file.url.path)
        #expect(try await worker.listensBeforeMending([wanted]) == 1)
        #expect(MendText.mendingLabel(0.344, files: 1, listens: 1) == "Listening through it again before mending… 34%")
        #expect(MendText.mendingLabel(1, files: 1, listens: 1) == "Mending 1 file… This can take a while.")
        #expect(MendText.mendingLabel(0.5, files: 3, listens: 0) == "Mending 3 files: 50%…")
        #expect(MendText.mendingLabel(0.5, files: 3, listens: 1) == "Mending 3 files, listening through 1 again first: 50%…")

        try await press(h, "Fill with Silence")
        #expect(faults(h).isEmpty && h.model.result == nil && h.model.undoLabel == "Mend 1 file")
        #expect(h.model.progressCancelTitle == nil && !h.model.isCheckingFiles && h.model.fileCheckStop == nil)
    }

    /// The listen is held as it is made on a slow drive, until Stop is pressed.
    @Test func AM24l_stopEndsAMendThatListensFirst() async throws {
        let h = try await library([("Broken", [("a.m4b", {
            try M.makeAAC(at: $0, seconds: 6)
            try self.damage($0)
        })])])
        await h.model.listenThrough(for: [try h.id("Broken")])
        h.model.alert = nil
        await h.model.settle()
        let file = try url(h), before = try Data(contentsOf: file), button = try #require(h.detail?.files.first?.mendButtons.first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: file.path)
        try await h.model.worker?.withService { service in
            let real = service.listening.listen
            service.listening.listen = { url, depth, progress, isCancelled in
                progress(0.25)
                // Goes on by itself in the end, so that a Stop that does nothing fails the test.
                for _ in 0..<1000 where !isCancelled() { Thread.sleep(forTimeInterval: 0.005) }
                return try real(url, depth, progress, isCancelled)
            }
        }
        let id = try #require(h.detail?.files.first?.id)
        let mending = Task { await h.model.press(button, ofFile: id) }
        let label = "Listening through it again before mending… 25%"
        for _ in 0..<2000 where h.model.busyLabel != label { try await Task.sleep(for: .milliseconds(2)) }
        #expect(h.model.busyLabel == label && h.model.progressSheetLabel == label && h.model.progressCancelTitle == "Stop")
        h.model.cancelProgress()
        await mending.value
        #expect(h.model.result == ResultSummary(headline: "Stopped. Nothing was mended", problems: [], isClean: false))
        #expect(try Data(contentsOf: file) == before && h.model.undoLabel == nil)
        #expect(h.model.progressCancelTitle == nil && h.model.busyLabel == nil)
    }

    @Test func AM24d_aStoppedMendSaysSoAndWhatIsDoneStays() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")])])
        let file = try #require(h.detail?.files.first), worker = try #require(h.model.worker)
        let wanted = MendWanted(bookId: try h.id("Index"), file: file, kinds: [.index])
        let done = try await worker.mend([wanted], progress: { _ in }, isCancelled: { true })
        #expect(done == MendDone(stopped: true) && faults(h) == [.indexAtEnd])
        #expect(UserMessage.mendSummary(of: done).headline == "Stopped. Nothing was mended")
        let some = UserMessage.mendSummary(of: MendDone(mended: 2, stopped: true))
        #expect(some.headline == "Stopped. 2 files mended; the rest is as it was" && !some.isClean)
        #expect(UserMessage.mendSummary(of: MendDone(mended: 1)).isClean && !UserMessage.mendSummary(of: MendDone()).isClean)
    }

    @Test func AM36e_whenTheBooksAreAwayThatIsSaidAndNothingIsRecorded() async throws {
        let h = try await library([("Broken", [broken])])
        let known = h.detail?.files.first?.file.checked, id = try #require(h.detail?.files.first?.id)
        let button = try #require(h.detail?.files.first?.mendButtons.first { $0.action == .chapters })
        let parked = h.root.deletingLastPathComponent().appendingPathComponent("Unplugged-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: h.root, to: parked)
        let away = UserMessage.text(for: LibraryError.booksNotReachable)
        await h.model.mend(fileId: id, kinds: [.index])
        #expect(h.model.alert == away && h.model.undoLabel == nil && h.model.result == nil)
        h.model.alert = nil
        await h.model.press(button, ofFile: id)
        #expect(h.model.alert == away && h.model.mendChapters == nil)
        await h.model.settle()
        try FileManager.default.moveItem(at: parked, to: h.root)
        #expect(try h.store().file(id: id)?.checked == known)
    }

    @Test func AM36d_oneThingAtATime() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")])])
        let id = try #require(h.detail?.files.first?.id), gate = Gate()
        h.model.beforeOperation = { await gate.wait() }
        async let first: Void = h.model.mend(fileId: id, kinds: [.index])
        await gate.arrival()
        #expect(!h.model.canMend && !h.model.canUndo && !h.model.canImport)
        await h.model.mend(fileId: id, kinds: [.index])
        await h.model.askToReencode()
        #expect(h.model.prompt == nil)
        await gate.release()
        await first
        #expect(h.model.undoLabel == "Mend 1 file" && h.model.canMend)
        // Nor while Merge Books or a change of layout is open.
        h.model.layoutChangeIsUnresolved = true
        #expect(!h.model.canMend)
    }

    @Test(arguments: ["save", "import", "check", "listen"])
    func AM36f_noMendBeginsWhileSomethingElseRuns(what: String) async throws {
        let h = try await library([
            ("Broken", [broken]), ("Parts", [part("1.m4a", seconds: 4, track: "2"), part("2.m4a", rate: 22_050, track: "1")]),
        ])
        if what == "import" {
            let folder = try makeTempDir()
            await h.model.beginImport([try MediaFixtures.makeEPUB3(in: folder, name: "New.epub")])
            #expect(h.model.review != nil && !h.model.canMend)
        }
        if what == "save" { h.model.updateDraft { $0.genres = ["Horror"] } }
        let id = try h.id("Broken"), file = try #require(h.detail?.files.first), before = try Data(contentsOf: file.url)
        let gate = Gate()
        h.model.beforeOperation = { await gate.wait() }
        let running = Task {
            switch what {
            case "save": await h.model.save()
            case "import": await h.model.confirmImport()
            case "check": await h.model.checkFiles()
            default: await h.model.listenThrough(for: [id])
            }
        }
        await gate.arrival()
        h.model.beforeOperation = nil
        let label = h.model.busyLabel
        #expect(label != nil && !h.model.canMend)
        await h.model.mend(fileId: file.id, kinds: [.index])
        for button in file.mendButtons { await h.model.press(button, ofFile: file.id) }
        await h.model.mendAll()
        await h.model.askToReencode()
        await h.model.reencodeMixed()
        await h.model.putPartsInOrder(order: .names)
        #expect(try Data(contentsOf: file.url) == before && h.model.busyLabel == label)
        #expect(h.model.mendChapters == nil && h.model.prompt == nil && h.model.undoLabel == nil)
        await gate.release()
        await running.value
    }

    /// Every save gives a book's files new rows.
    @Test func AM36g_aFileIsFoundByItsPlaceOnceItsRowIsAnother() async throws {
        let h = try await library([("Broken", [broken])])
        let file = try #require(h.detail?.files.first), worker = try #require(h.model.worker), book = try h.id("Broken")
        func mend(_ kinds: Set<AudioMendKind>) async throws -> MendDone {
            try await worker.mend([MendWanted(bookId: book, file: file, kinds: kinds)], progress: { _ in }, isCancelled: { false })
        }
        #expect(try await mend([.index]) == MendDone(mended: 1))
        #expect(try h.store().file(id: file.id) == nil)
        #expect(try await mend([.length]) == MendDone(mended: 1))
        #expect(try !h.store().files(bookId: book)[0].checked!.findings.contains { $0.fault == .wrongLength })
    }

    @Test func AM36h_whatIsOpenIsClosedWithTheLibrary() async throws {
        let h = try await library([("Broken", [broken]), ("Parts", [part("1.m4a", track: "2"), part("2.m4a", seconds: 3, track: "1")])])
        try await press(h, "Tidy Chapters…")
        #expect(h.model.mendChapters != nil)
        await h.model.openLibrary()
        await h.model.settle()
        #expect(h.model.mendChapters == nil)
        h.model.libraryCheck = nil
        try await h.select("Parts")
        try await press(h, "Put Parts in Order…")
        #expect(h.model.partsToOrder != nil)
        await h.model.openLibrary()
        await h.model.settle()
        #expect(h.model.partsToOrder == nil)
    }

    @Test func AM26b_undoNamesAFileItLeftMended() async throws {
        let h = try await library([("Index", [indexAtEnd("a.m4b")])])
        try await press(h, "Move Index to Front")
        let handle = try FileHandle(forWritingTo: try url(h))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: 8))
        try handle.close()
        let now = try Data(contentsOf: try url(h))
        await h.model.undo()
        #expect(try Data(contentsOf: try url(h)) == now)
        #expect(h.model.alert == "\"a.m4b\" is still mended. It has changed since, or could not be shown to come back "
            + "exactly as it was, so Undo left it as it is.")
    }

    @Test func AM26d_onlyWhatIsTrueIsSaidOfWhatUndoLeft() {
        func said(_ left: [(String, Bool)], undidNothing: Bool = false) -> String {
            UserMessage.leftMended(UndoReport(
                label: "", leftMended: left.map { .init(fileId: 1, name: $0.0, isGone: $0.1) }, undidNothing: undidNothing))
        }
        let end = "Everything else was undone."
        #expect(said([("a", true)], undidNothing: true) == "\"a\" is not there any more, so its mend could not be undone.")
        #expect(said([("a", true)]) == "\"a\" is not there any more, so its mend could not be undone. " + end)
        #expect(said([("a", true), ("b", true)], undidNothing: true)
            == "These files are not there any more, so their mends could not be undone: \"a\", \"b\".")
        let both = said([("a", false), ("b", true)])
        #expect(both.hasPrefix("\"a\" is still mended.") && both.contains("\"b\" is not there any more") && both.hasSuffix(end))
        let many = said((1...8).map { ("\($0)", false) }, undidNothing: true)
        #expect(many.hasPrefix("These files are still mended: \"1\", \"2\", \"3\", \"4\", \"5\", \"6\" and 2 more. They have changed"))
        #expect(!many.contains("not there") && !many.contains(end))
    }

    // MARK: Re-encoding

    @Test func AM28q_aReencodeIsAskedAboutAndToldOf() async throws {
        let trash = try Trash()
        let h = try await library([("Mixed", [part("1.m4a", seconds: 3), part("2.m4a", rate: 22_050)])], trash: trash)
        try await press(h, "Re-encode…")
        let prompt = try #require(h.model.prompt)
        #expect(prompt.title == "Re-encode the parts that differ?" && prompt.reencodeTitle == "Re-encode")
        for said in ["a little quality", "cannot be undone", "go to the Trash", "take a while", "cannot be stopped", "Undo"] {
            #expect(prompt.message.contains(said), "\(said)")
        }
        h.recordBusyLabels()
        await h.model.confirmReencode()
        await h.model.settle()
        #expect(h.busyLabels == ["Re-encoding… This can take a while."] && h.model.prompt == nil)
        #expect(h.model.alert == "1 file was re-encoded. The file as it was is in the Trash." && h.model.result == nil)
        #expect(trash.names == ["2.before-bookmend.m4a"] && buttons(h).isEmpty)
    }

    @Test func AM28v_anAnswerThatCannotBeActedOnSaysSo() async throws {
        let h = try await library([("Mixed", [part("1.m4a", seconds: 3), part("2.m4a", rate: 22_050)])])
        let dropped = try makeTempDir().appendingPathComponent("new.m4a")
        try M.makeAAC(at: dropped, seconds: 1)
        let before = try Data(contentsOf: url(h, 1))
        try await press(h, "Re-encode…")
        let question = h.model.prompt
        h.model.prompt = nil
        await h.model.beginImport([dropped])
        #expect(h.model.review != nil)
        // Raised again, as it stood when the import began.
        h.model.prompt = question
        await h.model.confirmReencode()
        #expect(h.model.prompt == nil && h.model.alert == "Nothing was re-encoded, as an import was begun meanwhile. "
            + "Finish or cancel the import, and then click Re-encode again.")
        #expect(try Data(contentsOf: url(h, 1)) == before)
    }

    @Test func AM28r_whatWasLeftAndWhatWasKeptReachThePerson() async throws {
        let h = try await library([
            ("Mixed", [part("1.m4a", seconds: 3), part("2.m4a", rate: 22_050), part("3.m4a", rate: 44_100), part("4.m4a", rate: 22_050)]),
        ])
        // The Trash takes nothing, and what is left of an earlier re-encode is beside the last.
        h.model.worker = try LibraryWorker(libraryRoot: h.root, trashItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        try M.makeAAC(at: try url(h, 3).deletingPathExtension().appendingPathExtension("before-bookmend.m4a"), seconds: 1)
        await h.model.reencodeMixed()
        let result = try #require(h.model.result)
        #expect(result.headline == "1 file was re-encoded, 1 was left as it was")
        #expect(result.problems.contains { $0.title == "4.m4a" && $0.detail.contains("beside") })
        let kept = try #require(result.problems.first { $0.title == "2.before-bookmend.m4a" })
        #expect(kept.detail.contains(h.root.lastPathComponent) && kept.detail.contains("library folder") && h.model.alert == nil)
        #expect(kept.detail.hasSuffix("Listen to the book before you delete it yourself."))
        #expect(!result.problems.contains { $0.detail.contains("in the Trash") && $0 != kept })
    }

    @Test func AM28t_theHeadlineCountsEachFileForWhatWasDoneToIt() {
        var report = ReencodeReport()
        report.reencoded = [1, 2]
        report.refused = [(2, "the re-encoded part still differs from the rest of the book"), (3, "there is no sound track"), (4, "x")]
        report.trashed = 2
        let names: [Int64: String] = [1: "1.m4a", 2: "2.m4a", 3: "CD 1/3.m4a", 4: "CD 2/3.m4a"]
        let summary = UserMessage.reencodeSummary(of: ReencodeDone(report, names: names))
        #expect(summary.headline == "2 files were re-encoded, 2 were left as they were")
        #expect(summary.problems.prefix(3).map(\.title) == ["2.m4a", "CD 1/3.m4a", "CD 2/3.m4a"])
        #expect(summary.problems[0].detail == "The re-encoded part still differs from the rest of the book.")
        #expect(summary.problems.last == .init(title: "The files as they were", detail: "The originals of the files that were re-encoded are in the Trash."))

        report.refused.removeLast(2)
        #expect(UserMessage.reencodeSummary(of: ReencodeDone(report, names: names)).headline == "2 files were re-encoded")
        report.trashed = 1
        #expect(UserMessage.reencodeSummary(of: ReencodeDone(report, names: names)).problems.last?.detail
            == "1 original of the files that were re-encoded is in the Trash.")
        report.trashed = 0
        #expect(UserMessage.reencodeSummary(of: ReencodeDone(report, names: names)).problems.count == 1)
    }

    @Test func AM28u_partsOfTheSameNameAreToldApartByTheirFolders() async throws {
        let trash = try Trash()
        let h = try await library([
            ("Mixed", [part("CD 1/1.m4a", seconds: 9), part("CD 1/2.m4a", rate: 22_050), part("CD 2/1.m4a", seconds: 3), part("CD 2/2.m4a", rate: 22_050)]),
        ], trash: trash)
        try M.makeAAC(at: try url(h, 3).deletingPathExtension().appendingPathExtension("before-bookmend.m4a"), seconds: 1)
        await h.model.reencodeMixed()
        let result = try #require(h.model.result)
        #expect(result.headline == "1 file was re-encoded, 1 was left as it was")
        #expect(result.problems.map(\.title) == ["CD 2/2.m4a", "The file as it was"])
        #expect(result.problems.last?.detail == "The original of the file that was re-encoded is in the Trash.")
    }

    // MARK: Parts in order

    @Test func AM32c_theSheetOffersTrackNumbersFirstAndWarns() async throws {
        let h = try await library([
            ("Parts", [part("1.m4a", track: "1", disc: "2"), part("2.m4a", seconds: 2.5, track: "1", disc: "1"), part("3.m4a", seconds: 3, track: "4", disc: "1")]),
        ])
        #expect(Set(faults(h)) == [.partsOrder, .partMissing])
        try await press(h, "Put Parts in Order…")
        var sheet = try #require(h.model.partsToOrder)
        #expect(sheet.order == .tracks && sheet.orders == [.tracks, .names] && h.model.windowSheet(progressDue: false)?.id == "partsOrder")
        #expect(sheet.names == ["2.m4a", "3.m4a", "1.m4a"] && sheet.warnings == [MendText.partMissing])
        h.model.choosePartsOrder(.names)
        sheet = try #require(h.model.partsToOrder)
        #expect(sheet.names == ["1.m4a", "2.m4a", "3.m4a"] && sheet.warnings == [MendText.partMissing, MendText.againstDiscs])
        h.model.cancelPartsOrder()
        #expect(h.model.partsToOrder == nil && h.model.undoLabel == nil)

        try await press(h, "Put Parts in Order…")
        await h.model.putPartsInOrder(order: .tracks)
        #expect(h.model.partsToOrder == nil && h.model.result == nil && h.model.undoLabel == "Put the parts of Parts in order")
    }

    /// What is written is what was shown: a file tagged by another program meanwhile gives another order.
    @Test(arguments: [PartsChoice.tracks, .names])
    func AM32e_anOrderThatIsNoLongerTheOneShownIsNotWritten(order: PartsChoice) async throws {
        let h = try await library([("Parts", [part("1.m4a", track: "2"), part("2.m4a", seconds: 2.5, track: "1"), part("3.m4a", seconds: 3, track: "3")])])
        try await press(h, "Put Parts in Order…")
        #expect(h.model.partsToOrder?.byTracks == ["2.m4a", "1.m4a", "3.m4a"])
        try M.setTrack("4", in: try url(h))
        let names = h.detail?.files.map(\.name), before = try Data(contentsOf: try url(h))
        await h.model.putPartsInOrder(order: order)
        await h.model.settle()
        #expect(h.model.result?.problems.map(\.detail) == [MendReason.orderChanged] && h.model.undoLabel == nil)
        #expect(try h.detail?.files.map(\.name) == names && Data(contentsOf: try url(h)) == before)
    }

    @Test func AM55d_withNoOrderByTrackOnlyNamesAreOfferedAndTheServicesWordsAreShown() async throws {
        let h = try await library([("Parts", [part("1.m4a", track: "2"), part("2.m4a", seconds: 2.5, track: "1")])])
        try await press(h, "Put Parts in Order…")
        #expect(h.model.partsToOrder?.order == .tracks)
        // The numbers go while the sheet is open.
        try M.setTrack("1", in: try url(h))
        await h.model.putPartsInOrder(order: .tracks)
        #expect(h.model.result?.problems.map(\.detail) == [MendReason.noTrackOrder])
        h.model.result = nil
        await h.model.settle()
        try await press(h, "Put Parts in Order…")
        let sheet = try #require(h.model.partsToOrder)
        #expect(sheet.orders == [.names] && sheet.order == .names && sheet.noTracksNote == MendText.noTrackOrder)
    }

    /// Bookmarks and marks go with the parts, and a place that only a player keeps cannot.
    @Test func AM32g_theSheetSaysBeforehandWhatGoesWithTheParts() async throws {
        let h = try await library([("Parts", [part("1.m4a", track: "2"), part("2.m4a", seconds: 2.5, track: "1")])])
        let store = try h.store(), id = try #require(h.detail?.row.id)
        func note() async throws -> String {
            try await press(h, "Put Parts in Order…")
            defer { h.model.cancelPartsOrder() }
            return try #require(h.model.partsToOrder).placesNote
        }
        func mark(_ source: HighlightSource, _ sourceId: String, _ kind: HighlightLocationKind?) -> Highlight {
            Highlight(bookId: id, source: source, sourceId: sourceId, text: "", location: kind == nil ? nil : 3, locationKind: kind)
        }
        // A place is kept by the player, and not in the catalogue: it is said of any book.
        #expect(try await note() == MendText.placesStay)
        // Marks by page, by nothing, or by the time of another recording are not touched by it:
        // Audible's own, and for Readwise it is not known which.
        try store.apply(
            highlights: [
                mark(.kindle, "page", .page), mark(.own, "none", nil), mark(.audible, "clip", .time),
                mark(.own, "audible:B0:place", .time), mark(.readwise, "r", .time),
            ], removing: [])
        #expect(try await note() == MendText.placesStay)

        for source in [HighlightSource.player, .gleeman, .own] {
            try store.apply(highlights: [mark(source, "by time", .time)], removing: [])
            #expect(try await note() == MendText.marksMove, "\(source)")
            try store.apply(highlights: [], removing: [(source: source, sourceId: "by time")])
        }
        #expect(try await note() == MendText.placesStay)
        // Another person's go with the parts too.
        try await store.dbQueue.write { db in
            var other = PatronMark(patronId: 2, bookId: id, source: .player, sourceId: "m", text: "", location: 3, locationKind: .time)
            try other.insert(db)
        }
        #expect(try await note() == MendText.marksMove)
        #expect(h.model.undoLabel == nil)
        for text in [MendText.marksMove, MendText.placesStay] {
            #expect(text.lowercased().contains("a place") && text.contains("another spot"))
        }
    }

    @Test func AM72k_theNoteOfMarksLeftIsShown() async throws {
        let h = try await library([("Parts", [part("1.m4a", track: "2"), part("2.m4a", seconds: 2.5, track: "1")])])
        let id = try #require(h.detail?.row.id)
        let mark = Highlight(bookId: id, source: .player, sourceId: "m", text: "", location: 3, locationKind: .time)
        try h.store().apply(highlights: [mark], removing: [])
        // As where only the names are wrong, and the length of a part cannot be read.
        try M.setTrack("2/2", in: try url(h, 0))
        try M.setTrack("1/2", in: try url(h, 1))
        try await h.model.worker?.withService { $0.readPartLength = { _ in nil } }
        try await press(h, "Put Parts in Order…")
        await h.model.putPartsInOrder(order: .tracks)
        let result = try #require(h.model.result)
        #expect(result.problems.count == 1 && result.problems.first?.detail.hasSuffix(MendReason.marksLeft) == true)
        #expect(!result.headline.contains("could not") && h.model.undoLabel == "Put the parts of Parts in order")
        #expect(try h.store().highlights(forBook: id).map(\.location) == [3])
    }

    @Test func AM73i_marksThatUndoLeftAreToldOf() async throws {
        let h = try await library([("Parts", [part("1.m4a", track: "2/2"), part("2.m4a", seconds: 2.5, track: "1/2")])])
        let id = try #require(h.detail?.row.id)
        try await press(h, "Put Parts in Order…")
        await h.model.putPartsInOrder(order: .tracks)
        let mark = Highlight(bookId: id, source: .player, sourceId: "m", text: "", location: 3, locationKind: .time)
        try h.store().apply(highlights: [mark], removing: [])
        try await h.model.worker?.withService { $0.readPartLength = { _ in nil } }
        await h.model.undo()
        #expect(h.model.alert == UserMessage.marksLeft("1.m4a") && h.model.undoLabel == nil)
        #expect(try h.store().highlights(forBook: id).map(\.location) == [3])
    }
}
