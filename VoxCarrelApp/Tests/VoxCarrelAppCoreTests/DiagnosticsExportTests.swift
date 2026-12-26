import CryptoKit
import Foundation
import Testing
import VoxCarrelCore
import ZIPFoundation
@testable import VoxCarrelAppCore

/// XD1–XD5: Export Diagnostics, a zip the owner saves and sends themselves.
@MainActor @Suite struct DiagnosticsExportTests {
    /// Says what it is given, and asks the system nothing.
    struct FakeSource: DiagnosticsSource {
        var settingsNow: [String: Any] = [:]
        var log: [DiagnosticLogLine] = []
        func about() -> [String] { ["VoxCarrel 9.9 (99)", "macOS Version 99"] }
        func settings() -> [String: Any] { settingsNow }
        func recentLog() -> [DiagnosticLogLine] { log }
    }

    private func texts(in url: URL) throws -> [String: String] {
        let archive = try Archive(url: url, accessMode: .read)
        var read: [String: String] = [:]
        for entry in archive {
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            read[entry.path] = String(decoding: data, as: UTF8.self)
        }
        return read
    }

    private let line = DiagnosticLogLine(
        date: Date(timeIntervalSince1970: 1_700_000_000), level: "error", category: "VoxCarrelCore/layout",
        message: "could not read Salt Road")

    // XD1: the zip holds the six files, and without leave names no book, file or folder.
    @Test func XD1_theZipNamesNothingUnlessAsked() async throws {
        let h = try await Harness.demo()
        var source = FakeSource()
        source.settingsNow = ["kindleAddress": "someone@example.com", "showsInbox": true, "NSWindow Frame Salt Road": "1 2 3 4"]
        source.log = [line]
        h.model.diagnosticsSource = source
        let url = h.root.deletingLastPathComponent().appendingPathComponent("diagnostics-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(await h.model.exportDiagnostics(to: url, includingTitles: false))
        let read = try texts(in: url)
        #expect(Set(read.keys) == ["README.txt", "about.txt", "settings.txt", "library.txt", "launch-check.txt", "log.txt"])
        #expect(read["about.txt"] == "VoxCarrel 9.9 (99)\nmacOS Version 99\n")
        #expect(read["settings.txt"] == "kindleAddress: text (19 characters)\nshowsInbox: on\n(1 more, whose names are not shown)\n")
        #expect(read["library.txt"]?.hasPrefix("Books: ") == true)
        #expect(read["launch-check.txt"] == DiagnosticsText.nothingFound)
        #expect(read["log.txt"] == "2023-11-14T22:13:20Z error VoxCarrelCore/layout\n")
        #expect(read["README.txt"]?.hasSuffix(DiagnosticsText.withoutTitles) == true)

        // Nothing in any of it names a book of the library, its folder or this Mac's owner.
        let all = read.values.joined(separator: "\n")
        let worker = try #require(h.model.worker)
        let names: [String] = try await worker.withService { service in
            try service.store.books().flatMap { [$0.title] + $0.authors }
        }
        #expect(!names.isEmpty)
        for name in names + [h.root.path, NSHomeDirectory(), NSUserName(), "someone@example.com", "Salt Road"] {
            #expect(!all.contains(name), "the report says \(name)")
        }
    }

    // XD2: with leave, the log says what it said and the README says titles are in it.
    @Test func XD2_withLeaveTheLogIsWhole() async throws {
        let h = try await Harness.demo()
        var source = FakeSource()
        source.log = [line]
        h.model.diagnosticsSource = source
        let url = h.root.deletingLastPathComponent().appendingPathComponent("diagnostics-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await h.model.exportDiagnostics(to: url, includingTitles: true))
        let read = try texts(in: url)
        #expect(read["log.txt"] == "2023-11-14T22:13:20Z error VoxCarrelCore/layout: could not read Salt Road\n")
        #expect(read["README.txt"]?.hasSuffix(DiagnosticsText.withTitles) == true)
        #expect(read["settings.txt"] == "No settings are set.\n")
    }

    // XD3: a place that cannot be written to is said, and nothing is claimed.
    @Test func XD3_aFailureIsSaid() async throws {
        let h = try await Harness.demo()
        h.model.diagnosticsSource = FakeSource()
        let nowhere = h.root.appendingPathComponent("no such folder/\(UUID().uuidString)/report.zip")
        #expect(await !h.model.exportDiagnostics(to: nowhere, includingTitles: false))
        #expect(h.model.alert != nil)
    }

    // XD6: Report a Problem asks how, and opens nothing until told; on GitHub it opens
    // the page where an issue is begun, and nothing else.
    @Test func XD6_reportAProblemAsksHowAndOpensTheIssuesPage() async throws {
        let h = try await Harness.demo(start: false)
        h.model.reportAProblem()
        #expect(h.model.problemReport == ProblemReportDraft() && h.opener.openedWeb.isEmpty)
        #expect(h.model.windowSheet(progressDue: false)?.id == "problemReport")
        h.model.reportOnGitHub()
        #expect(h.opener.openedWeb == [URL(string: "https://github.com/gemglobalventures/voxcarrel/issues/new/choose")!])
        #expect(h.model.problemReport == nil && ProblemReport.commandTitle == "Report a Problem…")
        // Cancel opens nothing.
        h.model.reportAProblem()
        h.model.cancelProblemReport()
        #expect(h.model.problemReport == nil && h.opener.openedWeb.count == 1)
    }

    // XD8: by email, a message to the project is begun with the app and the Mac said and
    // the diagnostics attached, without titles; nothing is opened in the browser.
    @Test func XD8_byEmailAMessageIsBegunWithTheDiagnosticsAttached() async throws {
        let h = try await Harness.demo()
        h.model.diagnosticsSource = FakeSource()
        var written: [(String, String, String, URL)] = []
        h.model.problemMail = { address, subject, body, file in
            written.append((address, subject, body, file))
            return true
        }
        h.model.reportAProblem()
        await h.model.reportByEmail()
        #expect(h.model.problemReport == nil && h.opener.openedWeb.isEmpty && h.opener.revealed.isEmpty)
        let message = try #require(written.first)
        #expect(written.count == 1 && message.0 == "admin@gemgv.com" && message.1 == ProblemReport.emailSubject)
        #expect(message.2.hasPrefix("What happened:") && message.2.contains(FakeSource().about()[0]))
        #expect(message.3.pathExtension == "zip" && FileManager.default.fileExists(atPath: message.3.path))
        // What is attached is the report Export Diagnostics makes, without titles.
        let files = try texts(in: message.3)
        #expect(files["about.txt"]?.contains("VoxCarrel 9.9") == true && files["README.txt"]?.contains(DiagnosticsText.withoutTitles) == true)
    }

    // XD9: a mail program that cannot take the file is given the message without it and
    // the file is shown; with the box unticked no file is written at all.
    @Test func XD9_withoutAMailProgramThatTakesAFileTheMessageIsPlainAndTheFileIsShown() async throws {
        let h = try await Harness.demo()
        h.model.diagnosticsSource = FakeSource()
        var asked = 0
        h.model.problemMail = { _, _, _, _ in
            asked += 1
            return false
        }
        h.model.reportAProblem()
        await h.model.reportByEmail()
        let opened = try #require(h.opener.openedWeb.first)
        #expect(asked == 1 && opened.scheme == "mailto" && opened.absoluteString.hasPrefix("mailto:admin@gemgv.com?subject=VoxCarrel"))
        #expect(opened.absoluteString.contains("body=What%20happened") && !opened.absoluteString.contains(" "))
        #expect(h.opener.revealed.count == 1 && h.opener.revealed.first?.first?.pathExtension == "zip")

        h.model.reportAProblem()
        h.model.setProblemReportAttaches(false)
        #expect(h.model.problemReport?.attachesDiagnostics == false)
        await h.model.reportByEmail()
        #expect(asked == 1 && h.opener.openedWeb.count == 2 && h.opener.revealed.count == 1 && h.model.problemReport == nil)
    }

    // XD7: Acknowledgements opens the file the app carries; a copy that carries none offers nothing.
    @Test func XD7_acknowledgementsOpenTheFileTheAppCarries() async throws {
        let h = try await Harness.demo(start: false)
        // A copy run without its bundle has no file: the command is not offered and does nothing.
        h.model.acknowledgementsFile = nil
        #expect(!h.model.canShowAcknowledgements)
        h.model.showAcknowledgements()
        #expect(h.opener.opened.isEmpty)
        let file = URL(fileURLWithPath: "/Applications/VoxCarrel.app/Contents/Resources/Acknowledgements.txt")
        h.model.acknowledgementsFile = file
        #expect(h.model.canShowAcknowledgements)
        h.model.showAcknowledgements()
        #expect(h.opener.opened == [file] && h.opener.openedWeb.isEmpty)
        #expect(Acknowledgements.commandTitle == "Acknowledgements")
        // The file itself names every library the open app is built on, with its terms.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Acknowledgements.txt")
        let text = try String(contentsOf: source, encoding: .utf8)
        for name in ["GRDB.swift", "ZIPFoundation", "TagLib", "UTF8-CPP", "MOZILLA PUBLIC LICENSE", "Permission is hereby granted"] {
            #expect(text.contains(name), "missing \(name)")
        }
    }

    /// XD7b: every package the app is built with has an entry, with its address and the words
    /// of its licence, and the Apache licence is there once, whole and word for word, with
    /// BookMend's own notice.
    @Test func XD7b_everyPackageIsNamedAndTheApacheLicenceIsWhole() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: app.appendingPathComponent("Resources/Acknowledgements.txt"), encoding: .utf8)
        struct Resolved: Decodable {
            struct Pin: Decodable { var identity: String, location: String }
            var pins: [Pin]
        }
        let resolved = try JSONDecoder().decode(Resolved.self, from: Data(contentsOf: app.appendingPathComponent("Package.resolved")))
        // A new package needs a line here, and its licence in the file.
        let licences = [
            "bookmend": "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION",
            "cxxtaglib": "MOZILLA PUBLIC LICENSE",
            "grdb.swift": "Permission is hereby granted, free of charge",
            "zipfoundation": "Permission is hereby granted, free of charge",
        ]
        #expect(Set(resolved.pins.map(\.identity)) == Set(licences.keys))
        let entries = text.components(separatedBy: "\n" + String(repeating: "=", count: 78) + "\n")
        for pin in resolved.pins {
            let address = pin.location.hasSuffix(".git") ? String(pin.location.dropLast(4)) : pin.location
            let entry = entries.first { $0.contains(address) }
            #expect(entry != nil, "no entry for \(address)")
            #expect(entry?.contains(try #require(licences[pin.identity])) == true, "no licence with \(address)")
        }
        #expect(text.contains("BookMend\nCopyright 2026 gvdb\n\nThe BookMend name and icon are not covered by the Apache 2.0 licence.\n"))
        // From its heading to its last line, as in BookMend's LICENSE.
        let start = try #require(text.range(of: "                                 Apache License\n")?.lowerBound)
        let end = try #require(text.range(of: "   limitations under the License.\n", range: start..<text.endIndex)?.upperBound)
        let hash = SHA256.hash(data: Data(text[start..<end].utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4")
        #expect(text.components(separatedBy: "Apache License\n").count == 2)
    }

    // XD4: how each kind of setting is shown.
    @Test func XD4_settingsAreShownByKind() {
        #expect(DiagnosticsText.shown(true) == "on" && DiagnosticsText.shown(false) == "off")
        #expect(DiagnosticsText.shown(3) == "3" && DiagnosticsText.shown(2.5) == "2.5")
        #expect(DiagnosticsText.shown("/Users/someone/Books") == "text (20 characters)")
        #expect(DiagnosticsText.shown(Data([1, 2, 3])) == "data (3 bytes)")
        #expect(DiagnosticsText.shown(["a", "b"]) == "list (2 items)")
        #expect(DiagnosticsText.shown(["a": 1]) == "table (1 entries)")
        #expect(DiagnosticsText.shown(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
    }

    // XD5: the name the zip is offered under.
    @Test func XD5_theFileIsNamedForTheDay() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        #expect(DiagnosticsText.fileName(on: Date(timeIntervalSince1970: 1_795_651_200), timeZone: utc)
            == "VoxCarrel Diagnostics 2026-11-26.zip")
        #expect(DiagnosticsText.check(nil, includingTitles: false) == DiagnosticsText.nothingFound)
        var report = ReconcileReport(booksWithMissingFiles: [1, 2], untrackedFiles: [URL(fileURLWithPath: "/x/Salt Road.m4b")])
        report.layoutChangeProblem = "Salt Road is in the way"
        let plain = DiagnosticsText.check(report, includingTitles: false)
        #expect(plain.contains("Books with files missing: 2") && plain.contains("Book files no book uses: 1 (m4b 1)"))
        #expect(plain.contains("could not be put right: yes") && !plain.contains("Salt Road"))
        #expect(DiagnosticsText.check(report, includingTitles: true).contains("  Layout: Salt Road is in the way"))
    }
}
