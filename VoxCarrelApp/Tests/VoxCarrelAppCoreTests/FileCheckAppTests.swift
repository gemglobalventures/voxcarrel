import Foundation
import os
import Testing
@testable import VoxCarrelAppCore
import VoxCarrelCore
import ZIPFoundation

/// Check Files in the app: what it says, where its findings show, and that it can be stopped.
@MainActor
@Suite struct FileCheckAppTests {
    /// A book of the demo library with audio, and where that audio is.
    func audiobook(_ h: Harness) throws -> (id: Int64, url: URL) {
        for row in h.model.rows {
            if let url = try h.fileURLs(row.id).first(where: { ["m4b", "mp3"].contains($0.pathExtension.lowercased()) }) {
                return (row.id, url)
            }
        }
        throw CocoaError(.fileNoSuchFile)
    }

    // FA1
    @Test func FA1_theCheckSaysWhatItCameToAndListsWhatItFinds() async throws {
        let h = try await Harness.demo()
        #expect(h.model.canCheckFiles)
        await h.model.checkFiles()
        let first = try #require(h.model.alert)
        #expect(first.contains("checked.") && first.hasSuffix("Nothing wrong was found."))
        #expect(!h.model.isCheckingFiles && h.model.busyLabel == nil)
        #expect(!h.model.sidebar.tidy.contains { $0.check == .filesWillNotOpen })

        // Nothing has changed: nothing is read again, and that is said.
        h.model.alert = nil
        await h.model.checkFiles()
        #expect(h.model.alert?.contains("None has changed since it was last checked.") == true)

        // A file loses its second half.
        let book = try audiobook(h)
        let whole = try Data(contentsOf: book.url)
        try whole.prefix(max(16, whole.count / 2)).write(to: book.url)
        h.model.alert = nil
        await h.model.checkFiles()
        let said = try #require(h.model.alert)
        #expect(said.contains("Something is wrong with a file of one book."))
        #expect(h.model.sidebar.tidy.first { $0.check == .filesWillNotOpen }?.count == 1)
        let title = try h.book(book.id).title
        _ = try await h.select(title)
        let file = try #require(h.detail?.files.first { $0.url == book.url })
        #expect(file.checkFindingTexts.count == 1 && !file.checkFindingTexts[0].isEmpty)
    }

    // FA2
    @Test func FA2_everyFaultHasASentence() {
        for fault in FileFault.allCases {
            let bare = FileCheckText.sentence(FileFinding(fault))
            let detailed = FileCheckText.sentence(FileFinding(fault, "It has no contents list."))
            #expect(bare.count > 20 && bare.hasSuffix(".") && !bare.contains(".."), "\(fault): \(bare)")
            #expect(detailed.hasSuffix(".") && !detailed.contains(".."), "\(fault): \(detailed)")
        }
    }

    @Test func AM10_eachNewFaultHasASentence() {
        let new: [FileFault] = [
            .soundDamaged, .mixedFormats, .indexAtEnd, .wrongLength, .chaptersDisagree, .chaptersBroken,
            .partMissing, .partDuplicated, .partsOrder,
        ]
        for fault in new {
            let said = FileCheckText.sentence(FileFinding(fault)).lowercased()
            #expect(!said.isEmpty)
            for word in ["moov", "packet", "sample"] { #expect(!said.contains(word), "\(fault): \(said)") }
        }
        #expect(FileCheckText.sentence(FileFinding(.partMissing, "Track number 3 missing."))
            == "A part of this book seems to be missing: Track number 3 missing.")
    }

    // FA3
    @Test func FA3_theOutcomeCountsWhatWasReadPassedOverAndStopped() {
        var report = FileCheckReport()
        report.read = 3
        report.unchanged = 197
        #expect(FileCheckText.outcome(report) == "200 files checked: 3 read now, and 197 not changed since last time. Nothing wrong was found.")
        report.away = 2
        report.booksWithFaults = [4, 9]
        #expect(FileCheckText.outcome(report).contains("2 files could not be reached"))
        #expect(FileCheckText.outcome(report).contains("files of 2 books"))
        report.stopped = true
        #expect(FileCheckText.outcome(report).hasPrefix("Stopped. 200 files checked so far"))
        #expect(FileCheckText.progress(0, of: 5) == "Checking files: 1 of 5…")
    }

    // FA4
    @Test func FA4_anEbookWithSomethingMendableIsRepairedFromItsFileRow() async throws {
        let h = try await Harness.demo(start: false)
        let trashed = OSAllocatedUnfairLock(initialState: [String]())
        h.model.trashItem = { url in
            trashed.withLock { $0.append(url.lastPathComponent) }
            try FileManager.default.removeItem(at: url)
        }
        await h.model.start()
        // An EPUB of the demo library gains a picture its list does not name.
        var found: (id: Int64, url: URL)?
        for row in h.model.rows {
            if let url = try h.fileURLs(row.id).first(where: { $0.pathExtension.lowercased() == "epub" }) {
                found = (row.id, url)
                break
            }
        }
        let book = try #require(found)
        do {
            let archive = try Archive(url: book.url, accessMode: .update)
            let data = Data([0x89, 0x50, 0x4E, 0x47])
            try archive.addEntry(with: "left-over.png", type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        await h.model.checkFiles()
        #expect(h.model.sidebar.tidy.first { $0.check == .ebookFaults }?.count == 1)
        _ = try await h.select(try h.book(book.id).title)
        let file = try #require(h.detail?.files.first { $0.url == book.url })
        #expect(file.canBeRepaired && h.model.canRepairEbooks)

        h.model.alert = nil
        await h.model.repairEbook(fileId: file.id)
        let said = try #require(h.model.alert)
        #expect(said.hasPrefix("Mended: files missing from its list.") && said.hasSuffix("The file as it was is in the Trash."))
        #expect(trashed.withLock { $0 } == [book.url.lastPathComponent])
        #expect(!h.model.sidebar.tidy.contains { $0.check == .ebookFaults })
        let after = try #require(h.detail?.files.first { $0.url == book.url })
        #expect(!after.canBeRepaired && after.checkFindingTexts.isEmpty)
    }

    // FA5
    @Test func FA5_whatIsSaidWhenAnEbookIsNotMended() {
        #expect(FileCheckText.notRepaired(.nothingToMend).hasSuffix("The file is as it was."))
        #expect(FileCheckText.notRepaired(.notAsExpected("x")).contains("thrown away"))
        let kept = EbookRepairReport(mended: [], remaining: [FileFinding(.details)], keptAt: URL(fileURLWithPath: "/tmp/a.epub"))
        let said = FileCheckText.repaired(kept)
        #expect(said.hasPrefix("Nothing in this ebook could be mended safely.") && said.contains("/tmp/a.epub") && said.contains("One thing found is left"))
    }
}
