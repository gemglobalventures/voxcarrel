import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// The columns a calibre library's owner made, brought across as fields of this
/// library. The tables here are as calibre 8.14 makes them (read from a library made
/// with it on 2026-11-30).
@Suite struct CalibreColumnTests {
    typealias F = LibraryFixture
    typealias Calibre = CalibreLibraryTests.Calibre

    /// Gives the calibre library one column of each kind, and the first book a value for each.
    static func addColumns(to calibre: Calibre) throws {
        try calibre.queue.write { db in
            try db.execute(sql: """
                CREATE TABLE custom_columns (id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT NOT NULL, name TEXT NOT NULL,
                    datatype TEXT NOT NULL, mark_for_delete BOOL DEFAULT 0 NOT NULL, editable BOOL DEFAULT 1 NOT NULL,
                    display TEXT DEFAULT "{}" NOT NULL, is_multiple BOOL DEFAULT 0 NOT NULL, normalized BOOL NOT NULL, UNIQUE(label));
                INSERT INTO custom_columns (id, label, name, datatype, is_multiple, normalized, display, mark_for_delete) VALUES
                    (1, 'translator', 'Translator', 'text', 0, 1, '{}', 0),
                    (2, 'sources', 'Sources', 'text', 1, 1, '{}', 0),
                    (3, 'notes', 'My Notes', 'comments', 0, 0, '{}', 0),
                    (4, 'universe', 'Universe', 'series', 0, 1, '{}', 0),
                    (5, 'shelf', 'Shelf', 'enumeration', 0, 1, '{"enum_values": ["Keep", "Lend", "Sell"]}', 0),
                    (6, 'timesread', 'Times Read', 'int', 0, 0, '{}', 0),
                    (7, 'price', 'Price', 'float', 0, 0, '{}', 0),
                    (8, 'readit', 'Read', 'bool', 0, 0, '{}', 0),
                    (9, 'myrating', 'My Rating', 'rating', 0, 1, '{}', 0),
                    (10, 'dateread', 'Date Read', 'datetime', 0, 0, '{}', 0),
                    (11, 'combo', 'Combo', 'composite', 0, 0, '{"composite_template": "{title} by {authors}"}', 0),
                    (12, 'gone', 'Gone', 'text', 0, 1, '{}', 1),
                    (13, 'broken', 'Broken', 'int', 0, 0, '{}', 0);
                """)
            for number in [1, 2, 4, 5] {
                try db.execute(sql: """
                    CREATE TABLE custom_column_\(number) (id INTEGER PRIMARY KEY AUTOINCREMENT, value TEXT NOT NULL COLLATE NOCASE, link TEXT NOT NULL DEFAULT "", UNIQUE(value));
                    CREATE TABLE books_custom_column_\(number)_link (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER NOT NULL, value INTEGER NOT NULL\(number == 4 ? ", extra REAL" : ""), UNIQUE(book, value));
                    """)
            }
            try db.execute(sql: """
                CREATE TABLE custom_column_9 (id INTEGER PRIMARY KEY AUTOINCREMENT, value INT NOT NULL, link TEXT NOT NULL DEFAULT "", UNIQUE(value));
                CREATE TABLE books_custom_column_9_link (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER NOT NULL, value INTEGER NOT NULL, UNIQUE(book, value));
                CREATE TABLE custom_column_3 (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER, value TEXT NOT NULL COLLATE NOCASE, UNIQUE(book));
                CREATE TABLE custom_column_6 (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER, value INT NOT NULL, UNIQUE(book));
                CREATE TABLE custom_column_7 (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER, value REAL NOT NULL, UNIQUE(book));
                CREATE TABLE custom_column_8 (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER, value BOOL NOT NULL, UNIQUE(book));
                CREATE TABLE custom_column_10 (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER, value timestamp NOT NULL, UNIQUE(book));
                CREATE TABLE custom_column_11 (id INTEGER PRIMARY KEY AUTOINCREMENT, book INTEGER, value TEXT NOT NULL COLLATE NOCASE, UNIQUE(book));
                INSERT INTO custom_column_1 (id, value) VALUES (1, 'Ann Goldstein');
                INSERT INTO books_custom_column_1_link (book, value) VALUES (1, 1);
                INSERT INTO custom_column_2 (id, value) VALUES (1, 'Humble Bundle'), (2, 'Standard Ebooks');
                INSERT INTO books_custom_column_2_link (book, value) VALUES (1, 1), (1, 2);
                INSERT INTO custom_column_3 (book, value) VALUES (1, '<p>Some <b>notes</b></p>');
                INSERT INTO custom_column_4 (id, value) VALUES (1, 'Cosmere');
                INSERT INTO books_custom_column_4_link (book, value, extra) VALUES (1, 1, 2.5);
                INSERT INTO custom_column_5 (id, value) VALUES (1, 'Lend');
                INSERT INTO books_custom_column_5_link (book, value) VALUES (1, 1);
                INSERT INTO custom_column_6 (book, value) VALUES (1, 3);
                INSERT INTO custom_column_7 (book, value) VALUES (1, 9.99);
                INSERT INTO custom_column_8 (book, value) VALUES (1, 1), (2, 0);
                INSERT INTO custom_column_9 (id, value) VALUES (1, 7);
                INSERT INTO books_custom_column_9_link (book, value) VALUES (1, 1);
                INSERT INTO custom_column_10 (book, value) VALUES (1, '2026-03-14 12:00:00+00:00');
                """)
        }
    }

    // CC1
    @Test func eachKindOfColumnIsReadAsTheKindOfFieldItBecomes() throws {
        let f = try F()
        let calibre = try Calibre(in: f.base)
        let first = try calibre.add("The Long Road", authors: ["Ann Author"])
        let second = try calibre.add("Other Book", authors: ["Bea Writer"])
        try Self.addColumns(to: calibre)
        let before = try calibre.snapshot()

        let read = try CalibreLibraryReader.read(calibre.folder)
        #expect(try calibre.snapshot() == before)
        // A column marked to be deleted is not there; one worked out from others is named and not brought.
        #expect(read.columns.map(\.label) == [
            "translator", "sources", "notes", "universe", "shelf", "timesread", "price", "readit", "myrating", "dateread",
            "combo", "broken",
        ])
        #expect(read.columns.map(\.kind) == [
            .text, .names, .longText, .series, .choice, .number, .number, .yesNo, .rating, .date, nil, .number,
        ])
        #expect(read.columns.first { $0.label == "shelf" }?.options == ["Keep", "Lend", "Sell"])
        #expect(read.columns.first { $0.label == "dateread" }?.name == "Date Read")

        let one = try #require(read.books.first { $0.candidate.sourceFolder == first }).extras.custom
        let said = Dictionary(uniqueKeysWithValues: one.map { ($0.column.label, $0.value) })
        #expect(said["translator"] == .text("Ann Goldstein"))
        #expect(said["sources"] == .names(["Humble Bundle", "Standard Ebooks"]))
        #expect(said["notes"] == .text("Some notes"))
        #expect(said["universe"] == .series(name: "Cosmere", number: "2.5"))
        #expect(said["shelf"] == .text("Lend"))
        #expect(said["timesread"] == .number(3) && said["price"] == .number(9.99))
        #expect(said["readit"] == .yesNo(true) && said["myrating"] == .rating(7))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(CalibreLibraryReader.day(of: Date(timeIntervalSince1970: 1_773_489_600), calendar: utc) == "2026-03-14")
        if case .date(let day)? = said["dateread"] { #expect(CustomValue.isDay(day)) } else { Issue.record("no date read") }
        #expect(said["combo"] == nil && said["broken"] == nil)
        // The second book said only that it has not been read.
        let two = try #require(read.books.first { $0.candidate.sourceFolder == second }).extras.custom
        #expect(two.map(\.column.label) == ["readit"] && two.first?.value == .yesNo(false))
    }

    // CC2
    @Test func broughtInTheColumnsAreFieldsAndTheBooksHaveTheirValues() throws {
        let f = try F().knowsFilesAgain()
        let calibre = try Calibre(in: f.base)
        try calibre.add("The Long Road", authors: ["Ann Author"])
        try calibre.add("Other Book", authors: ["Bea Writer"], formats: ["PDF"])
        try Self.addColumns(to: calibre)

        let read = try f.service.scanCalibreLibrary(calibre.folder)
        let result = try f.service.importItems(read.scan.candidates.map { ImportItem(candidate: $0) }, options: ImportOptions(mode: .copy))
        for (candidate, outcome) in zip(read.scan.candidates, result.outcomes) {
            let id = try f.importedId(outcome)
            let folder = try #require(candidate.sourceFolder)
            let extras = try #require(read.extras[folder])
            try f.service.apply(extras, toBook: id)
        }
        // A field for each column that has a value somewhere, of its kind, named as calibre names it.
        let fields = try f.store.customFields()
        #expect(fields.map(\.name) == [
            "Translator", "Sources", "My Notes", "Universe", "Shelf", "Times Read", "Price", "Read", "My Rating", "Date Read",
        ])
        #expect(fields.map(\.calibreLabel).contains("combo") == false)
        #expect(fields.first { $0.name == "Shelf" }?.kind == .choice)
        #expect(fields.first { $0.name == "Shelf" }?.options == ["Keep", "Lend", "Sell"])

        let road = try #require(try f.store.books().first { $0.title == "The Long Road" })
        func value(_ name: String, of book: Book) throws -> CustomValue? {
            book.value(of: try #require(fields.first { $0.name == name }))
        }
        #expect(try value("Translator", of: road) == .text("Ann Goldstein"))
        #expect(try value("Sources", of: road) == .names(["Humble Bundle", "Standard Ebooks"]))
        #expect(try value("Universe", of: road) == .series(name: "Cosmere", number: "2.5"))
        #expect(try value("Read", of: road) == .yesNo(true) && value("My Rating", of: road) == .rating(7))
        let other = try #require(try f.store.books().first { $0.title == "Other Book" })
        #expect(try value("Read", of: other) == .yesNo(false) && value("Translator", of: other) == nil)

        // Brought again, the same fields are filled, and what a book has is kept.
        var changed = road
        changed.setValue(.text("Someone Else"), of: try #require(fields.first { $0.name == "Translator" }))
        var edit = BookEdit(book: road)
        edit.customValues = changed.customValues
        _ = try f.service.save([edit])
        let roadId = try #require(road.id)
        let again = try #require(read.extras.values.first { $0.custom.count > 1 })
        try f.service.apply(again, toBook: roadId)
        #expect(try f.store.customFields().count == fields.count)
        let kept = try f.store.book(id: roadId)
        let after = try #require(kept)
        #expect(try value("Translator", of: after) == .text("Someone Else"))
    }

    // CC4
    @Test func eachColumnBecomesWhatTheOwnerChose() throws {
        let f = try F().knowsFilesAgain()
        let calibre = try Calibre(in: f.base)
        try calibre.add("The Long Road", authors: ["Ann Author"])
        try calibre.add("Other Book", authors: ["Bea Writer"], formats: ["PDF"])
        try Self.addColumns(to: calibre)
        // A field the library already has, and one of another kind.
        let mine = try f.store.save(CustomField(name: "Translated By", kind: .text))
        let count = try f.store.save(CustomField(name: "Count", kind: .number))
        let mineId = try #require(mine.id)
        let countId = try #require(count.id)
        let choices: [String: CalibreColumnChoice] = [
            "translator": .field(mineId),
            "sources": .tags,
            "readit": .finished,
            "myrating": .rating,
            "notes": .leaveOut,
            // Not of the column's kind: the column gets a field of its own.
            "shelf": .field(countId),
            // A field that is not there.
            "price": .field(9_999),
        ]

        let read = try f.service.scanCalibreLibrary(calibre.folder)
        #expect(read.columns.first { $0.label == "readit" }.map(CalibreColumnChoice.ofTheLibrarysOwn) == [.finished])
        #expect(read.columns.first { $0.label == "myrating" }.map(CalibreColumnChoice.ofTheLibrarysOwn) == [.rating])
        #expect(read.columns.first { $0.label == "sources" }.map(CalibreColumnChoice.ofTheLibrarysOwn) == [.tags])
        #expect(read.columns.first { $0.label == "translator" }.map(CalibreColumnChoice.ofTheLibrarysOwn) == [])
        let result = try f.service.importItems(read.scan.candidates.map { ImportItem(candidate: $0) }, options: ImportOptions(mode: .copy))
        for (candidate, outcome) in zip(read.scan.candidates, result.outcomes) {
            let id = try f.importedId(outcome)
            let folder = try #require(candidate.sourceFolder)
            let extras = try #require(read.extras[folder])
            try f.service.apply(extras, toBook: id, choices: choices)
        }

        let fields = try f.store.customFields()
        #expect(fields.map(\.name) == ["Translated By", "Count", "Universe", "Shelf", "Times Read", "Price", "Date Read"])
        let road = try #require(try f.store.books().first { $0.title == "The Long Road" })
        #expect(road.value(of: mine) == .text("Ann Goldstein"))
        #expect(road.value(of: count) == nil)
        let shelf = try #require(fields.first { $0.name == "Shelf" })
        let price = try #require(fields.first { $0.name == "Price" })
        #expect(road.value(of: shelf) == .text("Lend"))
        #expect(road.value(of: price) == .number(9.99))
        #expect(road.tags.contains("Humble Bundle") && road.tags.contains("Standard Ebooks"))
        // Seven half-stars are four stars; said to be read, it is finished.
        #expect(road.rating == 4 && road.readStatus == .finished)
        // The other book was said not to be read: it stays as it was.
        let other = try #require(try f.store.books().first { $0.title == "Other Book" })
        #expect(other.readStatus == .unread && other.rating == 0 && other.customValues.isEmpty)

        // What a book already has is kept: its rating, and where the owner is with it.
        let roadId = try #require(road.id)
        _ = try f.store.modifyBook(id: roadId) { book, _ in
            book.rating = 2
            book.setReadStatus(.inProgress)
        }
        let again = try #require(read.extras.values.first { $0.custom.count > 1 })
        try f.service.apply(again, toBook: roadId, choices: choices)
        let kept = try f.store.book(id: roadId)
        let after = try #require(kept)
        #expect(after.rating == 2 && after.readStatus == .inProgress)
        let fieldsAfter = try f.store.customFields()
        #expect(fieldsAfter.count == fields.count)
    }

    // CC3
    @Test func aCalibreLibraryWithNoSuchColumnsHasNone() throws {
        let f = try F()
        let calibre = try Calibre(in: f.base)
        try calibre.add("The Long Road", authors: ["Ann Author"])
        let read = try CalibreLibraryReader.read(calibre.folder)
        #expect(read.columns.isEmpty && read.books.first?.extras.custom.isEmpty == true)
        #expect(CalibreLibraryReader.kind(ofColumn: "composite", isMultiple: false) == nil)
        #expect(CalibreLibraryReader.kind(ofColumn: "text", isMultiple: true) == .names)
    }
}
