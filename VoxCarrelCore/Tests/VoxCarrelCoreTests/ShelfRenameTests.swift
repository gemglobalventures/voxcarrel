import Foundation
import GRDB
import Testing

@testable import VoxCarrelCore

/// A shelf's rules name genres and people by their words. When one is given another name
/// the rules follow, or "genre is not Horror" would take in every horror book.
@Suite struct ShelfRenameTests {
    typealias F = LibraryFixture

    private func titles(_ f: F, _ shelf: SmartShelf) throws -> Set<String> {
        let stored = try #require(try f.service.smartShelves().first { $0.id == shelf.id })
        return Set(try f.service.books(on: stored).map(\.title))
    }

    private func library() throws -> F {
        let f = try F()
        for (title, author, genre) in [("The Attic", "Ann Bell", "Horror"), ("The Garden", "Bo Reed", "Romance")] {
            var meta = F.meta(title, author)
            meta.genres = [genre]
            meta.narrators = ["Nan \(author)"]
            try f.store.insert(Book(metadata: meta, folderPath: nil, needsAttention: false), files: [])
        }
        return f
    }

    @Test func aRenamedGenreStaysOffAShelfThatLeavesItOut() throws {
        let f = try library()
        let off = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Off", conditions: [.not(.genre("Horror"))])))
        let on = try #require(try f.service.saveSmartShelf(SmartShelf(name: "On", conditions: [.genre("Horror")])))
        #expect(try titles(f, off) == ["The Garden"])
        try f.service.renameGenre("Horror", to: "Scary Tales")
        #expect(try titles(f, off) == ["The Garden"] && titles(f, on) == ["The Attic"])
        try f.service.undoLast()
        #expect(try titles(f, off) == ["The Garden"] && titles(f, on) == ["The Attic"])
        #expect(try f.service.smartShelves().suffix(2).map(\.conditions) == [[.not(.genre("Horror"))], [.genre("Horror")]])
    }

    @Test func aMergedGenreStaysOffToo() throws {
        let f = try library()
        let off = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Off", conditions: [.not(.genre("Horror"))])))
        let other = try #require(try f.service.genreList().first { !["Horror", "Romance"].contains($0.name) }?.name)
        try f.service.mergeGenre("Horror", into: other)
        #expect(try titles(f, off) == ["The Garden"])
    }

    @Test func aShelfChangedSinceIsNotPutBackByUndo() throws {
        let f = try library()
        var shelf = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Off", conditions: [.not(.genre("Horror"))])))
        try f.service.renameGenre("Horror", to: "Scary Tales")
        shelf.conditions = [.genre("Romance")]
        _ = try f.service.saveSmartShelf(shelf)
        try f.service.undoLast()
        #expect(try f.service.smartShelves().last?.conditions == [.genre("Romance")])
    }

    @Test func aRenamedPersonStaysOffAndUndoPutsTheRuleBack() throws {
        let f = try library()
        let author = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Author", conditions: [.not(.author("ann bell"))])))
        let narrator = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Narrator", conditions: [.not(.narrator("Nan Ann Bell"))])))
        try f.service.renamePerson(.authors, from: "Ann Bell", to: "Anne Bell")
        #expect(try titles(f, author) == ["The Garden"] && titles(f, narrator) == ["The Garden"])
        try f.service.renamePerson(.narrators, from: "Nan Ann Bell", to: "Nancy Bell")
        #expect(try titles(f, narrator) == ["The Garden"])
        try f.service.undoLast()
        #expect(try titles(f, narrator) == ["The Garden"])
        #expect(try f.service.smartShelves().last?.conditions == [.not(.narrator("Nan Ann Bell"))])
    }

    // MARK: A rule of a later version

    @Test func aShelfThatCannotBeReadSaysSoAndIsNotSavedOver() throws {
        let f = try library()
        let shelf = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Later", conditions: [.genre("Horror")])))
        let rule = #"{"matchesAll":true,"conditions":[{"moonPhase":{"_0":"full"}}]}"#
        try f.store.dbQueue.write { try $0.execute(sql: "UPDATE smartShelf SET rule = ?", arguments: [rule]) }
        var read = try #require(try f.service.smartShelves().last)
        #expect(read.id == shelf.id && read.conditions.isEmpty && read.isUnreadable)
        read.conditions = [.genre("Romance")]
        #expect(throws: LibraryError.self) { _ = try f.service.saveSmartShelf(read) }
        // Nor by a copy that has lost the mark.
        #expect(throws: LibraryError.self) {
            _ = try f.service.saveSmartShelf(SmartShelf(id: shelf.id, name: "Later", conditions: [.genre("Romance")]))
        }
        #expect(try f.store.dbQueue.read { try String.fetchOne($0, sql: "SELECT rule FROM smartShelf WHERE id = ?", arguments: [shelf.id]) } == rule)
    }

    // MARK: When not all of it goes as planned

    /// One book could not be given the new name: neither those that were nor that one may
    /// come on to a shelf that leaves the person out.
    @Test func aRenameThatPartlyFailsLetsNoBookIn() throws {
        let f = try library()
        let off = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Off", conditions: [.not(.author("Ann Bell"))])))
        var meta = F.meta("The Cellar", "Ann Bell")
        meta.genres = ["Horror"]
        try f.store.insert(Book(metadata: meta, folderPath: nil, needsAttention: false), files: [])
        var edit = BookEdit(book: try #require(try f.store.books().first { $0.title == "The Attic" }))
        edit.metadata.authors = ["Anne Bell"]
        var gone = edit
        gone.bookId = 9_999
        _ = try f.service.save([edit, gone], named: "Rename", following: .author(from: "Ann Bell", to: "Anne Bell"))
        #expect(try titles(f, off) == ["The Garden"])
        try f.service.undoLast()
        #expect(try titles(f, off) == ["The Garden"])
        #expect(try f.service.smartShelves().last?.conditions == [.not(.author("Ann Bell"))])
    }

    /// The shelf was given another rule after the rename: Undo keeps that, and what the
    /// shelf leaves out still stays off it.
    @Test func undoAfterAnotherRuleWasAddedLetsNoBookIn() throws {
        let f = try library()
        var off = try #require(try f.service.saveSmartShelf(SmartShelf(name: "Off", conditions: [.not(.genre("Horror"))])))
        try f.service.renameGenre("Horror", to: "Scary Tales")
        off.conditions = [.not(.genre("Scary Tales")), .unrated]
        _ = try f.service.saveSmartShelf(off)
        try f.service.undoLast()
        #expect(try titles(f, off) == ["The Garden"])
        #expect(try f.service.smartShelves().last?.conditions.contains(.unrated) == true)
    }

    /// A shelf that any one rule is enough for would be widened by a rule more: its rule
    /// is turned back in its place.
    @Test func undoTurnsARuleBackInAShelfThatAnyRuleIsEnoughFor() throws {
        let f = try library()
        var shelf = try #require(try f.service.saveSmartShelf(
            SmartShelf(name: "Any", matchesAll: false, conditions: [.not(.genre("Horror"))])))
        try f.service.renameGenre("Horror", to: "Scary Tales")
        shelf.conditions = [.not(.genre("Scary Tales")), .ratingAtLeast(5)]
        _ = try f.service.saveSmartShelf(shelf)
        try f.service.undoLast()
        #expect(try f.service.smartShelves().last?.conditions == [.not(.genre("Horror")), .ratingAtLeast(5)])
    }
}
