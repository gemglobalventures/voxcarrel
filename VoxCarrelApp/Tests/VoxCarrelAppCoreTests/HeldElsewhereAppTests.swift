import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// HA1–HA4: where else a book is held, said by hand in the details pane.
@MainActor
@Suite struct HeldElsewhereAppTests {
    typealias S = HighlightSamples

    private func one(_ h: Harness) async throws -> (id: Int64, title: String) {
        let row = try #require(h.model.rows.first { $0.hasFiles })
        try await h.select(row.book.title)
        return (row.id, row.book.title)
    }

    @Test func HA1_aPlaceAddedByHandIsALineOfTheBookAtOnce() async throws {
        let h = try await Harness.demo()
        let book = try await one(h)
        #expect(h.model.inspectorHeldLines.isEmpty)

        let ends = Date().addingTimeInterval(12 * 86_400 + 3_600)
        await h.model.hold(ExternalCopy(kind: .libby, form: .audio, holding: .borrowed, until: ends), for: [book.id])
        await h.model.hold(ExternalCopy(kind: .kobo, form: .ebook, holding: .purchased), for: [book.id])
        let lines = h.model.inspectorHeldLines
        #expect(lines.map(\.place) == ["Libby · audiobook", "Kobo · ebook"])
        #expect(lines.map(\.status) == ["Borrowed, 12 days left", "Purchased"])
        #expect(lines[0].dates?.hasPrefix("as known ") == true && lines[1].dates == nil && !lines[0].hasEnded)
        #expect(h.model.inspectorOwnershipText == "On Kobo and Libby" || h.model.inspectorOwnershipText == "On Libby and Kobo")
        #expect(try h.book(book.id).externalCopies.count == 2)
    }

    @Test func HA2_aPlaceTheOwnerNamesIsCalledByThatName() async throws {
        let h = try await Harness.demo()
        let book = try await one(h)
        await h.model.hold(ExternalCopy(kind: .other, form: .ebook, placeName: "Humble Bundle", holding: .purchased), for: [book.id])
        #expect(h.model.inspectorHeldLines.map(\.place) == ["Humble Bundle · ebook"])
        #expect(h.model.inspectorOwnershipText == "On Humble Bundle")
        #expect(h.model.rows.first { $0.id == book.id }?.whereaboutsText == "Also on Humble Bundle")
        // With no name it is refused, and said.
        await h.model.hold(ExternalCopy(kind: .other, form: .ebook, placeName: " "), for: [book.id])
        #expect(h.model.alert != nil && h.model.inspectorHeldLines.count == 1)
    }

    @Test func HA3_aPlaceIsTakenAwayAgainButNotTheLastOfABookWithNoFiles() async throws {
        let h = try await Harness.demo()
        let book = try await one(h)
        await h.model.hold(ExternalCopy(kind: .nook, form: .ebook), for: [book.id])
        let line = try #require(h.model.inspectorHeldLines.first)
        #expect(line.status == "Owned")
        await h.model.release(line, ofBook: book.id)
        #expect(h.model.inspectorHeldLines.isEmpty && h.model.alert == nil)

        // A book that is only held somewhere keeps its one place.
        try await h.bringIn([S.kindleBook("Deep Work", author: "Cal Newport", asin: "B00KINDLE01", [S.incoming("1", "Focus.")])])
        let held = try h.id("Deep Work")
        try await h.select("Deep Work")
        let only = try #require(h.model.inspectorHeldLines.first)
        #expect(only.place == "Kindle · ebook" && only.status == "Owned")
        await h.model.release(only, ofBook: held)
        #expect(h.model.alert?.contains("would vanish") == true)
        #expect(try h.book(held).externalCopies.count == 1)
    }

    @Test func HA4_whatTheFormBeginsWithForEachPlace() {
        #expect(ExternalKind.libby.usualHolding == .borrowed && ExternalKind.kobo.usualHolding == .purchased)
        #expect(ExternalKind.spotify.usualHolding == .included && ExternalKind.spotify.usualForm == .audio)
        #expect(ExternalKind.libroFm.usualForm == .audio && ExternalKind.nook.usualForm == .ebook)
        #expect(HeldText.formTitle(.audio) == "Audiobook" && HeldText.formTitle(.ebook) == "Ebook")
    }
}

/// HA5–HA7: a list of books held somewhere, from a file, asked about before anything changes.
@MainActor
@Suite struct HeldListAppTests {
    private func file(_ text: String) throws -> URL {
        let url = try makeTempDir().appendingPathComponent("library.csv")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func HA5_theListIsReadAndAskedAboutAndOnlyAYesChangesAnything() async throws {
        let h = try await Harness.demo()
        let have = try #require(h.model.rows.first { $0.hasFiles })
        let author = have.book.authors.first ?? ""
        let before = h.model.rows.count
        let list = try file("Title,Authors,Purchase Date\n\"\(have.book.title)\",\"\(author)\",2021-03-09\nNot Here Yet,Someone New,2022-01-02\n")

        await h.model.beginHeldList(fromFile: list)
        let offer = try #require(h.model.heldListOffer)
        #expect(offer.title == "Bring in 2 books from Libro.fm?")
        #expect(offer.message.contains("1 book you already have will be marked as on Libro.fm."))
        #expect(offer.message.contains("1 book will be added as held there") && offer.message.hasSuffix("No file is changed."))
        #expect(h.model.rows.count == before && !h.model.canBringInHeldList)

        h.model.cancelHeldList()
        #expect(h.model.heldListOffer == nil && h.model.rows.count == before)
        #expect(try h.book(have.id).externalCopies.isEmpty)

        await h.model.beginHeldList(fromFile: list)
        await h.model.confirmHeldList()
        #expect(h.model.heldListOffer == nil && h.model.rows.count == before + 1)
        let copy = try #require(try h.book(have.id).externalCopies.first)
        #expect(copy.kind == .libroFm && copy.form == .audio && copy.holding == .purchased && copy.since != nil)
        let added = try #require(h.model.rows.first { $0.book.title == "Not Here Yet" })
        #expect(!added.hasFiles && added.whereaboutsText == "On Libro.fm, not on this Mac")
    }

    @Test func HA6_aFileThatIsNoListAndOneWithNothingNewAreSaidAndNothingIsAsked() async throws {
        let h = try await Harness.demo()
        await h.model.beginHeldList(fromFile: try file("Name,Price\nA,1\n"))
        #expect(h.model.heldListOffer == nil && h.model.alert?.contains("not a list of books") == true)
        h.model.alert = nil
        await h.model.beginHeldList(fromFile: try file("Title,Authors\n"))
        #expect(h.model.heldListOffer == nil && h.model.alert == "That file lists no books.")
        h.model.alert = nil

        let list = try file("Title,Authors\nOnly Once,An Author\n")
        await h.model.beginHeldList(fromFile: list)
        await h.model.confirmHeldList()
        await h.model.beginHeldList(fromFile: list)
        #expect(h.model.heldListOffer == nil)
        #expect(h.model.alert == "Every book in that file is already marked as on Libro.fm.")
    }
}
