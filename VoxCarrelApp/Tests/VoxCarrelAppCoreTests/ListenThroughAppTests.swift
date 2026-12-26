import Foundation
import Testing
@testable import VoxCarrelAppCore
import VoxCarrelCore

/// Listening through a book for damage, in the app: who it is for, and what it says.
@MainActor
@Suite struct ListenThroughAppTests {
    private struct Unlocked: Entitlements {
        func isUnlocked(_ feature: ExtensionFeature) -> Bool { feature == .mendAudio }
    }

    /// A book of the demo library with an M4B, and where that file is.
    private func audiobook(_ h: Harness) throws -> (id: Int64, url: URL) {
        for row in h.model.rows {
            if let url = try h.fileURLs(row.id).first(where: { $0.pathExtension.lowercased() == "m4b" }) { return (row.id, url) }
        }
        throw CocoaError(.fileNoSuchFile)
    }

    @Test func AM18_theMenuItemIsMarkedProWhenLocked() async throws {
        let h = try await Harness.demo()
        let book = try audiobook(h)
        #expect(h.model.listenThroughTitle == "Listen Through for Damage (Pro)")
        #expect(h.model.commands(for: [book.id]).listenThrough)
        #expect(!h.model.commands(for: []).listenThrough)
        if let ebook = h.model.rows.first(where: { !$0.hasAudioFiles && $0.hasFiles }) {
            #expect(!h.model.commands(for: [ebook.id]).listenThrough)
        }
        await h.model.listenThrough(for: [book.id])
        #expect(h.model.alert == MendText.lockedListen)
        #expect(MendText.lockedListen == "Listening through a book for damage is part of VoxCarrel Pro. The free bookmend command can do it too: bookmend listen <file>.")

        h.model.extensions.entitlements = Unlocked()
        #expect(h.model.listenThroughTitle == "Listen Through for Damage")
    }

    @Test func AM18b_aBookIsListenedToAndItsDamageShown() async throws {
        let h = try await Harness.demo()
        h.model.extensions.entitlements = Unlocked()
        let book = try audiobook(h)
        // The middle of the sound overwritten with what is no sound.
        var bytes = try Data(contentsOf: book.url)
        let sound = try #require(bytes.range(of: Data("mdat".utf8))).upperBound
        let middle = sound + (bytes.count - sound) / 2
        bytes.replaceSubrange(middle..<min(bytes.count, middle + 600), with: Data(repeating: 0xFF, count: min(600, bytes.count - middle)))
        try bytes.write(to: book.url)

        await h.model.listenThrough(for: [book.id])
        let said = try #require(h.model.alert)
        #expect(said.contains("Damaged sound was found in 1 file."), "\(said)")
        #expect(h.model.busyLabel == nil && !h.model.isCheckingFiles && h.model.progressCancelTitle == nil)
        #expect(h.model.sidebar.tidy.first { $0.check == .audioDamaged }?.count == 1)
        _ = try await h.select(try h.book(book.id).title)
        let file = try #require(h.detail?.files.first { $0.url == book.url })
        #expect(file.checkFindingTexts.contains { ($0.hasPrefix("About ") || $0.hasPrefix("Less than a second ")) && $0.contains("damaged at 0:00:") })

        // Nothing has changed: it is not listened to again.
        h.model.alert = nil
        await h.model.listenThrough(for: [book.id])
        #expect(h.model.alert?.hasPrefix("Nothing has changed since it was last listened to.") == true)
    }

    @Test func AM19_theSentenceNamesTheChapter() {
        func said(_ spans: [FileSpan], worth: Bool = false, _ chapters: [Chapter] = []) -> String {
            FileCheckText.sentence(
                FileFinding(fault: .soundDamaged, spans: spans, worthReplacing: worth), chapters: chapters)
        }
        let chapters = [
            Chapter(start: 0, title: "Opening"), Chapter(start: 3600, title: "The Storm"), Chapter(start: 7200, title: " "),
        ]
        let one = FileSpan(start: 3723.4, end: 3735.2)
        #expect(said([one], chapters)
            == "About 12 seconds of sound are damaged at 1:02:03, in The Storm. Players may freeze or stop there.")
        #expect(said([one]) == "About 12 seconds of sound are damaged at 1:02:03. Players may freeze or stop there.")
        #expect(said([FileSpan(start: 5, end: 5.3)], chapters)
            == "Less than a second of sound is damaged at 0:00:05, in Opening. Players may freeze or stop there.")
        #expect(said([FileSpan(start: 7300, end: 7304), one, one], worth: true, chapters)
            == "About 28 seconds of sound are damaged at 2:01:40, in Chapter 3 and in 2 other places. Players may freeze or stop there. So much is damaged that this copy is worth replacing.")
        // Beyond the stretches that are kept, the whole is what counts.
        var many = FileFinding(fault: .soundDamaged, spans: [one, one])
        many.allSeconds = 240.2
        many.allStretches = 412
        #expect(FileCheckText.sentence(many).hasPrefix("About 240 seconds of sound are damaged at 1:02:03 and in 411 other places."))
        // One with no times is still a sentence.
        #expect(FileCheckText.sentence(FileFinding(.soundDamaged)).hasPrefix("Some of the sound"))

        var file = BookFile(path: "a.m4b", format: .m4b, role: .audio, position: 0)
        file.checked = FileChecked(
            size: 1, modified: 2, findings: [],
            listen: FileListen(size: 1, modified: 2, findings: [FileFinding(fault: .soundDamaged, spans: [one])], damagedPackets: [1..<2]))
        var row = FileRow(id: 1, file: file, url: URL(fileURLWithPath: "/a.m4b"), name: "a.m4b", isMissing: false, allowedRoles: [.audio])
        row.chapters = chapters
        #expect(row.checkFindingTexts.count == 1 && row.checkFindingTexts[0].contains("in The Storm"))
    }

    /// How much is lost goes on being said once it is silence.
    @Test func AM19c_whatWasFilledWithSilenceIsSaid() {
        let chapters = [Chapter(start: 0, title: "Opening"), Chapter(start: 3600, title: "The Storm")]
        func said(_ spans: [FileSpan]?, worth: Bool? = false, _ chapters: [Chapter] = []) -> String {
            FileCheckText.filledWithSilence(
                FileFinding(fault: .soundDamaged, spans: spans, worthReplacing: worth), chapters: chapters)
        }
        let one = FileSpan(start: 3723.4, end: 3725.2)
        #expect(said([one], chapters)
            == "About 2 seconds of damaged sound at 1:02:03, in The Storm, were filled with silence. A few words are lost.")
        #expect(said([FileSpan(start: 5, end: 5.3)])
            == "Less than a second of damaged sound at 0:00:05 was filled with silence. A few words are lost.")
        #expect(said([one, FileSpan(start: 3800, end: 3810)], chapters)
            == "About 12 seconds of damaged sound at 1:02:03, in The Storm, and in 1 other place were filled with silence. "
            + "A sentence or more is lost, so another copy would be better.")
        #expect(said([FileSpan(start: 10, end: 80)], worth: true)
            == "About 70 seconds of damaged sound at 0:00:10 were filled with silence. "
            + "A sentence or more is lost, so another copy would be better: this one is worth replacing.")
        // Short, but in many places.
        #expect(said((0..<4).map { FileSpan(start: Double($0) * 60, end: Double($0) * 60 + 0.5) }, worth: true)
            == "About 2 seconds of damaged sound at 0:00:00 and in 3 other places were filled with silence. "
            + "A few words are lost in each, so another copy would be better: this one is worth replacing.")
        #expect(said(nil, worth: nil) == "Some damaged sound in this file was filled with silence.")
    }

    @Test func AM19b_whatIsSaidWhenAListenEnds() {
        var report = ListenReport()
        report.files = 2
        #expect(MendText.listened([report], stopped: false) == "2 files listened to. No damaged sound was found.")
        report.damaged = [1]
        report.notListened = [(3, ListenText.away), (4, ListenText.away), (5, ListenText.notSound)]
        let said = MendText.listened([report], stopped: true)
        #expect(said.hasPrefix("Stopped. 2 files listened to so far; the rest will be listened to next time. Damaged sound was found in 1 file."))
        #expect(said.hasSuffix("3 files could not be listened to. \(ListenText.away) \(ListenText.notSound)"))

        #expect(MendText.listening(0.344, book: 1, of: 5) == "Listening for damage: book 2 of 5, 34%…")
        #expect(MendText.listening(0, book: 0, of: 1) == "Listening for damage: 0%…")
    }
}
