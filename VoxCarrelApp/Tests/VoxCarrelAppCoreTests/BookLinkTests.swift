import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Links that name a book, voxcarrel://book/<id>. BL1 to BL14.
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

    /// The book the link names is somewhere other than the edited one.
    private func another(_ h: Harness, than edited: Int64) throws -> Int64 {
        try #require(h.model.rows.map(\.id).first { $0 != edited })
    }

    @Test func BL10_aLinkToAnotherBookAsksBeforeLeavingUnsavedEdits() async throws {
        let h = try await Harness.demo()
        let edited = try await h.edit("Quiet Rivers", newTitle: "Quieter Rivers")
        let other = try another(h, than: edited)
        #expect(await h.model.openBookLink(BookLink.url(forBook: other)))
        await h.model.settle()
        #expect(h.model.prompt == .unsavedChanges)
        #expect(h.model.selection == [edited])
        #expect(h.draft?.title == "Quieter Rivers")
        #expect(h.draft?.isDirty == true)
    }

    @Test func BL11_aLinkToABookNotShownAsksBeforeLeavingUnsavedEdits() async throws {
        let h = try await Harness.demo()
        let edited = try await h.edit("Quiet Rivers", newTitle: "Quieter Rivers")
        let other = try another(h, than: edited)
        h.model.searchText = "Quiet Rivers"
        await h.model.settle()
        #expect(!h.model.rows.contains { $0.id == other })
        #expect(h.model.prompt == nil)
        #expect(await h.model.openBookLink(BookLink.url(forBook: other)))
        await h.model.settle()
        #expect(h.model.prompt == .unsavedChanges)
        #expect(h.model.selection == [edited])
        #expect(h.draft?.title == "Quieter Rivers")
        #expect(h.draft?.isDirty == true)
    }

    @Test func BL12_aLinkToTheBookBeingEditedChangesNothing() async throws {
        let h = try await Harness.demo()
        let edited = try await h.edit("Quiet Rivers", newTitle: "Quieter Rivers")
        #expect(await h.model.openBookLink(BookLink.url(forBook: edited)))
        await h.model.settle()
        #expect(h.model.prompt == nil)
        #expect(h.model.selection == [edited])
        #expect(h.draft?.title == "Quieter Rivers")
    }

    @Test func BL13_aLinkWhileTheUnsavedQuestionIsUpDoesNothing() async throws {
        let h = try await Harness.demo()
        let edited = try await h.edit("Quiet Rivers", newTitle: "Quieter Rivers")
        let other = try another(h, than: edited)
        h.model.requestSelection([other], anchor: other)
        #expect(h.model.prompt == .unsavedChanges)
        let list = h.model.sidebarSelection
        #expect(await h.model.openBookLink(BookLink.url(forBook: other)))
        await h.model.settle()
        #expect(h.model.prompt == .unsavedChanges)
        #expect(h.model.selection == [edited])
        #expect(h.model.sidebarSelection == list)
        #expect(h.draft?.title == "Quieter Rivers")
    }

    @Test func BL14_aBookNotInTheListShownIsFoundInAllBooks() async throws {
        let h = try await Harness.demo()
        h.model.sidebarSelection = .ebooks
        await h.model.settle()
        let shown = Set(h.model.rows.map(\.id))
        let book = try #require(try h.store().books().first { !shown.contains($0.id ?? 0) && !$0.isHidden })
        let id = try #require(book.id)
        #expect(await h.model.openBookLink(BookLink.url(forBook: id)))
        await h.model.settle()
        #expect(h.model.selection == [id])
        #expect(h.model.sidebarSelection == .allBooks)
    }

    @Test func aBookWithoutFilesIsOpenedInItsOwnList() async throws {
        let h = try await Harness.demo()
        let store = try h.store()
        var read = Book(metadata: BookMetadata(title: "Borrowed Years", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        read.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .readNotOwned)]
        let readId = try #require(try store.insert(read, files: []).id)
        var wished = Book(metadata: BookMetadata(title: "Moonlit Wish", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        wished.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .wished)]
        let wishedId = try #require(try store.insert(wished, files: []).id)
        await h.model.reloadAll()
        #expect(!h.model.showsBooksWithoutFiles)
        #expect(await h.model.openBookLink(BookLink.url(forBook: readId)))
        for _ in 0..<200 where h.model.selection != [readId] { try await Task.sleep(for: .milliseconds(25)) }
        #expect(h.model.sidebarSelection == .readNotOwned && h.model.selection == [readId])
        #expect(await h.model.openBookLink(BookLink.url(forBook: wishedId)))
        for _ in 0..<200 where h.model.selection != [wishedId] { try await Task.sleep(for: .milliseconds(25)) }
        #expect(h.model.sidebarSelection == .wishList && h.model.selection == [wishedId])
        #expect(AppModel.listShowing(read, withoutFiles: true) == .allBooks)
    }
}
