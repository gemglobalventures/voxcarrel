import Foundation
import Testing

@testable import VoxCarrelAppCore

/// Links that name a book, voxcarrel://book/<id>. BL1 to BL6.
@MainActor
@Suite struct BookLinkTests {
    @Test func BL1_aBookLinkGivesItsId() throws {
        #expect(BookLink.bookId(from: try #require(URL(string: "voxcarrel://book/42"))) == 42)
        #expect(BookLink.bookId(from: try #require(URL(string: "VOXCARREL://Book/42"))) == 42)
    }

    @Test func BL2_otherLinksGiveNothing() throws {
        let others = [
            "voxcarrel://licence?file=x", "voxcarrel://book/", "voxcarrel://book/abc",
            "voxcarrel://book/-1", "voxcarrel://book/0", "voxcarrel://book/3/../licence",
            "voxcarrel://book/3/x", "https://book/3", "file:///tmp/book/3",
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
}
