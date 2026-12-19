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

    @Test func AM34e_nothingIsReadAgainForAFileThatHasNotChanged() async throws {
        let h = try await library([
            ("Index", [indexAtEnd("a.m4b")]), ("Mixed", [part("1.m4a"), part("2.m4a", rate: 22_050)]), ("Fine", [part("a.m4b")]),
        ])
        try await h.select("Mixed")
        let worker = try #require(h.model.worker)
        #expect(await worker.mendPlansRead == 2)
        for title in ["Index", "Fine", "Mixed", "Index"] { try await h.select(title) }
        #expect(await worker.mendPlansRead == 2 && buttons(h) == ["Move Index to Front"])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: try url(h).path)
        try await h.select("Fine")
        try await h.select("Index")
        #expect(await worker.mendPlansRead == 3)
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
        let h = try await library([("Index", [indexAtEnd("a.m4b")])]) { $0.keptOutside = true }
        #expect(faults(h) == [.indexAtEnd] && buttons(h).isEmpty)
        for unlocked in [true, false] {
            let note = try #require(h.detail?.mendNote(unlocked: unlocked))
            #expect(note == .keptOutside && note.text == "This book is kept where its files are, so it is reported and not changed.")
        }
        let before = try Data(contentsOf: try url(h))
        await h.model.mend(fileId: try #require(h.detail?.files.first?.id), kinds: [.index])
        await h.model.mendAll()
        await h.model.reencodeMixed()
        await h.model.putPartsInOrder(order: .names)
        #expect(try Data(contentsOf: try url(h)) == before && h.model.undoLabel == nil)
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
        // The files are to be checked again, as after every undo of a mend.
        await h.model.checkFiles()
        #expect(Set(faults(h)) == [.indexAtEnd, .wrongLength, .mixedFormats, .partsOrder])
    }

    @Test func AM36c_mendAllShowsTheChaptersBeforeItWritesThem() async throws {
        let h = try await library([("Broken", [broken])])
        let before = try Data(contentsOf: try url(h))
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
        #expect(MendText.mendingLabel(1, files: 1, listens: 1) == "Mending 1 file…")
        #expect(MendText.mendingLabel(0.5, files: 3, listens: 0) == "Mending 3 files: 50%…")
        #expect(MendText.mendingLabel(0.5, files: 3, listens: 1) == "Mending 3 files, listening through 1 again first: 50%…")

        try await press(h, "Fill with Silence")
        #expect(faults(h).isEmpty && h.model.result == nil && h.model.undoLabel == "Mend 1 file")
        #expect(h.model.progressCancelTitle == nil && !h.model.isCheckingFiles && h.model.fileCheckStop == nil)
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
        #expect(h.model.alert == "\"a.m4b\" is still mended. It has changed since, is not there, or could not be shown to come back "
            + "exactly as it was, so Undo left it as it is. Everything else was undone.")
        #expect(UserMessage.leftMended(["a", "b"]).hasPrefix("These files are still mended: \"a\", \"b\". They have changed"))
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
}
