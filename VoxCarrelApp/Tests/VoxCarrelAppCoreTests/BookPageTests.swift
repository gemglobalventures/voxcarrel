import Foundation
import Testing
import VoxCarrelCore
@testable import VoxCarrelAppCore

/// The page a book is shown on, and the way from it to the form that edits the book.
@MainActor
@Suite struct BookPageTests {
    private func page(_ change: (inout Book) -> Void) async throws -> BookPage {
        let h = try await Harness.demo()
        h.model.select([try h.id("Salt Road")])
        await h.model.settle()
        var detail = try #require(h.detail)
        change(&detail.row.book)
        return BookPage(detail)
    }

    // MARK: What the page says

    @Test func aDescriptionIsShownAsTextNotMarkup() async throws {
        let page = try await page { $0.summary = "<p><i>Salt Road</i> is first &amp; best.</p><p>It goes on.</p>" }
        #expect(page.description?.contains("<") == false)
        #expect(page.description?.hasPrefix("Salt Road is first & best.") == true)
        #expect(page.description?.hasSuffix("It goes on.") == true)
    }

    @Test func aDescriptionOfOnlyMarkupIsNone() async throws {
        #expect(try await page { $0.summary = "<p> </p><br/>" }.description == nil)
        #expect(try await page { $0.summary = nil }.description == nil)
    }

    @Test func whatIsNotKnownIsLeftOut() async throws {
        let page = try await page {
            $0.subtitle = " "; $0.authors = []; $0.narrators = []; $0.series = nil; $0.year = nil
            $0.publisher = nil; $0.genres = []; $0.durationSeconds = nil; $0.pageCount = nil; $0.wordCount = nil
        }
        #expect(page.subtitle == nil && page.readBy == nil && page.seriesText == nil && page.authors.isEmpty)
        #expect(page.genres.isEmpty)
        #expect(page.facts.allSatisfy { !$0.value.isEmpty })
        #expect(!page.facts.contains { $0.name == "Published" })
    }

    @Test func theSeriesAndTheReaderAreSaidInWords() async throws {
        let page = try await page {
            $0.series = "Tidewater Chronicles"; $0.seriesNumber = "1"; $0.narrators = ["Ann Lee", "Bo Marsh"]
            $0.year = 1998; $0.publisher = "Harbour Press"
        }
        #expect(page.seriesText == "Tidewater Chronicles, book 1")
        #expect(page.readBy == "Read by Ann Lee and Bo Marsh")
        #expect(page.facts.contains(BookPage.Fact(name: "Published", value: "1998, Harbour Press")))
    }

    // MARK: The page and the form

    private func one(_ title: String = "Salt Road") async throws -> Harness {
        let h = try await Harness.demo()
        h.model.select([try h.id(title)])
        await h.model.settle()
        return h
    }

    @Test func aBookIsShownBeforeItIsEdited() async throws {
        let h = try await one()
        #expect(h.model.showsBookPage)
        h.model.beginEditingBook()
        #expect(!h.model.showsBookPage)
        h.model.cancelEditingBook()
        #expect(h.model.showsBookPage)
    }

    @Test func cancelPutsBackWhatWasTyped() async throws {
        let h = try await one()
        h.model.beginEditingBook()
        h.model.updateDraft { $0.title = "Other" }
        h.model.cancelEditingBook()
        #expect(h.model.showsBookPage && !h.model.hasUnsavedChanges)
        #expect(h.draft?.title == "Salt Road")
    }

    @Test func savingGoesBackToThePage() async throws {
        let h = try await one()
        h.model.beginEditingBook()
        h.model.updateDraft { $0.title = "Salt Road Again" }
        await h.model.save()
        #expect(h.model.showsBookPage)
        #expect(h.detail?.row.book.title == "Salt Road Again")
    }

    @Test func anotherBookIsShownAsAPage() async throws {
        let h = try await one()
        h.model.beginEditingBook()
        h.model.select([try h.id("Quiet Rivers")])
        await h.model.settle()
        #expect(h.model.showsBookPage)
    }

    /// An edit made from the page (a cover dropped on it) is never out of sight.
    @Test func unsavedEditsAlwaysShowTheForm() async throws {
        let h = try await one()
        h.model.updateDraft { $0.title = "Other" }
        #expect(!h.model.showsBookPage)
    }

    @Test func booksCanOpenReadyToEdit() async throws {
        let h = try await one()
        #expect(!h.model.opensBooksReadyToEdit)
        h.model.opensBooksReadyToEdit = true
        #expect(!h.model.showsBookPage)
        #expect(h.relaunched().opensBooksReadyToEdit)
    }

    @Test func aStarOnThePageIsKeptAtOnceAndCanBeUndone() async throws {
        let h = try await one()
        let before = try #require(h.detail?.row.book.rating)
        let star = before == 4 ? 5 : 4
        await h.model.rateInspectedBook(star)
        #expect(h.detail?.row.book.rating == star)
        #expect(h.model.showsBookPage && !h.model.hasUnsavedChanges)
        // The same star again takes the rating away.
        await h.model.rateInspectedBook(star)
        #expect(h.detail?.row.book.rating == 0)
        await h.model.undo()
        #expect(h.detail?.row.book.rating == star)
    }

    @Test func anAuthorLeadsToTheirBooks() async throws {
        let h = try await one()
        let author = try #require(h.detail?.row.book.authors.first)
        h.model.showBooks(byAuthor: author)
        #expect(h.model.sidebarSelection == .browse(.authors, author))
        h.model.showBooks(byAuthor: "Nobody at All")
        #expect(h.model.sidebarSelection == .browse(.authors, author))
    }
}
