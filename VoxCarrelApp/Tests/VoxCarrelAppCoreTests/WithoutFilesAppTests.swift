import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Books read and not owned, and books wished for: their lists, the switch that puts them
/// among the others, and the words that name them.
@MainActor
@Suite struct WithoutFilesAppTests {
    /// Puts a book with no files in the library, as the reading history import leaves it.
    @discardableResult
    private func add(
        _ h: Harness, _ title: String, by author: String = "Wren Halloway", as holding: Holding,
        hidden: Bool = false, workKey: String? = nil
    ) async throws -> Int64 {
        var book = Book(metadata: BookMetadata(title: title, authors: [author]), folderPath: nil, needsAttention: false)
        book.isHidden = hidden
        book.workKey = workKey
        let place = holding == .wished ? "Goodreads" : "StoryGraph"
        book.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: place, holding: holding)]
        let id = try #require(try h.store().insert(book, files: []).id)
        await h.model.reloadAll()
        return id
    }

    /// An ordinary book, held on Audible, so that the library has one of its own.
    private func addOwned(_ h: Harness) async throws {
        var book = Book(metadata: BookMetadata(title: "Harbour Lights", authors: ["Ines Calloway"]), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .audible, form: .audio, store: "uk")]
        _ = try h.store().insert(book, files: [])
        await h.model.reloadAll()
    }

    @Test func theListsAppearOnlyWhenTheyHaveBooks() async throws {
        let h = try await Harness.empty()
        #expect(!h.model.libraryEntries.contains(.wishList) && !h.model.libraryEntries.contains(.readNotOwned))
        try await add(h, "Moonlit Wish", as: .wished)
        #expect(h.model.libraryEntries.contains(.wishList) && !h.model.libraryEntries.contains(.readNotOwned))
        #expect(h.model.title(of: .wishList) == "Wish List" && h.model.title(of: .readNotOwned) == "Read, Not Owned")
        try await add(h, "Borrowed Years", as: .readNotOwned)
        #expect(h.model.libraryEntries.contains(.readNotOwned))
    }

    @Test func allBooksLeavesThemOut() async throws {
        let h = try await Harness.empty()
        try await addOwned(h)
        let wished = try await add(h, "Moonlit Wish", as: .wished)
        let worker = try #require(h.model.worker)
        #expect(try await !worker.rows(for: .allBooks, search: "").contains { $0.id == wished })
        #expect(h.model.sidebar.counts[.allBooks] == 1)
        #expect(!h.titles.contains("Moonlit Wish"))
    }

    @Test func theSwitchPutsThemInAndIsRemembered() async throws {
        let h = try await Harness.empty()
        try await addOwned(h)
        let wished = try await add(h, "Moonlit Wish", as: .wished)
        #expect(!h.model.showsBooksWithoutFiles)
        h.model.showsBooksWithoutFiles = true
        await h.model.settle()
        let worker = try #require(h.model.worker)
        #expect(try await worker.rows(for: .allBooks, search: "").contains { $0.id == wished })
        #expect(h.model.sidebar.counts[.allBooks] == 2)
        #expect(h.titles.contains("Moonlit Wish"))
        #expect(h.relaunched().showsBooksWithoutFiles)
        h.model.showsBooksWithoutFiles = false
        await h.model.settle()
        #expect(!h.titles.contains("Moonlit Wish") && h.model.sidebar.counts[.allBooks] == 1)
        #expect(!h.relaunched().showsBooksWithoutFiles)
    }

    @Test func theirOwnListsIgnoreTheSwitch() async throws {
        let h = try await Harness.empty()
        let wished = try await add(h, "Moonlit Wish", as: .wished)
        let read = try await add(h, "Borrowed Years", as: .readNotOwned)
        let worker = try #require(h.model.worker)
        for shown in [false, true] {
            h.model.showsBooksWithoutFiles = shown
            await h.model.settle()
            #expect(try await worker.rows(for: .wishList, search: "").map(\.id) == [wished])
            #expect(try await worker.rows(for: .readNotOwned, search: "").map(\.id) == [read])
            #expect(try await worker.rows(for: .wishList, search: "moonlit").map(\.id) == [wished])
            #expect(try await worker.shownBooks(for: .readNotOwned, search: "").rows.map(\.id) == [read])
            #expect(h.model.sidebar.wishListCount == 1 && h.model.sidebar.readNotOwnedCount == 1)
        }
    }

    @Test func searchAndBrowseFollowTheSwitch() async throws {
        let h = try await Harness.empty()
        try await addOwned(h)
        try await add(h, "Moonlit Wish", by: "Wren Halloway", as: .wished)
        #expect(h.model.sidebar.browse[.authors]?.contains("Wren Halloway") != true)
        h.model.searchText = "Moonlit"
        await h.model.settle()
        #expect(h.titles.isEmpty)
        h.model.showsBooksWithoutFiles = true
        await h.model.settle()
        #expect(h.titles == ["Moonlit Wish"])
        #expect(h.model.sidebar.browse[.authors]?.contains("Wren Halloway") == true)
        h.model.showsBooksWithoutFiles = false
        await h.model.settle()
        #expect(h.titles.isEmpty)
        #expect(h.model.sidebar.browse[.authors]?.contains("Wren Halloway") != true)
    }

    @Test func anImportOrMatchStillFindsAWishedBookWhileTheSwitchIsOff() async throws {
        let h = try await Harness.empty()
        let wished = try await add(h, "Moonlit Wish", as: .wished)
        #expect(!h.model.showsBooksWithoutFiles)
        h.model.beginAddHeldBook()
        var held = NewHeldBook()
        held.title = "Moonlit Wish"
        held.authors = "Wren Halloway"
        await h.model.addHeldBook(held, copy: ExternalCopy(kind: .audible, form: .audio, store: "uk"))
        let same = try h.store().books().filter { $0.title == "Moonlit Wish" }
        #expect(same.map(\.id) == [wished])
    }

    @Test func ownedAsSaysWhatItIs() async throws {
        let h = try await Harness.empty()
        try await add(h, "Moonlit Wish", as: .wished)
        try await add(h, "Borrowed Years", as: .readNotOwned)
        let worker = try #require(h.model.worker)
        let wish = try #require(try await worker.rows(for: .wishList, search: "").first)
        let read = try #require(try await worker.rows(for: .readNotOwned, search: "").first)
        #expect(wish.ownedAsText == "wish list" && read.ownedAsText == "read, not owned")
        #expect(wish.ownedKinds.isEmpty && wish.whereaboutsText == nil)
        #expect(wish.coverLabel == "Wish List" && read.coverLabel == "Read")
    }

    @Test func aSavedBookIsStillCalledSaved() async throws {
        let h = try await Harness.empty()
        var book = Book(metadata: BookMetadata(title: "Kept For Later", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .saved)]
        _ = try h.store().insert(book, files: [])
        await h.model.reloadAll()
        let worker = try #require(h.model.worker)
        let row = try #require(try await worker.rows(for: .allBooks, search: "").first)
        #expect(row.ownedAsText == nil && row.coverLabel == nil)
        #expect(Holding.saved.title == "Saved" && row.book.externalCopies[0].status() == "Saved")
        #expect(row.whereaboutsText == "On Kindle, not on this Mac")
    }

    @Test func aHiddenWishedBookIsNotCountedNorListed() async throws {
        let h = try await Harness.empty()
        try await add(h, "Moonlit Wish", as: .wished, hidden: true)
        try await add(h, "Borrowed Years", as: .readNotOwned, hidden: true)
        #expect(h.model.sidebar.wishListCount == 0 && h.model.sidebar.readNotOwnedCount == 0)
        #expect(!h.model.libraryEntries.contains(.wishList) && !h.model.libraryEntries.contains(.readNotOwned))
        let worker = try #require(h.model.worker)
        #expect(try await worker.rows(for: .wishList, search: "").isEmpty)
    }

    @Test func otherEditionsLeaveOutBooksNotOwnedWhileTheSwitchIsOff() async throws {
        let h = try await Harness.empty()
        var owned = Book(metadata: BookMetadata(title: "Tide Table", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        owned.externalCopies = [ExternalCopy(kind: .audible, form: .audio, store: "uk")]
        owned.workKey = "tide"
        let ownedId = try #require(try h.store().insert(owned, files: []).id)
        let wished = try await add(h, "Tide Table (ebook)", as: .wished, workKey: "tide")
        try await h.model.worker?.setShowsBooksWithoutFiles(false)
        var detail = try #require(try await h.model.worker?.detail(bookId: ownedId))
        #expect(detail.otherEditions.isEmpty)
        // A book that is not owned itself still names its other edition.
        detail = try #require(try await h.model.worker?.detail(bookId: wished))
        #expect(detail.otherEditions.count == 1)
        h.model.showsBooksWithoutFiles = true
        await h.model.settle()
        detail = try #require(try await h.model.worker?.detail(bookId: ownedId))
        #expect(detail.otherEditions.count == 1)
    }

    @Test func aWishedBookCanBeRatedAndStaysOnItsList() async throws {
        let h = try await Harness.empty()
        let id = try await add(h, "Moonlit Wish", as: .wished)
        h.model.sidebarSelection = .wishList
        await h.model.settle()
        h.model.click(id, modifiers: [])
        await h.model.settle()
        #expect(h.detail?.row.id == id)
        h.model.updateDraft { $0.rating = 4 }
        await h.model.save()
        #expect(try h.book(id).rating == 4 && h.book(id).notOwned == .wished)
        #expect(h.model.sidebarSelection == .wishList && h.model.rows.map(\.id) == [id])
        #expect(h.model.sidebar.wishListCount == 1)
    }

    @Test func aLibraryOfBooksWithoutFilesIsNotEmpty() async throws {
        let h = try await Harness.empty()
        #expect(h.model.emptyState == .emptyLibrary)
        try await add(h, "Moonlit Wish", as: .wished)
        #expect(h.model.sidebar.counts[.allBooks] == 0)
        #expect(h.model.emptyState != nil && h.model.emptyState != .emptyLibrary)
    }
}
