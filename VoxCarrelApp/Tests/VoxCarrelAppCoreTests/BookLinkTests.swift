import Foundation
import Testing
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Links that name a book, voxcarrel://book/<id>. BL1 to BL6.
@MainActor
@Suite struct BookLinkTests {
    @Test func BL1_aBookLinkGivesItsId() throws {
        #expect(BookLink.bookId(from: try #require(URL(string: "voxcarrel://book/42"))) == 42)
        #expect(BookLink.bookId(from: try #require(URL(string: "VOXCARREL://Book/42"))) == 42)
        #expect(BookLink.bookId(from: try #require(URL(string: "voxcarrel://book/42/"))) == 42)
    }

    @Test func BL2_otherLinksGiveNothing() throws {
        let others = [
            "voxcarrel://licence?file=x", "voxcarrel://book/", "voxcarrel://book/abc",
            "voxcarrel://book/-1", "voxcarrel://book/0", "voxcarrel://book/3/../licence",
            "voxcarrel://book/3/x", "https://book/3", "file:///tmp/book/3",
            "voxcarrel://book/99999999999999999999", "voxcarrel://book/42?x=1", "voxcarrel:book/42",
            "voxcarrel://book/\u{FF14}\u{FF12}",
        ]
        for text in others {
            let url = try #require(URL(string: text))
            #expect(BookLink.bookId(from: url) == nil, "\(text)")
        }
    }

    @Test func BL3_theLinkForABookReadsBack() {
        #expect(BookLink.bookId(from: BookLink.url(forBook: 7)) == 7)
    }

    @Test func BL4_openingALinkSelectsTheBook() async throws {
        let h = try await Harness.demo()
        let id = try #require(h.model.rows.last?.id)
        #expect(await h.model.openBookLink(BookLink.url(forBook: id)))
        #expect(h.model.selection == [id])
    }

    @Test func BL5_aBookNotHereIsSaidAndNothingIsSelected() async throws {
        let h = try await Harness.demo()
        let before = h.model.selection
        let list = h.model.sidebarSelection
        #expect(await h.model.openBookLink(BookLink.url(forBook: 999_999)))
        #expect(h.model.alert == "That book is not in this library.")
        #expect(h.model.selection == before)
        #expect(h.model.sidebarSelection == list)
    }

    @Test func BL6_aLicenceLinkIsNotTaken() async throws {
        let h = try await Harness.demo()
        let url = try #require(URL(string: "voxcarrel://licence?file=x"))
        #expect(await h.model.openBookLink(url) == false)
    }

    @Test func BL7_aLinkGivenBeforeTheLibraryIsTriedWaitsForIt() async throws {
        let h = try await Harness.demo(start: false)
        let id = try h.id("Quiet Rivers")
        #expect(await h.model.openBookLink(BookLink.url(forBook: id)))
        #expect(h.model.selection.isEmpty)
        await h.model.start()
        await h.model.latestInspectorRefresh?.value
        for _ in 0..<200 where h.model.selection != [id] { try await Task.sleep(for: .milliseconds(25)) }
        #expect(h.model.selection == [id])
    }

    @Test func BL8_aLinkWithNoLibraryOpenSaysSoAndSelectsNothing() async throws {
        let h = try Harness(root: try makeTempDir(), choose: false)
        await h.model.start()
        #expect(await h.model.openBookLink(BookLink.url(forBook: 1)))
        #expect(h.model.alert == "Open a library to see that book.")
        #expect(h.model.selection.isEmpty)
    }

    @Test func BL9_aHiddenBookIsNotHereWhileHiddenBooksAreNotShown() async throws {
        let h = try await Harness.demo()
        let id = try h.id("Quiet Rivers")
        await h.model.toggleHidden(for: try await h.select(["Quiet Rivers"]))
        await h.model.settle()
        #expect(h.model.showsHiddenBooks == false)
        #expect(h.model.selection.isEmpty)
        #expect(await h.model.openBookLink(BookLink.url(forBook: id)))
        #expect(h.model.alert == "That book is not in this library.")
        #expect(h.model.selection.isEmpty)
    }
}
