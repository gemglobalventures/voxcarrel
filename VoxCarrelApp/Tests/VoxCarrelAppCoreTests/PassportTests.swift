import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// BP1–BP6: the Book Passport, one page of everything the library knows of a work.
@MainActor
@Suite struct PassportTests {
    private let day: (Date) -> String = { "day \(Int($0.timeIntervalSince1970) / 86_400)" }

    private func event(
        _ kind: BookEventKind, book: Int64 = 7, at seconds: Double = 0, basis: BookEvent.Basis = .seen, _ detail: [String: String] = [:]
    ) -> BookEvent {
        BookEvent(bookId: book, title: "T", kind: kind, at: Date(timeIntervalSince1970: seconds), basis: basis, detail: detail)
    }

    private func line(_ kind: BookEventKind, _ detail: [String: String] = [:]) -> String {
        PassportText.line(for: event(kind, detail), day: day)
    }

    private func book(_ id: Int64, _ title: String, _ change: (inout Book) -> Void = { _ in }) -> Book {
        var book = Book(metadata: BookMetadata(title: title, authors: ["Ann Author"]))
        book.id = id
        change(&book)
        return book
    }

    @Test func BP1_everyKindOfEventHasItsSentence() {
        #expect(line(.added) == "Added to the library")
        #expect(line(.added, ["formats": "epub,m4b"]) == "Added to the library as EPUB, M4B")
        #expect(line(.formatAdded, ["format": "epub"]) == "EPUB added")
        #expect(line(.formatRemoved, ["format": "mp3"]) == "MP3 removed")
        #expect(line(.held, ["place": "audible", "form": "audio", "holding": "purchased"]) == "Bought on Audible (audiobook)")
        #expect(line(.held, ["place": "spotify", "form": "audio", "holding": "included"]) == "Included on Spotify (audiobook)")
        #expect(line(.held, ["place": "kobo", "form": "ebook"]) == "Held on Kobo (ebook)")
        #expect(
            line(.held, ["place": "libby", "form": "ebook", "holding": "borrowed", "until": "864000"])
                == "Borrowed from Libby (ebook), due day 10")
        #expect(line(.held, ["place": "other", "name": "Humble Bundle", "form": "ebook", "holding": "purchased"]) == "Bought on Humble Bundle (ebook)")
        #expect(line(.noLongerHeld, ["place": "libby", "form": "ebook", "holding": "borrowed"]) == "Returned to Libby (ebook)")
        #expect(line(.noLongerHeld, ["place": "kindle", "form": "ebook", "holding": "purchased"]) == "No longer held on Kindle (ebook)")
        #expect(line(.started) == "Started" && line(.finished) == "Finished" && line(.markedUnread) == "Marked unread")
        #expect(line(.merged, ["title": "The Long Road (copy)", "from": "9"]) == "Merged with “The Long Road (copy)”")
        #expect(line(.merged) == "Merged with another entry" && line(.removed) == "Removed from the library")
        #expect(line(.didNotFinish) == "Did not finish")
        #expect(line(.didNotFinish, [BookEvent.dateUnknownKey: "1"]) == "Did not finish, date unknown")
        // A given-up line from a list says where its date came from, as a finish does.
        #expect(PassportText.note(for: event(.didNotFinish, basis: .source, [BookEvent.listKey: "StoryGraph"])) == "date from StoryGraph")
    }

    @Test func BP2_aKindOrPlaceThisVersionDoesNotKnowIsSaidInPlainWords() {
        #expect(line(BookEventKind(rawValue: "sentToDevice")) == "Sent to device")
        #expect(line(BookEventKind(rawValue: "joined_into-one")) == "Joined into one")
        #expect(line(.held, ["place": "newShop", "form": "comic", "holding": "leased"]) == "Held on newShop")
        #expect(line(.held) == "Held on somewhere else")
        func note(_ basis: BookEvent.Basis) -> String? { PassportText.note(for: event(.held, basis: basis)) }
        #expect(note(.seen) == nil && note(.recovered) == "date from the book’s record")
        #expect(note(.source) == "date from where it is held" && note(.byHand) == "date as entered")
    }

    @Test func BP3_oneEditionWithFilesAndAPlace() throws {
        let now = Date(timeIntervalSince1970: 20 * 86_400)
        let one = book(1248, "The Long Road") {
            $0.narrators = ["Nell Narrator"]
            $0.publisher = "Hill House"
            $0.year = 2019
            $0.language = "English"
            $0.isbn = "9780000000001"
            $0.asin = "B000000001"
            $0.series = "Roads"
            $0.seriesNumber = "2"
            $0.durationSeconds = 59_520
            $0.externalCopies = [ExternalCopy(kind: .audible, form: .audio, holding: .purchased)]
        }
        let files = [
            BookFile(path: "a/1.m4b", format: .m4b, role: .audio, position: 0),
            BookFile(path: "a/notes.pdf", format: .pdf, role: .extra, position: 0),
        ]
        let events = [
            event(.finished, book: 1248, at: 3 * 86_400), event(.added, book: 1248, at: 86_400, basis: .recovered, ["formats": "m4b"]),
            event(.started, book: 1248, at: 2 * 86_400),
        ]
        let passport = try #require(
            Passport.make(editions: [PassportEdition(book: one, files: files)], first: 1248, events: events, now: now, day: day))
        #expect(passport.title == "The Long Road" && passport.byline == "Ann Author")
        #expect(passport.number == "No. 1248 in this library" && passport.summary == "1 edition · 2 places")
        // Oldest first, whatever order they came in; one edition is not named on each line.
        #expect(passport.history.map(\.text) == ["Added to the library as M4B", "Started", "Finished"])
        #expect(passport.history.map(\.day) == ["day 1", "day 2", "day 3"])
        #expect(passport.history.map(\.note) == ["date from the book’s record", nil, nil] && passport.history.allSatisfy { $0.edition == nil })
        #expect(passport.sections.map(\.title) == [
            "Editions and formats", "Authors and contributors", "Publication", "ISBNs and external IDs", "Series", "Places held",
        ])
        func rows(_ title: String) -> [String] {
            passport.sections.first { $0.title == title }?.rows.map { "\($0.label): \($0.value)" } ?? []
        }
        // An extra is not a form of the book.
        #expect(rows("Editions and formats") == ["Audiobook: M4B · 16 h 32 min"])
        #expect(rows("Authors and contributors") == ["Authors: Ann Author", "Narrators: Nell Narrator"])
        #expect(rows("Publication") == ["Publisher: Hill House", "Year: 2019", "Language: English"])
        #expect(rows("ISBNs and external IDs") == ["ISBN: 9780000000001", "Audible ID: B000000001"])
        #expect(rows("Series") == ["Series: Roads, book 2"])
        #expect(rows("Places held") == ["On this Mac: M4B", "Audible · audiobook: Purchased"])
    }

    @Test func BP4_aWorkOfTwoEditionsIsOnePassport() throws {
        let audio = book(12, "The Long Road") { $0.narrators = ["Nell Narrator"]; $0.year = 2019; $0.asin = "B000000001" }
        let text = book(40, "The Long Road: A Novel") {
            $0.year = 2018
            $0.isbn = "9780000000001"
            $0.pageCount = 320
            $0.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        }
        let editions = [
            PassportEdition(book: text, files: []),
            PassportEdition(book: audio, files: [BookFile(path: "a/1.mp3", format: .mp3, role: .audio, position: 0)]),
        ]
        let events = [event(.started, book: 40, at: 5 * 86_400), event(.added, book: 12, at: 86_400)]
        // Asked for from the ebook: its title heads the page, and the number is the work's earliest entry.
        let passport = try #require(Passport.make(editions: editions, first: 40, events: events, day: day))
        #expect(passport.title == "The Long Road: A Novel" && passport.number == "No. 12 in this library")
        #expect(passport.summary == "2 editions · 2 places")
        #expect(passport.history.map(\.edition) == ["Audiobook", "Ebook"])
        let all = passport.sections.flatMap { section in section.rows.map { "\($0.label): \($0.value)" } }
        #expect(all.contains("Audiobook: MP3") && all.contains("Ebook: No files in the library · 320 pages"))
        // What the editions say is said once each, in their order; who wrote both is named once.
        #expect(all.contains("Year: 2019, 2018") && all.contains("Authors: Ann Author"))
        #expect(all.contains("Kindle · ebook: Purchased") && all.contains("On this Mac: MP3"))
    }

    @Test func BP5_aBookWithNothingSaidOfItStillHasAPassport() throws {
        var bare = Book(metadata: BookMetadata(title: " "))
        bare.id = 3
        let passport = try #require(Passport.make(editions: [PassportEdition(book: bare, files: [])], first: 3, events: [], day: day))
        #expect(passport.title == "Untitled book" && passport.byline == nil && passport.summary == "1 edition")
        #expect(passport.history.isEmpty && passport.sections.map(\.title) == ["Editions and formats"])
        #expect(Passport.make(editions: [], first: 3, events: []) == nil)
        #expect(PassportText.summary(editions: 3, places: 1) == "3 editions · 1 place")
        // A language kept as a code is named; anything else is said as it is.
        #expect(PassportText.language("en") == "English" && PassportText.language("fra") == "French")
        #expect(PassportText.language("English") == "English" && PassportText.language("") == "")
    }

    @Test func BP6_thePassportOfOneBookIsShownAndClosed() async throws {
        let h = try await Harness.demo()
        let row = try #require(h.model.rows.first { $0.hasFiles })
        try await h.select(row.book.title)
        let other = try #require(h.model.rows.first { $0.id != row.id })
        // One book of the library, and only one.
        #expect(h.model.canShowPassport(for: [row.id]))
        #expect(!h.model.canShowPassport(for: []) && !h.model.canShowPassport(for: [row.id, other.id]))
        await h.model.hold(ExternalCopy(kind: .libby, form: .audio, holding: .borrowed), for: [row.id])
        await h.model.beginPassport(for: [row.id])
        let passport = try #require(h.model.passport)
        #expect(h.model.windowSheet(progressDue: false) == .passport(passport))
        #expect(passport.title == row.book.title && passport.number == "No. \(row.id) in this library")
        // What has happened to it is there: it came into the library, and was borrowed just now.
        #expect(passport.history.first?.text.hasPrefix("Added to the library") == true)
        #expect(passport.history.last?.text == "Borrowed from Libby (audiobook)")
        #expect(passport.sections.contains { $0.title == "Places held" && $0.rows.contains { $0.label == "Libby · audiobook" } })
        // One sheet at a time; and nothing was changed by looking.
        #expect(!h.model.canShowPassport(for: [row.id]) && !h.model.canShowHighlights)
        h.model.closePassport()
        #expect(h.model.passport == nil && h.model.windowSheet(progressDue: false) == nil && h.model.alert == nil)
        // The books of two entries tied as editions are one passport, from either.
        await h.model.linkEditions(for: [row.id, other.id])
        await h.model.beginPassport(for: [other.id])
        let work = try #require(h.model.passport)
        #expect(work.summary.hasPrefix("2 editions") && work.number == "No. \(min(row.id, other.id)) in this library")
        #expect(work.title == other.book.title)
    }
}
