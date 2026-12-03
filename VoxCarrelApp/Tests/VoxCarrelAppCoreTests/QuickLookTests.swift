import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// QL1–QL2: Quick Look on the files of the selected books.
@MainActor
@Suite struct QuickLookTests {
    /// The file Quick Look should show of a book: its ebook when it has one, else its audio.
    private func expected(_ h: Harness, _ id: Int64) throws -> URL? {
        let files = try h.store().files(bookId: id).sorted { $0.position < $1.position }
        let file = files.first { $0.role == .ebook } ?? files.first { $0.role == .audio }
        return file.map { h.root.appendingPathComponent($0.path) }
    }

    @Test func QL1_theFilesOfTheBooksAreShownAndPuttingItAwayClosesIt() async throws {
        let h = try await Harness.demo()
        let withFiles = h.model.rows.filter { $0.hasFiles }
        let one = try #require(withFiles.first)
        let two = try #require(withFiles.dropFirst().first)
        #expect(h.model.canQuickLook([one.id]) && !h.model.canQuickLook([]))

        await h.model.toggleQuickLook(for: [one.id])
        let shown = try #require(h.model.quickLookURL)
        #expect(shown.standardizedFileURL.path == (try #require(try expected(h, one.id))).standardizedFileURL.path)
        #expect(h.model.quickLookURLs == [shown] && FileManager.default.fileExists(atPath: shown.path))
        // Asked again while it shows, it is put away; and so it can still be asked.
        #expect(h.model.canQuickLook([one.id]))
        await h.model.toggleQuickLook(for: [one.id])
        #expect(h.model.quickLookURL == nil && h.model.quickLookURLs.isEmpty)

        // Several books: a file of each, in the order they are listed.
        await h.model.toggleQuickLook(for: [two.id, one.id])
        let listed = h.model.rows.map(\.id).filter { [one.id, two.id].contains($0) }
        let wanted = try listed.compactMap { try expected(h, $0)?.standardizedFileURL.path }
        #expect(h.model.quickLookURLs.map(\.standardizedFileURL.path) == wanted && wanted.count == 2)
        #expect(h.model.quickLookURL == h.model.quickLookURLs.first)
        h.model.closeQuickLook()
        #expect(h.model.quickLookURL == nil && h.model.alert == nil)
    }

    @Test func QL2_aBookWithNoFileHereHasNothingToLookAt() async throws {
        let h = try await Harness.demo()
        typealias S = HighlightSamples
        try await h.bringIn([S.kindleBook("Deep Work", author: "Cal Newport", asin: "B00KINDLE01", [S.incoming("1", "Focus.")])])
        let held = try #require(h.model.rows.first { !$0.hasFiles && !$0.isMissing })
        #expect(!h.model.canQuickLook([held.id]))
        await h.model.toggleQuickLook(for: [held.id])
        #expect(h.model.quickLookURL == nil && h.model.alert == nil)
        // Among books that have files it is passed over.
        let other = try #require(h.model.rows.first { $0.hasFiles })
        #expect(h.model.canQuickLook([held.id, other.id]))
        await h.model.toggleQuickLook(for: [held.id, other.id])
        #expect(h.model.quickLookURLs.count == 1)
    }
}
