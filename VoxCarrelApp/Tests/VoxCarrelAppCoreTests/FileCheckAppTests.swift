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
        // Every detail the engine gives, as it gives them.
        let details: [FileFault: [String]] = [
            .soundDamaged: [], .indexAtEnd: [],
            .wrongLength: ["says 1:00:00, sound is 0:59:00", "says ?:??:??, sound is 0:59:00"],
            .chaptersDisagree: [
                "QuickTime list has 3 chapters, Nero list 4",
                "chapter 2 starts at 0:10:00 in the QuickTime list, 0:11:00 in the Nero list",
            ],
            .chaptersBroken: [
                "QuickTime list cannot be read", "Nero list cannot be read", "QuickTime list: chapter 12 starts after the end",
                "Nero list: chapter 3 starts before chapter 2", "Nero list: chapter 3 has no length",
                "QuickTime list: chapter 40 has wrapped past 24 hours",
            ],
            .partMissing: ["Track number 3 missing.", "The tags say 5 parts on disc 1 but only 1 file is there."],
            .partDuplicated: ["2 copy.m4a has the same sound as 2.m4a."],
            .partsOrder: ["By track number \"1.m4a\" comes where \"2.m4a\" does by name."],
            .mixedFormats: [
                "2 sample descriptions",
                "Most of the book is mp4a.40.2, 44100 Hz, mono; 3.m4a (mp4a.40.2, 22050 Hz, mono) differ.",
                "Most of the book is mp4a, 0 Hz, 0 channels; 3.m4a (mp4a.40.2, 22050 Hz, mono) differ.",
            ],
        ]
        for (fault, given) in details {
            for raw in given.map(Optional.some) + [nil, "moov packet sample mp4a Nero QuickTime"] {
                for two in [false, true] {
                    let detail = raw.flatMap { AudioFaults.plainDetail($0, of: fault, hasTwoLists: two) }
                    let said = FileCheckText.sentence(FileFinding(fault, detail))
                    #expect(said.count > 20 && said.hasSuffix(".") && !said.contains("..") && !said.contains(":."), "\(said)")
                    for word in ["mp4a", "nero", "quicktime", "moov", "packet", "sample"] {
                        #expect(!said.lowercased().contains(word), "\(fault): \(said)")
                    }
                }
            }
        }
        func said(_ fault: FileFault, _ raw: String) -> String {
            FileCheckText.sentence(FileFinding(fault, AudioFaults.plainDetail(raw, of: fault)))
        }
        #expect(said(.partMissing, "Track number 3 missing.")
            == "A part of this book seems to be missing: Track number 3 missing.")
        #expect(said(.chaptersBroken, "Nero list cannot be read") == "Its chapter list is broken: it cannot be read.")
        #expect(said(.mixedFormats, "Most of the book is mp4a.40.2, 44100 Hz, mono; 3.m4a (mp4a.40.2, 22050 Hz, mono) differ.")
            == "The sound of this book is not all one format, so some players go silent at the change: most of the book is AAC, 44.1 kHz; 3.m4a is AAC, 22.05 kHz.")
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
