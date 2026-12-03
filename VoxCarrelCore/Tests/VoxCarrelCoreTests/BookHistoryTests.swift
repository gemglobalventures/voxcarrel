import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// BH1–BH9: what happens to a book is written down as it happens, and kept.
@Suite struct BookHistoryTests {
    typealias F = LibraryFixture

    private func imported(_ f: F, _ title: String, _ author: String, epub: Bool = false) throws -> Int64 {
        let tags = F.meta(title, author)
        let file = epub ? try f.makeEPUB("\(title).epub") : try f.makeMP3Parts(folder: title, tags: tags, count: 1, seconds: 1)[0]
        let result = try f.service.importItems([ImportItem(candidate: f.candidate([file], tags))])
        return try f.importedId(result.outcomes[0])
    }

    private func kinds(_ f: F, _ id: Int64) throws -> [String] {
        try f.store.events(forBook: id).map(\.kind.rawValue)
    }

    @Test func BH1_anImportIsWrittenDownWithItsFormsAndUndoingItTakesTheLineBack() throws {
        let f = try F()
        let id = try imported(f, "Dune", "Frank Herbert")
        let events = try f.store.events(forBook: id)
        #expect(events.map(\.kind) == [.added])
        let event = try #require(events.first)
        #expect(event.title == "Dune" && event.authors == ["Frank Herbert"] && event.basis == .seen)
        #expect(event.detail == ["formats": "mp3"] && event.batchId != nil)
        #expect(abs(event.at.timeIntervalSinceNow) < 60)

        _ = try f.service.undoLast()
        #expect(try f.store.book(id: id) == nil)
        #expect(try f.store.events().isEmpty)
    }

    @Test func BH2_startingAndFinishingAreWrittenDownOnTheirDay() throws {
        let f = try F()
        let id = try imported(f, "Dune", "Frank Herbert")
        let began = Date(timeIntervalSince1970: 1_700_000_000), ended = began.addingTimeInterval(86_400 * 9)
        try f.service.setReadStatus(.inProgress, for: [id], on: began)
        try f.service.setReadStatus(.inProgress, for: [id], on: ended)  // said again: nothing new
        try f.service.setReadStatus(.finished, for: [id], on: ended)
        try f.service.setReadStatus(.unread, for: [id])
        let events = try f.store.events(forBook: id)
        #expect(Set(events.map(\.kind)) == [.added, .started, .finished, .markedUnread] && events.count == 4)
        #expect(events.first { $0.kind == .started }?.at == began)
        #expect(events.first { $0.kind == .finished }?.at == ended)
        // A second reading is a second line, not the first one changed.
        try f.service.setReadStatus(.finished, for: [id], on: ended.addingTimeInterval(86_400 * 400))
        #expect(try f.store.events(forBook: id).filter { $0.kind == .finished }.count == 2)
    }

    @Test func BH3_aFormThatArrivesAndOneThatGoesAreWrittenDown() throws {
        let f = try F()
        let id = try imported(f, "Dune", "Frank Herbert")
        let trashed = ReplaceAudioTests.Trash()
        f.service.trashItem = { url in
            trashed.urls.append(url)
            try FileManager.default.removeItem(at: url)
        }
        let staged = f.base.appendingPathComponent("joined.m4b")
        try MediaFixtures.makeAAC(at: staged, seconds: 2)
        _ = try f.service.replaceAudio(ofBook: id, with: staged)
        let events = try f.store.events(forBook: id)
        #expect(events.map(\.kind) == [.added, .formatAdded, .formatRemoved])
        #expect(events[1].detail == ["format": "m4b"] && events[2].detail == ["format": "mp3"])
    }

    @Test func BH4_aBookHeldElsewhereIsWrittenDownWithThePlace() throws {
        let f = try F()
        let outcome = try f.service.addExternalBook(
            metadata: BookMetadata(title: "Held", authors: ["An Author"]), cover: nil,
            copy: ExternalCopy(kind: .audible, form: .audio, store: "us", itemId: "B000000001"))
        guard case .added(let id) = outcome else {
            Issue.record("the book was not added")
            return
        }
        let events = try f.store.events(forBook: id)
        #expect(events.map(\.kind) == [.added, .held])
        #expect(events[0].detail.isEmpty && events[1].detail == ["place": "audible", "form": "audio"])
        // The same place said again is no new line; a place given up is one.
        var changed = try #require(try f.store.book(id: id))
        try f.store.update(changed)
        #expect(try kinds(f, id).count == 2)
        changed.externalCopies = []
        try f.store.update(changed)
        #expect(try kinds(f, id).last == BookEventKind.noLongerHeld.rawValue)
    }

    @Test func BH5_aBooksHistoryStaysWhenTheBookHasGoneUntilItIsForgotten() throws {
        let f = try F()
        let id = try imported(f, "Dune", "Frank Herbert")
        try f.service.removeBook(id: id, moveFilesToTrash: false)
        let events = try f.store.events(forBook: id)
        #expect(events.map(\.kind) == [.added, .removed] && events.allSatisfy { $0.title == "Dune" })
        // Still there when the library is opened again.
        #expect(try LibraryStore(libraryRoot: f.store.libraryRoot).events().count == 2)
        try f.store.forgetHistory(ofBook: id)
        #expect(try f.store.events().isEmpty)
    }

    @Test func BH6_aMergeIsOneLineOnTheKeptBookWhichThenHasBothHistoriesAndUndoPartsThem() throws {
        let f = try F()
        let audio = try imported(f, "Dune", "Frank Herbert")
        let ebook = try imported(f, "Dune Ebook", "Frank Herbert", epub: true)
        try f.service.setReadStatus(.finished, for: [ebook], on: Date(timeIntervalSince1970: 1_700_000_000))
        let kept = try f.service.mergeBooks([audio, ebook], keep: audio, roles: [:])
        #expect(kept == audio)
        let events = try f.store.events(forBook: audio)
        let merged = try #require(events.first { $0.kind == .merged })
        #expect(merged.detail == ["from": String(ebook), "title": "Dune Ebook"])
        #expect(!events.contains { $0.kind == .removed })
        // The merged entry's own lines are the kept book's now: it was added, and finished.
        #expect(events.filter { $0.kind == .added }.count == 2)
        #expect(events.contains { $0.kind == .finished && $0.bookId == ebook })
        #expect(events.contains { $0.kind == .formatAdded && $0.detail == ["format": "epub"] })

        _ = try f.service.undoLast()
        #expect(try kinds(f, audio) == ["added"])
        #expect(try kinds(f, ebook).sorted() == ["added", "finished"])
    }

    @Test func BH7_aLineCanBeAddedForWhatTheCatalogueCannotSeeAndTakenOutAgain() throws {
        let f = try F()
        let id = try imported(f, "Dune", "Frank Herbert")
        let sent = BookEventKind(rawValue: "sentToDevice")
        try f.store.recordEvents([
            BookEvent(bookId: id, title: "Dune", kind: sent, at: Date(), detail: ["device": "phone"]),
            BookEvent(bookId: 9_999, title: "Nobody's", kind: sent, at: Date()),
        ])
        let events = try f.store.events(forBook: id)
        #expect(events.count == 2 && events.last?.kind == sent && events.last?.detail == ["device": "phone"])
        #expect(try f.store.events().count == 2)
        try f.store.removeEvent(id: try #require(events.last?.id))
        #expect(try kinds(f, id) == ["added"])
        #expect(try f.store.events(since: Date().addingTimeInterval(3_600)).isEmpty)
    }

    @Test func BH8_aCatalogueFromBeforeTheHistoryIsGivenItWithWhatItsBooksAlreadySayAndLosesNothing() throws {
        let root = try makeTempDir()
        let added = Date(timeIntervalSince1970: 1_600_000_000)
        let began = added.addingTimeInterval(86_400), ended = began.addingTimeInterval(86_400 * 5)
        do {
            let store = try LibraryStore(libraryRoot: root)
            var read = Book(metadata: BookMetadata(title: "Read", authors: ["An Author"]), dateAdded: added)
            read.setReadStatus(.inProgress, on: began)
            read.setReadStatus(.finished, on: ended)
            read.rating = 4
            try store.insert(read, files: [])
            try store.insert(Book(metadata: BookMetadata(title: "Unread", authors: []), dateAdded: added), files: [])
            try store.dbQueue.write { db in
                try db.execute(sql: "DROP TABLE bookEvent; DELETE FROM grdb_migrations WHERE identifier = 'v29';")
            }
            #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) } == false)
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) })
        let books = try store.books()
        let read = try #require(books.first { $0.title == "Read" })
        #expect(read.rating == 4 && read.readStatus == .finished && read.dateFinished == ended && books.count == 2)
        let events = try store.events(forBook: try #require(read.id))
        #expect(events.map(\.kind) == [.added, .started, .finished])
        #expect(events.map(\.at) == [added, began, ended])
        #expect(events.allSatisfy { $0.basis == .recovered && $0.title == "Read" && $0.authors == ["An Author"] })
        #expect(try store.events().count == 4)
        // The newest change is the last one written down.
        let names: [String] = LibraryStore.migrator.migrations
        #expect(names.contains("v29") && Set(names).count == names.count)
    }

    @Test func BH9_whatHappenedIsWorkedOutFromTheBookBeforeAndAfter() {
        var before = Book(metadata: BookMetadata(title: "A", authors: ["B"]))
        #expect(BookEvent.between(nil, before, at: Date()).isEmpty)  // no id yet: nothing to tie a line to
        before.id = 7
        let now = Date()
        // Nothing changed, nothing said; details changing is not an event.
        var after = before
        after.title = "A Better Title"
        #expect(BookEvent.between(before, after, formsBefore: ["mp3"], formsAfter: ["mp3"], at: now).isEmpty)
        // A new book that arrives already finished says so, on its day.
        var done = before
        let day = Date(timeIntervalSince1970: 1_650_000_000)
        done.setReadStatus(.finished, on: day)
        let lines = BookEvent.between(nil, done, formsAfter: ["epub", "m4b"], at: now)
        #expect(lines.map(\.kind) == [.added, .finished] && lines[0].detail == ["formats": "epub,m4b"] && lines[1].at == day)
        // Extras are not forms of the book.
        let files = [
            BookFile(path: "a/b.m4b", format: .m4b, role: .audio, position: 0),
            BookFile(path: "a/map.pdf", format: .pdf, role: .extra, position: 1),
        ]
        #expect(BookEvent.forms(of: files) == ["m4b"])
    }
}
