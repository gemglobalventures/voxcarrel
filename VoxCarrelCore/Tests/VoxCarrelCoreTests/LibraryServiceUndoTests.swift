import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

@Suite struct LibraryServiceUndoTests {
    typealias F = LibraryFixture

    /// Everything about the library that undo must put back, in one comparable value.
    struct State: Equatable {
        var books: [Book]
        var files: [[BookFile]]
        var library: [String]
        var inbox: [String]
        var covers: [CoverImage?]
    }

    func state(_ f: F) throws -> State {
        let books = try f.store.books().sorted { ($0.id ?? 0) < ($1.id ?? 0) }
        return State(
            books: books,
            files: try books.map { try f.store.files(bookId: try #require($0.id)) },
            library: f.libraryTree(),
            inbox: f.inboxTree(),
            covers: try books.map { f.service.covers.image(for: try #require($0.id)) })
    }

    func importM4B(_ f: F, _ metadata: BookMetadata, cover: CoverImage? = nil, name: String = "in.m4b") throws -> Int64 {
        try f.importNew([try f.makeM4B(name, tags: F.meta("Old", "Old Author"), cover: cover)], metadata)
    }

    func edit(_ f: F, _ id: Int64, cover: CoverChange = .keep, _ change: (inout BookEdit) -> Void = { _ in }) throws -> BookEdit {
        var edit = BookEdit(book: try #require(try f.store.book(id: id)), cover: cover)
        change(&edit)
        return edit
    }

    /// U8, and U6's deleted undo data: the operation that was undone is no longer in
    /// the journal and what was kept to undo it is gone. What came before it, the
    /// imports that made the books, is what Undo would reverse next; with none before
    /// it, there is nothing left to undo and no undo folder.
    func expectUndone(_ f: F, leavingImports count: Int = 0, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let labels = try f.service.undoLabels()
        #expect(labels.count == count && labels.allSatisfy { $0.hasPrefix("Import ") }, sourceLocation: sourceLocation)
        #expect(try f.service.undoLabel() == labels.first, sourceLocation: sourceLocation)
        // No more is kept on disk than the operations still recorded could need.
        let kept = Set(f.hiddenTree().filter { $0.hasPrefix("undo/") }.map { $0.split(separator: "/")[1] })
        #expect(kept.count <= count, sourceLocation: sourceLocation)
        guard count == 0 else { return }
        #expect(throws: LibraryError.nothingToUndo, sourceLocation: sourceLocation) { try f.service.undoLast() }
        #expect(try f.store.lastBatch() == nil, sourceLocation: sourceLocation)
        #expect(!f.hiddenTree().contains { $0.hasPrefix("undo") }, sourceLocation: sourceLocation)
    }

    // Undo goes back a step at a time: three edits and the import that made the book
    // are undone in turn, each leaving the book, its file and its tags as they were
    // before that step.
    @Test func undoGoesBackAStepAtATime() throws {
        let f = try F()
        let id = try importM4B(f, F.meta("Artemis", "Andy Weir"), cover: F.jpeg)
        func state() throws -> [String] {
            let book = try #require(try f.store.book(id: id))
            let path = try #require(try f.store.files(bookId: id).first?.path)
            let tags = try f.tags(f.lib(path))
            return [book.title, book.authors.joined(), book.genres.joined(), String(book.rating), path, tags.title, tags.authors.joined()]
        }
        var states = [try state()]
        _ = try f.service.save([try edit(f, id) { $0.metadata.title = "Artemis Rising" }])
        states.append(try state())
        _ = try f.service.save([try edit(f, id) { $0.metadata.authors = ["A. Weir"] }])
        states.append(try state())
        _ = try f.service.save([try edit(f, id) { $0.metadata.genres = ["Thriller"]; $0.rating = 4 }])
        let last = try state()
        #expect(Set(states + [last]).count == 4)
        // Each edit is named after the book as that edit left it.
        #expect(try f.service.undoLabels() == ["Edit Artemis Rising", "Edit Artemis Rising", "Edit Artemis Rising", "Import 1 book"])

        #expect(try f.service.undoLast() == "Edit Artemis Rising")
        #expect(try state() == states[2])
        #expect(try f.service.undoLast() == "Edit Artemis Rising")
        #expect(try state() == states[1])
        #expect(try f.service.undoLast() == "Edit Artemis Rising")
        #expect(try state() == states[0])
        #expect(f.libraryTree() == ["Andy Weir", "Andy Weir/Artemis", "Andy Weir/Artemis/Artemis.m4b"])
        #expect(try f.service.undoLast() == "Import 1 book")
        #expect(try f.store.book(id: id) == nil && f.libraryTree().isEmpty)
        try expectUndone(f)
    }

    // Removing a book cannot be undone, so no operation about that book can be undone
    // after it, nor any before the newest of those. Operations after it, about other
    // books, still can.
    @Test func removingABookCutsTheHistoryThroughWhatWasAboutIt() throws {
        let f = try F()
        let a = try importM4B(f, F.meta("Book A", "Author A"), name: "a.m4b")
        let b = try importM4B(f, F.meta("Book B", "Author B"), name: "b.m4b")
        _ = try f.service.save([try edit(f, a) { $0.rating = 2 }])
        _ = try f.service.save([try edit(f, b) { $0.rating = 5 }])
        _ = try f.service.save([try edit(f, b) { $0.metadata.genres = ["Thriller"] }])
        #expect(try f.service.undoLabels().count == 5)

        try f.service.removeBook(id: a, moveFilesToTrash: false)
        // The newest about Book A was its edit: that, and the two imports before it, are gone.
        #expect(try f.service.undoLabels() == ["Edit Book B", "Edit Book B"])
        try f.service.undoLast()
        try f.service.undoLast()
        let book = try #require(try f.store.book(id: b))
        #expect(book.rating == 0 && book.genres.isEmpty)
        try expectUndone(f)
    }

    // U1
    @Test func nothingToUndo() throws {
        let f = try F()
        #expect(try f.service.undoLabel() == nil)
        #expect(throws: LibraryError.nothingToUndo) { try f.service.undoLast() }
    }

    // U3–U6, U8
    @Test func undoImportInMoveMode() throws {
        let f = try F()
        let oneTags = F.fullMeta("First Original", "First Writer")
        let twoTags = F.meta("Second Original", "Second Writer")
        let m4b = try f.makeM4B("one.m4b", tags: oneTags, cover: F.jpeg)
        try f.seedTrackTitle("Own Track Name", in: m4b)
        let parts = try f.makeMP3Parts(folder: "two", tags: twoTags)
        let inboxBefore = f.inboxTree()
        let result = try f.service.importItems([
            ImportItem(candidate: f.candidate([m4b], F.meta("One", "Ann Author")), cover: .set(F.png)),
            ImportItem(candidate: f.candidate(parts, F.meta("Two", "Ben Author"))),
        ])
        _ = try f.importedId(result.outcomes[0])
        _ = try f.importedId(result.outcomes[1])
        // The import really did overwrite the tags.
        #expect(try f.tags(f.lib("Ann Author/One/One.m4b")).title == "One")
        #expect(try f.track(f.lib("Ben Author/Two/01 - Two.mp3")) == "1/2")
        #expect(try f.service.undoLabel() == "Import 2 books")

        let label = try f.service.undoLast()

        #expect(label == "Import 2 books")
        // Files are back at their original paths, with their original tags and cover.
        #expect(f.inboxTree() == inboxBefore)
        #expect(try f.tags(m4b) == oneTags)
        #expect(try f.io.read(m4b).cover == F.jpeg)
        #expect(try f.trackTags(m4b) == TrackTags(title: "Own Track Name", number: nil))
        for part in parts {
            #expect(try f.tags(part) == twoTags)
            #expect(try f.track(part) == nil)
        }
        // No rows, no stored covers, no book folders.
        #expect(try f.store.books().isEmpty)
        let fileRows = try f.store.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bookFile") }
        #expect(fileRows == 0)
        #expect(f.libraryTree().isEmpty)
        #expect(f.hiddenTree().filter { $0.hasPrefix("covers/") }.isEmpty)
        try expectUndone(f)
    }

    // U3, U5
    @Test func undoImportInCopyMode() throws {
        let f = try F()
        let source = try f.makeM4B("keepme.m4b", tags: F.meta("Original", "Writer"), cover: F.jpeg)
        let bytes = try f.bytes(source)
        _ = try f.importNew([source], F.fullMeta("Copied", "Ann Author"), cover: .set(F.png), mode: .copy)
        #expect(!f.libraryTree().isEmpty)

        #expect(try f.service.undoLast() == "Import 1 book")

        #expect(f.libraryTree().isEmpty)  // the copy is deleted
        #expect(try f.bytes(source) == bytes)  // the original was never touched
        #expect(f.inboxTree() == ["keepme.m4b"])
        #expect(try f.store.books().isEmpty)
        #expect(f.hiddenTree().filter { $0.hasPrefix("covers/") }.isEmpty)
        try expectUndone(f)
    }

    // U5
    @Test(arguments: [TransferMode.move, .copy])
    func undoAddToExistingBook(mode: TransferMode) throws {
        let f = try F()
        let id = try f.importNew(
            [try f.makeMP3("one.mp3", tags: F.meta("Old", "Old Author"))], F.meta("Dune", "Frank Herbert"))
        let single = f.lib("Frank Herbert/Dune/Dune.mp3")
        try f.seedTrackTitle("My Own Track Name", in: single)
        let second = try f.makeMP3("two.mp3", tags: F.meta("Other", "Other Author"))
        let secondBytes = try f.bytes(second)
        let before = try state(f)
        let singleTags = try f.tags(single)

        let result = try f.service.importItems(
            [ImportItem(candidate: f.candidate([second], F.meta("x", "y")), target: .existing(bookId: id))],
            options: ImportOptions(mode: mode))
        #expect(result.outcomes == [.imported(bookId: id, fileProblems: [])])
        #expect(try f.track(f.lib("Frank Herbert/Dune/01 - Dune.mp3")) == "1/2")

        #expect(try f.service.undoLast() == "Import 1 book")

        // One file again, under its original name, with no track number; the added
        // file is back in the inbox as it was.
        #expect(try state(f) == before)
        #expect(f.libraryTree() == ["Frank Herbert", "Frank Herbert/Dune", "Frank Herbert/Dune/Dune.mp3"])
        #expect(try f.trackTags(single) == TrackTags(title: "My Own Track Name", number: nil))
        #expect(try f.tags(single) == singleTags)
        #expect(f.inboxTree() == ["two.mp3"])
        #expect(try f.tags(second) == F.meta("Other", "Other Author"))
        if mode == .copy { #expect(try f.bytes(second) == secondBytes) }
        try expectUndone(f, leavingImports: 1)
    }

    // U5, U6: a book that gained its stored cover from an added file loses it again.
    @Test func undoAddToExistingRemovesTheCoverItBrought() throws {
        let f = try F()
        let id = try importM4B(f, F.meta("Artemis", "Andy Weir"))
        let before = try state(f)
        let epub = try f.makeEPUB("new.epub")
        _ = try f.service.importItems([
            ImportItem(candidate: f.candidate([epub], F.meta("x", "y")), target: .existing(bookId: id))
        ])
        #expect(f.service.covers.image(for: id) == F.jpeg)

        try f.service.undoLast()

        var expected = before
        expected.inbox = ["new.epub"]
        #expect(try state(f) == expected)
        #expect(f.service.covers.url(for: id) == nil)
        #expect(try f.tags(epub).title == "Original Title")
    }

    // U3–U6
    @Test func undoEditRestoresEverything() throws {
        let f = try F()
        let id = try importM4B(f, F.fullMeta("Artemis", "Andy Weir"), cover: F.jpeg)
        let file = f.lib("Andy Weir/The Series/2 - Artemis/Artemis.m4b")
        try f.seedTrackTitle("Own Track Name", in: file)
        let before = try state(f)
        let tagsBefore = try f.tags(file)

        let outcomes = try f.service.save([
            try edit(f, id, cover: .set(F.png)) {
                $0.metadata.authors = ["Andrew Weir"]
                $0.metadata.genres = ["Thriller"]
                $0.rating = 5
                $0.tags = ["favourite"]
            }
        ])
        #expect(outcomes == [.saved(bookId: id, refiled: true, appOnlyFields: [], fileProblems: [])])
        #expect(try state(f) != before)
        #expect(try f.service.undoLabel() == "Edit Artemis")

        #expect(try f.service.undoLast() == "Edit Artemis")

        // Files back in the old folder, rows equal to before (ids included), stored cover as before.
        #expect(try state(f) == before)
        #expect(before.covers == [F.jpeg])
        #expect(try f.tags(file) == tagsBefore)
        #expect(try f.io.read(file).cover == F.jpeg)
        #expect(try f.trackTags(file) == TrackTags(title: "Own Track Name", number: nil))
        try expectUndone(f, leavingImports: 1)
    }

    @Test func undoBulkEdit() throws {
        let f = try F()
        let a = try importM4B(f, F.meta("Book A", "Author A"), cover: F.jpeg, name: "a.m4b")
        let b = try importM4B(f, F.meta("Book B", "Author B"), name: "b.m4b")
        let c = try importM4B(f, F.meta("Book C", "Author C"), name: "c.m4b")
        let before = try state(f)
        let aTags = try f.tags(f.lib("Author A/Book A/Book A.m4b"))

        let outcomes = try f.service.save([
            try edit(f, a, cover: .remove) { $0.metadata.authors = ["Author Z"] },
            try edit(f, b) { $0.metadata.title = "Book B Revised" },
            try edit(f, c) { $0.rating = 4 },
        ])
        #expect(outcomes.count == 3)
        #expect(f.service.covers.url(for: a) == nil)

        #expect(try f.service.undoLast() == "Edit 3 books")

        #expect(try state(f) == before)
        #expect(try f.tags(f.lib("Author A/Book A/Book A.m4b")) == aTags)
        #expect(try f.io.read(f.lib("Author A/Book A/Book A.m4b")).cover == F.jpeg)
        #expect(try f.tags(f.lib("Author B/Book B/Book B.m4b")).title == "Book B")
        try expectUndone(f, leavingImports: 3)
    }

    // Undo after a rating-only save: no moves, no file states, the rating comes back.
    @Test func undoRatingOnlySave() throws {
        let f = try F()
        let id = try importM4B(f, F.meta("Artemis", "Andy Weir"), cover: F.jpeg)
        let file = f.lib("Andy Weir/Artemis/Artemis.m4b")
        let before = try state(f)
        let bytes = try f.bytes(file)
        _ = try f.service.save([
            try edit(f, id) {
                $0.rating = 5
                $0.tags = ["favourite"]
            }
        ])
        #expect(try f.store.book(id: id)?.rating == 5)
        let batch = try #require(try f.store.lastBatch())
        #expect(batch.moves.isEmpty)
        #expect(try f.snapshot().books[0].fileStates.isEmpty)

        try f.service.undoLast()

        #expect(try state(f) == before)
        #expect(try f.store.book(id: id)?.rating == 0)
        #expect(try f.bytes(file) == bytes)  // never opened
        try expectUndone(f, leavingImports: 1)
    }

    // Undo after a save in which a file was locked leaves that file untouched, and puts
    // back appOnlyFields and writeProblem exactly.
    @Test func undoSaveWithLockedFileLeavesTheFileAlone() throws {
        let f = try F()
        let fm = FileManager.default
        let m4b = try f.makeM4B("a.m4b", tags: F.meta("x", "y"))
        let epub = try f.makeEPUB("a.epub")
        let id = try f.importNew([m4b, epub], F.fullMeta("Artemis", "Andy Weir"))
        let folder = "Andy Weir/The Series/2 - Artemis"
        let audio = f.lib("\(folder)/Artemis.m4b")
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: audio.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: audio.path) }
        let before = try state(f)
        let audioBytes = try f.bytes(audio)
        let epubTags = try f.tags(f.lib("\(folder)/Artemis.epub"))

        let outcomes = try f.service.save([try edit(f, id) { $0.metadata.genres = ["Thriller"] }])
        guard case .saved(id, false, let fields, let problems) = try #require(outcomes.first) else {
            Issue.record("expected .saved, got \(outcomes)")
            return
        }
        #expect(problems.map(\.file) == ["Artemis.m4b"])
        #expect(fields.contains(.narrators))
        #expect(try f.store.files(bookId: id).map { $0.writeProblem != nil } == [true, false])
        #expect(try f.tags(f.lib("\(folder)/Artemis.epub")).genreSource == "Thriller")

        // Writable again by the time of the undo: it must still not be written.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: audio.path)
        try f.service.undoLast()

        #expect(try f.bytes(audio) == audioBytes)
        #expect(try f.tags(f.lib("\(folder)/Artemis.epub")) == epubTags)
        #expect(try state(f) == before)
        #expect(try #require(try f.store.book(id: id)).appOnlyFields == [])
        #expect(try f.store.files(bookId: id).map(\.writeProblem) == [nil, nil])
    }

    // Undo restores appOnlyFields, writeProblem, needsAttention and folderPath exactly.
    @Test func undoRestoresFlagsAndProblemsExactly() throws {
        let f = try F()
        let fm = FileManager.default
        let source = try f.makeM4B("locked.m4b", tags: F.meta("Old", "Old Author"))
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: source.path)
        let dest = f.lib("Andy Weir/Artemis/Artemis.m4b")
        defer {
            for url in [source, dest] { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        }
        let imported = try f.service.importItems([
            ImportItem(candidate: f.candidate([source], F.meta("Artemis", "Andy Weir")))
        ])
        guard case .imported(let id, _) = imported.outcomes[0] else {
            Issue.record("expected .imported, got \(imported.outcomes)")
            return
        }
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dest.path)
        let before = try state(f)
        #expect(before.files[0][0].writeProblem != nil)
        #expect(before.books[0].appOnlyFields.count == MetadataField.allCases.count - 1)
        let tagsBefore = try f.tags(dest)

        // A save that clears the problem and the app-only fields...
        _ = try f.service.save([try edit(f, id) { $0.metadata.genres = ["Thriller"] }])
        #expect(try #require(try f.store.book(id: id)).appOnlyFields == [])
        #expect(try f.store.files(bookId: id).map(\.writeProblem) == [nil])
        try f.service.undoLast()
        // ...is undone to exactly what was there, in the database and in the file.
        #expect(try state(f) == before)
        #expect(try f.tags(dest) == tagsBefore)

        // A save that flags the book (no author) and keeps its folder...
        _ = try f.service.save([try edit(f, id) { $0.metadata.authors = [] }])
        #expect(try f.store.book(id: id)?.needsAttention == true)
        try f.service.undoLast()
        #expect(try state(f) == before)
        #expect(before.books[0].needsAttention == false)
        #expect(before.books[0].folderPath == "Andy Weir/Artemis")
        try expectUndone(f, leavingImports: 1)
    }

    // U4
    @Test func undoIsRetryableWhenBlocked() throws {
        // What a clean undo leaves, for comparison.
        func prepare() throws -> (F, Int64, URL) {
            let f = try F()
            let id = try importM4B(f, F.fullMeta("Artemis", "Andy Weir"), cover: F.jpeg)
            let file = f.lib("Andy Weir/The Series/2 - Artemis/Artemis.m4b")
            try f.seedTrackTitle("Own Track Name", in: file)
            return (f, id, file)
        }
        func change(_ f: F, _ id: Int64) throws {
            _ = try f.service.save([
                try edit(f, id, cover: .set(F.png)) {
                    $0.metadata.authors = ["Andrew Weir"]
                    $0.metadata.genres = ["Thriller"]
                }
            ])
        }
        let (clean, cleanId, cleanFile) = try prepare()
        try change(clean, cleanId)
        try clean.service.undoLast()
        let cleanState = try state(clean)
        let cleanTags = try clean.io.read(cleanFile)
        let cleanTrack = try clean.trackTags(cleanFile)

        let (f, id, file) = try prepare()
        let before = try state(f)
        try change(f, id)
        let after = try state(f)
        let batch = try #require(try f.store.lastBatch())
        let moved = f.lib("Andrew Weir/The Series/2 - Artemis/Artemis.m4b")
        // Something now sits where the moved file must return.
        let stray = try touch(file, "in the way")

        #expect {
            try f.service.undoLast()
        } throws: { error in
            guard case LibraryError.undoBlocked(let reason)? = error as? LibraryError else { return false }
            return reason.contains("Artemis.m4b")
        }

        // Rows and journal are unchanged; the file is still where the edit put it.
        var blocked = try state(f)
        #expect(blocked.books == after.books)
        #expect(blocked.files == after.files)
        #expect(blocked.covers == after.covers)
        #expect(try f.store.lastBatch() == batch)
        #expect(try f.service.undoLabel() == "Edit Artemis")
        #expect(exists(moved))
        #expect(try read(stray) == "in the way")
        // A blocked undo changes nothing: the tags inside the file are still the edit's.
        #expect(try f.tags(moved).genreSource == "Thriller")
        #expect(try f.tags(moved).authors == ["Andrew Weir"])
        #expect(try f.io.read(moved).cover == F.png)

        try FileManager.default.removeItem(at: stray)
        #expect(try f.service.undoLast() == "Edit Artemis")

        // Exactly what a clean undo leaves, tags included.
        blocked = try state(f)
        #expect(blocked == before)
        #expect(blocked.library == cleanState.library)
        #expect(blocked.covers == cleanState.covers)
        #expect(try f.io.read(file) == cleanTags)
        #expect(try f.trackTags(file) == cleanTrack)
        #expect(try f.io.read(file).cover == F.jpeg)
        try expectUndone(f, leavingImports: 1)
    }

    // U2: tags and files are put back before the commit; covers and undo data after it.
    @Test func undoWorksInOrderAndSurvivesACommitFailure() throws {
        let f = try F()
        let id = try importM4B(f, F.meta("Artemis", "Andy Weir"), cover: F.jpeg)
        let file = f.lib("Andy Weir/Artemis/Artemis.m4b")
        let before = try state(f)
        _ = try f.service.save([
            try edit(f, id, cover: .set(F.png)) { $0.metadata.authors = ["Andrew Weir"] }
        ])
        let after = try state(f)
        let token = try f.snapshot().token

        var seen: [String] = []
        f.service.beforeCommit = {
            // (a) and (b) are done...
            if exists(file) { seen.append("file back") }
            if try f.tags(file).authors == ["Andy Weir"] { seen.append("tags back") }
            if try f.io.read(file).cover == F.jpeg { seen.append("file cover back") }
            // ...(c) and (d) are not.
            if try f.store.book(id: id)?.authors == ["Andrew Weir"] { seen.append("row not yet") }
            if f.service.covers.image(for: id) == F.png { seen.append("stored cover not yet") }
            if f.hiddenTree().contains("undo/\(token)") { seen.append("undo data not yet") }
            throw Boom()
        }
        #expect(throws: Boom.self) { try f.service.undoLast() }
        #expect(seen == [
            "file back", "tags back", "file cover back", "row not yet", "stored cover not yet", "undo data not yet",
        ])
        // The database and journal still describe the edit; undo can be tried again.
        #expect(try state(f).books == after.books)
        #expect(try f.service.undoLabel() == "Edit Artemis")

        f.service.beforeCommit = nil
        try f.service.undoLast()
        #expect(try state(f) == before)
        try expectUndone(f, leavingImports: 1)
    }

    // U7
    @Test func undoOfLegacyBatch() throws {
        let f = try F()
        let id = try importM4B(f, F.meta("Artemis", "Andy Weir"))
        let booksBefore = try f.store.books()
        let rowsBefore = try f.store.files(bookId: id)
        let loose = try touch(f.inbox.appendingPathComponent("loose.txt"), "moved by hand")
        let parked = f.lib("Parked/loose.txt")
        let records = try Organiser().transfer([PlannedMove(from: loose, to: parked)], mode: .move)
        try f.store.recordBatch(label: "Legacy move", moves: records)
        #expect(try f.service.undoLabel() == "Legacy move")

        #expect(try f.service.undoLast() == "Legacy move")

        #expect(try read(loose) == "moved by hand")
        #expect(!exists(parked))
        #expect(!exists(f.lib("Parked")))  // pruned
        // Nothing else is touched.
        #expect(try f.store.books() == booksBefore)
        #expect(try f.store.files(bookId: id) == rowsBefore)
        try expectUndone(f, leavingImports: 1)
    }

    // U4 applies to a legacy batch too.
    @Test func blockedLegacyUndoKeepsTheJournal() throws {
        let f = try F()
        let loose = try touch(f.inbox.appendingPathComponent("loose.txt"), "moved by hand")
        let records = try Organiser().transfer([PlannedMove(from: loose, to: f.lib("Parked/loose.txt"))], mode: .move)
        try f.store.recordBatch(label: "Legacy move", moves: records)
        try touch(loose, "in the way")

        #expect { try f.service.undoLast() } throws: { error in
            if case LibraryError.undoBlocked? = error as? LibraryError { return true }
            return false
        }
        #expect(try f.service.undoLabel() == "Legacy move")
        #expect(exists(f.lib("Parked/loose.txt")))
    }

    @Test func undoAfterNeedsAttentionImport() throws {
        let f = try F()
        let source = try f.makeM4B("mystery.m4b", tags: F.meta("Old", "Old Author"), cover: F.jpeg)
        let bytes = try f.bytes(source)
        let result = try f.service.importItems([
            ImportItem(candidate: f.candidate([source], BookMetadata(title: "Mystery")))
        ])
        guard case .needsAttention(let id) = result.outcomes[0] else {
            Issue.record("expected .needsAttention, got \(result.outcomes)")
            return
        }
        #expect(f.service.covers.image(for: id) == F.jpeg)

        #expect(try f.service.undoLast() == "Import 1 book")

        #expect(try f.store.books().isEmpty)
        #expect(try f.bytes(source) == bytes)  // never moved, never written
        #expect(f.inboxTree() == ["mystery.m4b"])
        #expect(f.service.covers.url(for: id) == nil)
        #expect(f.libraryTree().isEmpty)
        try expectUndone(f)
    }

    @Test func undoFixOfUnfiledBook() throws {
        let f = try F()
        let source = try f.makeM4B("mystery.m4b", tags: F.meta("Old", "Old Author"))
        let result = try f.service.importItems([
            ImportItem(candidate: f.candidate([source], BookMetadata(title: "Mystery")))
        ])
        guard case .needsAttention(let id) = result.outcomes[0] else {
            Issue.record("expected .needsAttention, got \(result.outcomes)")
            return
        }
        let before = try state(f)
        let tagsBefore = try f.tags(source)
        _ = try f.service.save([try edit(f, id) { $0.metadata.authors = ["Ann Author"] }])
        #expect(exists(f.lib("Ann Author/Mystery/Mystery.m4b")))

        #expect(try f.service.undoLast() == "Edit Mystery")

        // The file is back outside the library, and the row back to needs-attention
        // with its absolute path.
        #expect(try state(f) == before)
        #expect(f.libraryTree().isEmpty)
        #expect(exists(source))
        #expect(try f.tags(source) == tagsBefore)
        let book = try #require(try f.store.book(id: id))
        #expect(book.needsAttention)
        #expect(book.folderPath == nil)
        #expect(book.authors == [])
        let row = try #require(try f.store.files(bookId: id).first)
        #expect(row.path.hasPrefix("/"))
        #expect(f.store.url(for: row).standardizedFileURL == source.standardizedFileURL)
        try expectUndone(f, leavingImports: 1)
    }

    // U3: a file that has gone missing since does not block the undo.
    @Test func undoToleratesAFileThatCannotBeRestored() throws {
        let f = try F()
        let m4b = try f.makeM4B("a.m4b", tags: F.meta("x", "y"))
        let epub = try f.makeEPUB("a.epub")
        let id = try f.importNew([m4b, epub], F.meta("Artemis", "Andy Weir"))
        let before = try state(f)
        _ = try f.service.save([try edit(f, id) { $0.metadata.genres = ["Thriller"] }])
        // The EPUB is replaced by something that is no EPUB: restoring its tags fails.
        try Data("not an epub".utf8).write(to: f.lib("Andy Weir/Artemis/Artemis.epub"))

        try f.service.undoLast()

        #expect(try state(f) == before)
        #expect(try f.tags(f.lib("Andy Weir/Artemis/Artemis.m4b")).genreSource == nil)
        #expect(try read(f.lib("Andy Weir/Artemis/Artemis.epub")) == "not an epub")
        try expectUndone(f, leavingImports: 1)
    }

    // Undo data that cannot be read is not undoable: nothing is offered, nothing is
    // half-done, and asking forgets it.
    @Test func unreadableUndoDataIsNotUndoable() throws {
        let f = try F()
        let id = try importM4B(f, F.meta("Artemis", "Andy Weir"))
        var change = LibraryChange()
        change.batch = .init(
            label: "Broken", moves: [
                MoveRecord(from: f.inbox.appendingPathComponent("in.m4b").path,
                           to: f.lib("Andy Weir/Artemis/Artemis.m4b").path, wasCopy: false)
            ], snapshot: Data("not json".utf8))
        try f.store.apply(change)
        try touch(f.service.undoFolder("stale").appendingPathComponent("old.img"))

        #expect(try f.service.undoLabel() == nil)
        #expect(throws: LibraryError.nothingToUndo) { try f.service.undoLast() }

        #expect(exists(f.lib("Andy Weir/Artemis/Artemis.m4b")))
        #expect(f.inboxTree().isEmpty)
        #expect(try f.store.book(id: id) != nil)
        // The journal and its undo folder are gone.
        #expect(try f.store.lastBatch() == nil)
        #expect(!f.hiddenTree().contains { $0.hasPrefix("undo") })
    }
}

/// A file manager that calls `willMove` before each move and `didMove` after it, with how many
/// it was asked for.
private final class WatchedFileManager: FileManager, @unchecked Sendable {
    var moves = 0
    var willMove: (Int) throws -> Void = { _ in }
    var didMove: (Int) throws -> Void = { _ in }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        moves += 1
        try willMove(moves)
        let move = moves
        try super.moveItem(at: srcURL, to: dstURL)
        try didMove(move)
    }
}

/// Putting files back that took each other's names, where it is cut short or the note of it fails.
@Suite struct UndoOfExchangedNamesTests {
    private struct Boom: Error {}

    // MARK: The files alone

    private struct Swapped {
        let f: LibraryFixture
        let files = WatchedFileManager()
        let one: URL, two: URL
        let records: [MoveRecord]
        let token = "token"
        var folder: URL { f.service.undoFolder(token) }

        /// Two files that have swapped their names: what was "one" is at "two.txt".
        init(alike: Bool = false) throws {
            f = try LibraryFixture(organiser: Organiser(fileManager: files))
            (one, two) = (f.lib("A/one.txt"), f.lib("A/two.txt"))
            try FileManager.default.createDirectory(at: one.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: f.service.undoFolder(token), withIntermediateDirectories: true)
            try Data("two".utf8).write(to: one)
            try Data((alike ? "one" : "the one").utf8).write(to: two)
            if alike { for url in [one, two] { try setDate(1_000_000, of: url) } }
            records = [MoveRecord(from: one.path, to: two.path, wasCopy: false), MoveRecord(from: two.path, to: one.path, wasCopy: false)]
        }

        func undo() throws { _ = try f.service.undoFiles(records, states: [], token: token, notingMoves: true) }
        /// Four moves put the two back. From this one on, every move fails.
        func fails(from move: Int) { files.willMove = { if $0 >= move { throw CocoaError(.fileWriteUnknown) } } }
        func worksAgain() throws {
            files.willMove = { _ in }
            try lock(false)
        }
        func lock(_ locked: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: folder.path)
        }
        func isSwapped() throws -> Bool { try read(one) == "two" && read(two).hasSuffix("one") }
        func isBack() throws -> Bool { try read(one).hasSuffix("one") && read(two) == "two" }
        func tree() -> [String] { f.libraryTree() }
    }

    private static func setDate(_ seconds: Double, of url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
    }

    /// Nothing can be written in the undo folder by the time the files are back.
    @Test func AM31z_whereNothingCanBeNotedTheFilesThemselvesShowIt() throws {
        let s = try Swapped()
        s.files.willMove = { if $0 == 4 { try s.lock(true) } }
        try s.undo()
        #expect(try s.isBack() && s.files.moves == 4)
        try s.worksAgain()
        for _ in 1...2 {
            try s.undo()
            #expect(try s.isBack() && s.files.moves == 4)
        }
    }

    /// The drive goes at each move in turn, and nothing can be put back then.
    @Test(arguments: 1...4) func AM31y_anUndoCutShortAtAnyMoveIsFinished(move: Int) throws {
        let s = try Swapped()
        s.fails(from: move)
        #expect(throws: (any Error).self) { try s.undo() }
        try s.worksAgain()
        // The drive keeps its dates to two seconds: a file it holds is still the same.
        for name in try FileManager.default.contentsOfDirectory(atPath: s.one.deletingLastPathComponent().path) {
            let url = s.one.deletingLastPathComponent().appendingPathComponent(name)
            let date = try #require(FileStamp(fileAt: url)).seconds
            try Self.setDate(Double(date / 2 * 2), of: url)
        }
        try s.undo()
        #expect(try s.isBack() && s.tree() == ["A", "A/one.txt", "A/two.txt"])
    }

    /// As on a network drive: a move was made, and an error comes back all the same.
    @Test(arguments: 1...4) func AM31y2_aMoveThatWasMadeAndSaidNotToBe(move: Int) throws {
        let s = try Swapped()
        s.files.didMove = { if $0 == move { throw POSIXError(.EIO) } }
        let error = #expect(throws: LibraryError.self) { try s.undo() }
        guard case .undoCutShort(_, canTryAgain: true)? = error else { Issue.record("\(String(describing: error))"); return }
        s.files.didMove = { _ in }
        try s.undo()
        #expect(try s.isBack() && s.tree() == ["A", "A/one.txt", "A/two.txt"])
    }

    @Test func AM31u_filesThatCannotBeToldApartAreNamedAndNotMoved() throws {
        let s = try Swapped(alike: true)
        s.files.willMove = { if $0 == 4 { try s.lock(true) } }
        try s.undo()
        try s.worksAgain()
        let error = #expect(throws: LibraryError.self) { try s.undo() }
        guard case .undoCutShort(let why, canTryAgain: false)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(why.contains("\"one.txt\"") && why.contains("\"two.txt\"") && why.contains("which is which"), "\(why)")
        #expect(try s.isBack() && s.files.moves == 4)
    }

    /// Three files that each took the next one's name, two of them alike: all that can be
    /// worked out is, and a file that can only be in one place frees the other for its like.
    @Test func AM31u3_aChainIsJudgedTogether() throws {
        let f = try LibraryFixture()
        let urls = ["1", "2", "3", "4"].map { f.lib("A/\($0).txt") }
        try FileManager.default.createDirectory(at: urls[0].deletingLastPathComponent(), withIntermediateDirectories: true)
        for (url, text) in zip(urls[1...], ["a", "b", "other"]) {
            try Data(text.utf8).write(to: url)
            try Self.setDate(1_000_000, of: url)
        }
        let records = (0..<3).map { MoveRecord(from: urls[$0].path, to: urls[$0 + 1].path, wasCopy: false) }
        func undo() throws { _ = try f.service.undoFiles(records, states: [], token: "token", notingMoves: true) }
        // The note as it is written before anything moves, and the app stopped then.
        let folder = f.service.undoFolder("token")
        try undo()
        #expect(try urls[..<3].map(read) == ["a", "b", "other"])
        let files = try records.map { record -> [String: Any] in
            let stamp = try #require(FileStamp(fileAt: URL(fileURLWithPath: record.from)))
            return [
                "record": ["from": record.from, "to": record.to, "wasCopy": false],
                "stamp": ["size": stamp.size, "seconds": stamp.seconds, "nanoseconds": stamp.nanoseconds],
            ]
        }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("moved-back"))
        try JSONSerialization.data(withJSONObject: files).write(to: folder.appendingPathComponent("moved-back.begun"))
        // Back already: left so.
        try undo()
        #expect(try urls[..<3].map(read) == ["a", "b", "other"])
        // None is back.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("moved-back"))
        try JSONSerialization.data(withJSONObject: files).write(to: folder.appendingPathComponent("moved-back.begun"))
        for index in (0..<3).reversed() { try FileManager.default.moveItem(at: urls[index], to: urls[index + 1]) }
        try undo()
        #expect(try urls[..<3].map(read) == ["a", "b", "other"])
        #expect(!FileManager.default.fileExists(atPath: urls[3].path))
    }

    /// The attempt that is to finish an undo is cut short as well, at any of its moves.
    @Test(arguments: 2...4, 1...3) func aRetryThatIsCutShortIsFinished(first: Int, second: Int) throws {
        let s = try Swapped()
        s.fails(from: first)
        #expect(throws: (any Error).self) { try s.undo() }
        s.files.moves = 0
        s.fails(from: second)
        // There may be fewer moves left to make than that.
        do { try s.undo() } catch {
            guard case LibraryError.undoCutShort(_, canTryAgain: true) = error else { throw error }
        }
        try s.worksAgain()
        try s.undo()
        #expect(try s.isBack() && s.tree() == ["A", "A/one.txt", "A/two.txt"])
    }

    /// Nothing shows whether files that swapped names were moved: a note that cannot be read
    /// says no more than that an undo was begun.
    @Test func aSwapWhoseNoteCannotBeReadIsLeftAsItIs() throws {
        let s = try Swapped()
        try Data().write(to: s.folder.appendingPathComponent("moved-back.begun"))
        let error = #expect(throws: LibraryError.self) { try s.undo() }
        guard case .undoCutShort(_, canTryAgain: false)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(try s.isSwapped() && s.files.moves == 0)
    }

    /// One operation with a swap and a chain, all put back, and the chain's files named forward
    /// by hand: the chain's names say nothing of the swap, which stays as it is.
    @Test(arguments: [false, true]) func aSwapBesideAChainIsNotSwappedAgain(failsFirst: Bool) throws {
        let s = try Swapped()
        let urls = ["1", "2", "3"].map { s.f.lib("B/\($0).txt") }
        try FileManager.default.createDirectory(at: urls[0].deletingLastPathComponent(), withIntermediateDirectories: true)
        for url in urls[1...] { try Data(url.lastPathComponent.utf8).write(to: url) }
        let records = s.records + (0..<2).map { MoveRecord(from: urls[$0].path, to: urls[$0 + 1].path, wasCopy: false) }
        func undo() throws { try s.f.service.undoFiles(records, states: [], token: s.token, notingMoves: true) }
        func expectBack() throws {
            #expect(try s.isBack() && urls[..<2].map(read) == ["2.txt", "3.txt"])
            #expect(!FileManager.default.fileExists(atPath: urls[2].path))
        }
        try undo()
        try expectBack()
        for index in (0..<2).reversed() { try FileManager.default.moveItem(at: urls[index], to: urls[index + 1]) }
        if failsFirst {
            s.files.willMove = { _ in throw CocoaError(.fileWriteUnknown) }
            #expect(throws: (any Error).self) { try undo() }
            #expect(try s.isBack())
            try s.worksAgain()
        }
        for _ in 1...2 {
            try undo()
            try expectBack()
        }
    }

    /// A file that came from another drive is back there, and the drive is away. Its name there
    /// looks free, and the library has files at all the new names, one of them another file.
    @Test func aNameOnADriveThatIsAwayIsNotTakenForFree() throws {
        let files = WatchedFileManager()
        let f = try LibraryFixture(organiser: Organiser(fileManager: files))
        let drive = f.base.appendingPathComponent("Drive")
        let (new, one, two) = (drive.appendingPathComponent("new.txt"), f.lib("A/1.txt"), f.lib("A/2.txt"))
        for folder in [drive, f.lib("A")] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("new".utf8).write(to: one)
        try Data("own".utf8).write(to: two)
        let records = [MoveRecord(from: one.path, to: two.path, wasCopy: false), MoveRecord(from: new.path, to: one.path, wasCopy: false)]
        func undo() throws { try f.service.undoFiles(records, states: [], token: "token", notingMoves: true) }
        try undo()
        #expect(try read(new) == "new" && read(one) == "own")

        try FileManager.default.moveItem(at: drive, to: f.base.appendingPathComponent("Away"))
        try FileManager.default.moveItem(at: one, to: two)
        try Data("another".utf8).write(to: one)
        let moves = files.moves
        try undo()
        #expect(try read(one) == "another" && read(two) == "own" && files.moves == moves)
        #expect(f.hiddenTree().contains("undo/token/moved-back"))
    }

    /// One is changed between the attempts, and the other has a temporary name.
    @Test func AM31u2_aFileWithATemporaryNameIsToldOf() throws {
        let s = try Swapped()
        s.fails(from: 4)
        #expect(throws: (any Error).self) { try s.undo() }
        try s.worksAgain()
        let back = try #require([s.one, s.two].first { FileManager.default.fileExists(atPath: $0.path) })
        try Data("changed by another program".utf8).write(to: back)
        let (tree, moves) = (s.tree(), s.files.moves)
        let error = #expect(throws: LibraryError.self) { try s.undo() }
        guard case .undoCutShort(let why, canTryAgain: false)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(why.contains("/.voxcarrel-moving-"), "\(why)")
        #expect(why.contains("are hidden in the Finder: press ⌘⇧. (Command-Shift-full stop)") && why.contains("or one of them is not there"), "\(why)")
        #expect(s.tree() == tree && s.files.moves == moves)
    }

    /// A move that fails leaves everything as it was, and nothing that would stop the next
    /// attempt, whatever becomes of the files meanwhile.
    @Test(arguments: [false, true]) func AM31v_anAttemptThatFailedIsNoHindrance(alike: Bool) throws {
        let s = try Swapped(alike: alike)
        s.files.willMove = { if $0 == 3 { throw CocoaError(.fileWriteUnknown) } }
        #expect(throws: CocoaError.self) { try s.undo() }
        #expect(try s.isSwapped())
        if !alike { try Data("another one".utf8).write(to: s.two) }
        try s.worksAgain()
        try s.undo()
        #expect(try s.isBack())
    }

    // MARK: Whole operations

    /// Books of two parts each that one operation gave each other's names, and another title
    /// in their tags.
    private struct Operation {
        let f: LibraryFixture
        let files = WatchedFileManager()
        let books: [Int64]
        let was: [String?]
        let tree: [String]

        init(books count: Int = 1) throws {
            let f = try LibraryFixture(organiser: Organiser(fileManager: files))
            self.f = f
            var operation = LibraryService.PendingOperation()
            var ids: [Int64] = []
            for number in 1...count {
                let parts = try (1...2).map {
                    try f.makeM4B("\(number)/\($0).m4a", tags: LibraryFixture.meta("x", "y"), seconds: Double(2 * number + $0) / 2)
                }
                ids.append(try f.importNew(parts, LibraryFixture.meta("Book \(number)", "An Author")))
            }
            books = ids
            was = try Self.sounds(f, ids)
            tree = f.libraryTree()
            for id in ids {
                let book = try #require(try f.store.book(id: id))
                let rows = try f.store.files(bookId: id)
                let urls = rows.map { f.store.url(for: $0) }
                let records = try f.service.organiser.transfer(
                    [PlannedMove(from: urls[0], to: urls[1]), PlannedMove(from: urls[1], to: urls[0])], mode: .move)
                let states = try urls.map { url in
                    let before = try f.io.read(url).metadata
                    var after = before
                    after.title = "Changed"
                    try f.io.write(after, cover: .keep, part: nil, to: url)
                    return FileState(pathAfter: url.path, metadataBefore: before, part: nil, trackBefore: nil, coverBefore: nil)
                }
                operation.writes.append(.init(book: book, files: rows))
                operation.snapshots.append(
                    BookSnapshot(bookId: id, bookBefore: book, filesBefore: rows, fileStates: states, storedCoverBefore: nil))
                operation.storedCovers.append(.keep)
                operation.itemRecords.append(records)
            }
            _ = try f.service.commit(operation, label: "Swap")
            files.moves = 0
        }

        static func sounds(_ f: LibraryFixture, _ ids: [Int64]) throws -> [String?] {
            try ids.flatMap { try f.store.files(bookId: $0).map { ContentPrint.of(f.store.url(for: $0)) } }
        }
        func titles() throws -> [String] {
            try books.flatMap { try f.store.files(bookId: $0).map { try f.io.read(f.store.url(for: $0)).metadata.title } }
        }
        /// Every file is where it was, by its sound, with its own tags, and nothing is left over.
        func isUndone() throws -> Bool {
            let titlesBefore = books.indices.flatMap { ["Book \($0 + 1)", "Book \($0 + 1)"] }
            return try Self.sounds(f, books) == was && titles() == titlesBefore && f.libraryTree() == tree
                && f.store.lastBatch()?.label != "Swap" && !f.hiddenTree().contains { $0.contains("moved-back") }
        }
        func failsToWriteTheCatalogue() throws {
            f.service.beforeCommit = { throw Boom() }
            #expect(throws: Boom.self) { try f.service.undoLast() }
            f.service.beforeCommit = nil
            #expect(try Self.sounds(f, books) == was)
        }
    }

    /// As on a network drive: the note has its name, and an error comes back all the same.
    @Test(arguments: [false, true]) func AM31s_aNoteThatWasMadeAndSaidNotToBe(openedAnew: Bool) throws {
        let o = try Operation()
        let real = o.f.service.renameNote
        o.f.service.renameNote = { try real($0, $1); throw POSIXError(.EIO) }
        try o.failsToWriteTheCatalogue()
        let service = openedAnew ? LibraryService(store: o.f.store, metadataIO: FileMetadataIO(), organiser: Organiser()) : o.f.service
        try service.undoLast()
        #expect(try o.isUndone())
    }

    @Test(arguments: [false, true]) func AM31t_aNoteThatCannotBeGivenItsName(openedAnew: Bool) throws {
        let o = try Operation()
        o.f.service.renameNote = { _, _ in throw POSIXError(.EIO) }
        try o.failsToWriteTheCatalogue()
        let service = openedAnew ? LibraryService(store: o.f.store, metadataIO: FileMetadataIO(), organiser: Organiser()) : o.f.service
        try service.undoLast()
        #expect(try o.isUndone())
    }

    @Test func AM31w_aNoteThatFailsDoesNotStopTheUndo() throws {
        let o = try Operation()
        o.f.service.renameNote = { _, _ in throw POSIXError(.EIO) }
        try o.f.service.undoLast()
        #expect(try o.isUndone() && o.files.moves == 4)
    }

    /// Four files get temporary names, then the two of one book their own, and then nothing
    /// can be moved any more, not even back.
    @Test func AM31x_theBookThatWasNotPutBackYetIsFinished() throws {
        let o = try Operation(books: 2)
        o.files.willMove = { if $0 > 6 { throw CocoaError(.fileWriteUnknown) } }
        let error = #expect(throws: LibraryError.self) { try o.f.service.undoLast() }
        guard case .undoCutShort(_, canTryAgain: true)? = error else { Issue.record("\(String(describing: error))"); return }
        let now = try Operation.sounds(o.f, o.books)
        #expect(Array(now[2...]) == Array(o.was[2...]) && Array(now[..<2]) == [nil, nil])
        o.files.willMove = { _ in }
        o.files.moves = 0
        try o.f.service.undoLast()
        // The two with temporary names, and no other.
        #expect(try o.isUndone() && o.files.moves == 2)
    }

    // MARK: The same by way of an import and a save

    /// Files that lay in the library folder already, named as the parts of their books in the
    /// wrong order: the import that put each book in order gave its two files each other's names.
    private struct Exchange {
        let f: LibraryFixture
        let files = WatchedFileManager()
        /// The two files of each book.
        let urls: [URL]
        let was: [String?]
        let titlesBefore: [String]
        let tree: [String]

        init(books count: Int = 1) throws {
            let f = try LibraryFixture(organiser: Organiser(fileManager: files))
            self.f = f
            var urls: [URL] = [], titles: [String] = [], items: [ImportItem] = []
            for number in 1...count {
                let folder = f.lib("An Author/Book \(number)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let parts = try (1...2).map { part in
                    titles.append("Old \(number).\(part)")
                    let made = try f.makeM4B(
                        "\(number)/\(part).m4a", tags: LibraryFixture.meta(titles.last!, "Old Author"), seconds: Double(2 * number + part) / 2)
                    let url = folder.appendingPathComponent("0\(part) - Book \(number).m4a")
                    try FileManager.default.moveItem(at: made, to: url)
                    return url
                }
                urls += parts
                items.append(ImportItem(candidate: f.candidate(parts.reversed(), LibraryFixture.meta("Book \(number)", "An Author"))))
            }
            self.urls = urls
            titlesBefore = titles
            was = urls.map(ContentPrint.of)
            tree = f.libraryTree()
            for outcome in try f.service.importItems(items).outcomes { _ = try f.importedId(outcome) }
            // Each pair has swapped its names, and nothing else changed.
            #expect(sounds() == stride(from: 0, to: was.count, by: 2).flatMap { [was[$0 + 1], was[$0]] } && f.libraryTree() == tree)
            files.moves = 0
        }

        func sounds() -> [String?] { urls.map(ContentPrint.of) }
        /// Every file is where it was, by its sound, with its own tags, and nothing is left over.
        func isUndone() throws -> Bool {
            try sounds() == was && urls.map { try f.io.read($0).metadata.title } == titlesBefore && f.libraryTree() == tree
                && f.store.books().isEmpty && f.store.lastBatch() == nil && !f.hiddenTree().contains { $0.hasPrefix("undo") }
        }
        func failsToWriteTheCatalogue() throws {
            f.service.beforeCommit = { throw Boom() }
            #expect(throws: Boom.self) { try f.service.undoLast() }
            f.service.beforeCommit = nil
            #expect(sounds() == was)
        }
    }

    /// The service as it is, or that of the library opened again.
    private static func service(_ f: LibraryFixture, openedAnew: Bool) throws -> LibraryService {
        guard openedAnew else { return f.service }
        return LibraryService(store: try LibraryStore(libraryRoot: f.root))
    }

    /// The files are back and noted to be, and the catalogue could not be written.
    @Test(arguments: [false, true]) func swappedFilesAreNotSwappedAgain(openedAnew: Bool) throws {
        let o = try Exchange(books: 2)
        try o.failsToWriteTheCatalogue()
        try Self.service(o.f, openedAnew: openedAnew).undoLast()
        #expect(o.sounds() == o.was)
        #expect(try o.isUndone() && o.files.moves == 8)
    }

    /// Three books that one save gave each the name the next one had. Five moves put them back:
    /// two files get temporary names, the third its own, and then the two theirs.
    private struct Chain {
        let f: LibraryFixture
        let files = WatchedFileManager()
        let titles = ["One", "Two", "Three", "Four"]
        let ids: [Int64]
        let urls: [URL]
        let was: [String?]
        let tree: [String]

        init() throws {
            let f = try LibraryFixture(organiser: Organiser(fileManager: files))
            self.f = f
            let titles = titles
            let ids = try (0..<3).map { index in
                try f.importNew(
                    [try f.makeM4B("\(index).m4b", tags: LibraryFixture.meta("x", "y"), seconds: Double(index + 2) / 2)],
                    LibraryFixture.meta(titles[index], "An Author"))
            }
            self.ids = ids
            urls = titles.map { f.lib("An Author/\($0)/\($0).m4b") }
            (was, tree) = (urls.map(ContentPrint.of), f.libraryTree())
            let outcomes = try f.service.save(try (0..<3).reversed().map { index in
                var edit = BookEdit(book: try #require(try f.store.book(id: ids[index])))
                edit.metadata.title = titles[index + 1]
                return edit
            })
            #expect(outcomes.count == 3 && urls.map(ContentPrint.of) == [nil] + was[..<3])
            files.moves = 0
        }

        func sounds() -> [String?] { urls.map(ContentPrint.of) }
        func note(_ name: String) throws -> URL { f.service.undoFolder(try f.snapshot().token).appendingPathComponent(name) }
        func failsToWriteTheCatalogue() throws {
            f.service.beforeCommit = { throw Boom() }
            #expect(throws: Boom.self) { try f.service.undoLast() }
            f.service.beforeCommit = nil
            #expect(sounds() == was)
        }
        /// As the person does in the Finder, for an app that says the files are missing.
        func giveTheNewNamesByHand() throws {
            for index in (0..<3).reversed() {
                try FileManager.default.createDirectory(at: urls[index + 1].deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: urls[index], to: urls[index + 1])
                try FileManager.default.removeItem(at: urls[index].deletingLastPathComponent())
            }
        }
        func rename(_ from: Int, _ to: Int) throws {
            try FileManager.default.createDirectory(at: urls[to].deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: urls[from], to: urls[to])
        }
        /// Gives each of the three files, wherever it is, the name at that place in `titles`.
        func arrange(_ places: [Int]) throws {
            let now = sounds(), aside = f.base.appendingPathComponent("Aside")
            try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
            for file in 0..<3 {
                let url = urls[try #require(now.firstIndex(of: was[file]))]
                try FileManager.default.moveItem(at: url, to: aside.appendingPathComponent("\(file)"))
                let folder = url.deletingLastPathComponent()
                if try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty { try FileManager.default.removeItem(at: folder) }
            }
            for file in 0..<3 {
                let url = urls[places[file]]
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: aside.appendingPathComponent("\(file)"), to: url)
            }
        }
        /// Every book has its title and its file again, with its tags, and nothing is left over.
        func expectUndone(sourceLocation: SourceLocation = #_sourceLocation) throws {
            #expect(sounds() == was && f.libraryTree() == tree, sourceLocation: sourceLocation)
            #expect(try urls[..<3].map { try f.io.read($0).metadata.title } == Array(titles[..<3]), sourceLocation: sourceLocation)
            #expect(try ids.map { try f.store.book(id: $0)?.title } == titles[..<3].map { $0 }, sourceLocation: sourceLocation)
            #expect(!f.hiddenTree().contains { $0.contains("moved-back") }, sourceLocation: sourceLocation)
        }
    }

    @Test(arguments: [false, true]) func aChainOfNewTitlesIsUndoneAtASecondTry(openedAnew: Bool) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        #expect(try Self.service(c.f, openedAnew: openedAnew).undoLast() == "Edit 3 books")
        try c.expectUndone()
    }

    /// The files are noted to be back, but were given their new names again by hand since.
    @Test(arguments: [false, true]) func filesThatWereNamedForwardByHandAreMovedBack(openedAnew: Bool) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        try c.giveTheNewNamesByHand()
        try Self.service(c.f, openedAnew: openedAnew).undoLast()
        try c.expectUndone()
    }

    /// What a person did by hand in the Finder once the files were back and the catalogue was not,
    /// as which of the names each file was given, in order.
    private static let byHand: [[(Int, Int)]] = [
        [(0, 3)],  // The app misses Four, and One is a file no book has: by names, all are forward.
        [(2, 3), (1, 2)],  // One is left where it is.
        [(2, 3)],
        [(2, 3), (1, 2), (0, 1)],
    ]

    /// Each file is known by its size and date, whatever name it was given.
    @Test(arguments: 0..<4, [false, true]) func filesNamedByHandEachGoBackToTheirOwnName(hand: Int, openedAnew: Bool) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        for (from, to) in Self.byHand[hand] { try c.rename(from, to) }
        try Self.service(c.f, openedAnew: openedAnew).undoLast()
        try c.expectUndone()
    }

    /// The same cut short at each move, and then finished: also where a file was given a name that
    /// is neither its own nor the one the operation gave it.
    @Test(arguments: [([0, 2, 3], 3), ([3, 2, 1], 5), ([1, 2, 0], 6)].flatMap { places, moves in (1...moves).map { (places, $0) } })
    func puttingThoseBackCanBeCutShortToo(places: [Int], move: Int) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        try c.arrange(places)
        c.files.moves = 0
        c.files.willMove = { if $0 >= move { throw CocoaError(.fileWriteUnknown) } }
        #expect(throws: LibraryError.self) { try c.f.service.undoLast() }
        c.files.willMove = { _ in }
        try c.f.service.undoLast()
        try c.expectUndone()
    }

    /// Where a try cannot tell the files apart, what it finds at each name is not noted as the
    /// file that belongs there, or the next one would undo a right repair by hand. Here it
    /// leaves the files as they are, or moves them by their names alone.
    @Test(arguments: [[0, 2, 3], [3, 2, 1]], 0..<3) func whatWasOnlyGuessedIsNotNoted(places: [Int], changed: Int) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        try c.arrange(places)
        try Self.setDate(1_000_000, of: c.urls[places[changed]])
        c.f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try c.f.service.undoLast() }
        c.f.service.beforeCommit = nil
        try c.arrange([0, 1, 2])
        try c.f.service.undoLast()
        try c.expectUndone()
    }

    /// The same where the try that goes by the names is cut short, and the one that finishes it
    /// cannot write the catalogue.
    @Test(arguments: 2...5) func whatWasGuessedBeforeItWasCutShortIsNotNotedEither(move: Int) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        try c.arrange([3, 2, 1])
        try Self.setDate(1_000_000, of: c.urls[3])
        c.files.moves = 0
        c.files.willMove = { if $0 >= move { throw CocoaError(.fileWriteUnknown) } }
        #expect(throws: LibraryError.self) { try c.f.service.undoLast() }
        c.files.willMove = { _ in }
        c.f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try c.f.service.undoLast() }
        c.f.service.beforeCommit = nil
        try c.arrange([0, 1, 2])
        try c.f.service.undoLast()
        try c.expectUndone()
    }

    /// A swap made again by hand, with one file changed, and put right by hand after a try.
    @Test(arguments: [false, true]) func whatWasOnlyGuessedOfASwapIsNotNoted(firstChanged: Bool) throws {
        let s = try Swapped()
        func swap() throws {
            let aside = s.f.lib("A/aside.txt")
            for (from, to) in [(s.one, aside), (s.two, s.one), (aside, s.two)] { try FileManager.default.moveItem(at: from, to: to) }
        }
        try s.undo()
        try swap()
        try Self.setDate(1_000_000, of: firstChanged ? s.two : s.one)
        try s.undo()
        #expect(try s.isSwapped())
        try swap()
        try s.undo()
        #expect(try s.isBack() && s.tree() == ["A", "A/one.txt", "A/two.txt"])
    }

    /// One was given the last name and changed by another program: that is not known for it any
    /// more, but the other two are seen to be where they belong, and are not moved.
    @Test func aChangedFileDoesNotMakeTheOthersMove() throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        try c.rename(0, 3)
        try Data("changed".utf8).write(to: c.urls[3])
        c.files.moves = 0
        try c.f.service.undoLast()
        #expect(c.sounds()[1...2] == c.was[1...2] && c.files.moves == 0)
    }

    /// A pure swap, whose names say nothing, swapped again by hand.
    @Test func aSwapMadeAgainByHandIsPutBack() throws {
        let s = try Swapped()
        try s.undo()
        let aside = s.f.lib("A/aside.txt")
        for (from, to) in [(s.one, aside), (s.two, s.one), (aside, s.two)] { try FileManager.default.moveItem(at: from, to: to) }
        #expect(try s.isSwapped())
        try s.undo()
        #expect(try s.isBack() && s.tree() == ["A", "A/one.txt", "A/two.txt"])
    }

    /// The same, where that attempt fails at once, or is cut short, and the next one finishes it.
    @Test(arguments: 1...5) func anUndoBegunAfreshCanBeCutShortToo(move: Int) throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        try c.giveTheNewNamesByHand()
        c.files.moves = 0
        c.files.willMove = { if $0 >= move { throw CocoaError(.fileWriteUnknown) } }
        #expect(throws: LibraryError.self) { try c.f.service.undoLast() }
        c.files.willMove = { _ in }
        try c.f.service.undoLast()
        try c.expectUndone()
    }

    /// As a loss of power can leave the note, before anything was moved.
    @Test(arguments: ["", "[{"]) func aNoteThatCannotBeReadDoesNotHinderWhereNothingWasMoved(note: String) throws {
        let c = try Chain()
        let begun = try c.note("moved-back.begun")
        try FileManager.default.createDirectory(at: begun.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(note.utf8).write(to: begun)
        try c.f.service.undoLast()
        try c.expectUndone()
    }

    /// Cut short at each move. At the third only temporary names were given, so the first name
    /// is free and the last one taken, as if nothing had been moved.
    @Test(arguments: 2...5) func aNoteThatCannotBeReadStopsTheUndoWhereFilesWereMoved(move: Int) throws {
        let c = try Chain()
        c.files.willMove = { if $0 >= move { throw CocoaError(.fileWriteUnknown) } }
        #expect(throws: LibraryError.self) { try c.f.service.undoLast() }
        c.files.willMove = { _ in }
        try Data().write(to: try c.note("moved-back.begun"))
        let (tree, moves) = (c.f.libraryTree(), c.files.moves)
        let error = #expect(throws: LibraryError.self) { try c.f.service.undoLast() }
        guard case .undoCutShort(_, canTryAgain: false)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(c.f.libraryTree() == tree && c.files.moves == moves)
        #expect(FileManager.default.fileExists(atPath: try c.note("moved-back.begun").path))
    }

    /// While the library's drive is away nothing is there, the note included.
    @Test func aDriveThatWasAwayChangesNothing() throws {
        let c = try Chain()
        try c.failsToWriteTheCatalogue()
        let away = c.f.base.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: c.f.root, to: away)
        #expect(throws: LibraryError.self) { try c.f.service.undoLast() }
        try? FileManager.default.removeItem(at: c.f.root)
        try FileManager.default.moveItem(at: away, to: c.f.root)
        let moves = c.files.moves
        try c.f.service.undoLast()
        try c.expectUndone()
        #expect(c.files.moves == moves)
    }

    /// Two books whose new names are not ones the other had: nothing is noted, and a second try
    /// sees by the names alone that the files are back.
    @Test func whereNoNamesOverlapNothingIsNoted() throws {
        let files = WatchedFileManager()
        let f = try LibraryFixture(organiser: Organiser(fileManager: files))
        let ids = try ["One", "Two"].map {
            try f.importNew([try f.makeM4B("\($0).m4b", tags: LibraryFixture.meta("x", "y"))], LibraryFixture.meta($0, "An Author"))
        }
        let tree = f.libraryTree()
        _ = try f.service.save(try ids.map { id in
            var edit = BookEdit(book: try #require(try f.store.book(id: id)))
            edit.metadata.title += " More"
            return edit
        })
        let hidden = f.hiddenTree()
        f.service.renameNote = { _, _ in Issue.record("a note was made") }
        files.moves = 0
        f.service.beforeCommit = { throw Boom() }
        for _ in 1...2 {
            #expect(throws: Boom.self) { try f.service.undoLast() }
            #expect(f.libraryTree() == tree && f.hiddenTree() == hidden && files.moves == 2)
        }
        f.service.beforeCommit = nil
        try f.service.undoLast()
        #expect(f.libraryTree() == tree && files.moves == 2)
        #expect(try ids.map { try f.store.book(id: $0)?.title } == ["One", "Two"])
    }

    /// As on a network drive: the note has its name, and an error comes back all the same.
    @Test(arguments: [false, true]) func aNoteThatWasMadeAndSaidNotToBe(openedAnew: Bool) throws {
        let o = try Exchange()
        let real = o.f.service.renameNote
        o.f.service.renameNote = { try real($0, $1); throw POSIXError(.EIO) }
        try o.failsToWriteTheCatalogue()
        try Self.service(o.f, openedAnew: openedAnew).undoLast()
        #expect(try o.isUndone())
    }

    @Test(arguments: [false, true]) func aNoteThatCannotBeGivenItsName(openedAnew: Bool) throws {
        let o = try Exchange()
        o.f.service.renameNote = { _, _ in throw POSIXError(.EIO) }
        try o.failsToWriteTheCatalogue()
        try Self.service(o.f, openedAnew: openedAnew).undoLast()
        #expect(try o.isUndone())
    }

    @Test func aNoteThatFailsDoesNotStopTheUndo() throws {
        let o = try Exchange()
        o.f.service.renameNote = { _, _ in throw POSIXError(.EIO) }
        try o.f.service.undoLast()
        #expect(try o.isUndone() && o.files.moves == 4)
    }

    /// Four files get temporary names, then the two of one book their own, and then nothing
    /// can be moved any more, not even back.
    @Test func theBookThatWasNotPutBackYetIsFinished() throws {
        let o = try Exchange(books: 2)
        o.files.willMove = { if $0 > 6 { throw CocoaError(.fileWriteUnknown) } }
        let error = #expect(throws: LibraryError.self) { try o.f.service.undoLast() }
        guard case .undoCutShort(_, canTryAgain: true)? = error else { Issue.record("\(String(describing: error))"); return }
        let now = o.sounds()
        #expect(Array(now[2...]) == Array(o.was[2...]) && Array(now[..<2]) == [nil, nil])
        o.files.willMove = { _ in }
        o.files.moves = 0
        try o.f.service.undoLast()
        // The two with temporary names, and no other.
        #expect(try o.isUndone() && o.files.moves == 2)
    }
}
