import Foundation
import Testing
@testable import VoxCarrelCore

/// Another person's marks are kept as theirs, apart from the library's highlights.
@Suite struct PatronMarksTests {
    typealias F = LibraryFixture

    private func book(_ f: F) throws -> Int64 {
        try #require(try f.store.insert(Book(metadata: BookMetadata(title: "Dune", authors: ["Frank Herbert"])), files: []).id)
    }

    private func marks(_ ids: [String], note: String? = nil) -> [IncomingHighlight] {
        ids.enumerated().map { index, id in
            var mark = IncomingHighlight(sourceId: id, text: "Words \(id)")
            mark.note = note
            mark.location = Double(index * 10)
            mark.endLocation = Double(index * 10 + 5)
            mark.locationKind = .time
            return mark
        }
    }

    @Test func aPersonsSetReplacesOnlyTheirOwn() throws {
        let f = try F()
        let id = try book(f)
        try f.service.keepHighlights(marks(["o1", "o2"]), from: .gleeman, ofBook: id)
        let amy = try f.store.addPatron(named: "Amy").id
        let ben = try f.store.addPatron(named: "Ben").id
        try f.service.keepMarks(marks(["a1", "a2"]), from: .gleeman, ofBook: id, for: amy)
        try f.service.keepMarks(marks(["b1", "b2"]), from: .gleeman, ofBook: id, for: ben)

        let report = try f.service.keepMarks(marks(["a2"]), from: .gleeman, ofBook: id, for: amy)
        #expect(report.removed == 1)
        #expect(try f.service.marks(ofBook: id, for: amy).map(\.sourceId) == ["a2"])
        #expect(try f.service.marks(ofBook: id, for: ben).map(\.sourceId) == ["b1", "b2"])
        #expect(try f.service.highlights(forBook: id).map(\.sourceId) == ["o1", "o2"])
        #expect(try f.service.marksOfOthers(ofBook: id).map(\.patronId) == [amy, ben, ben])
    }

    @Test func aNoteSentEmptyIsCleared() throws {
        let f = try F()
        let id = try book(f)
        let amy = try f.store.addPatron(named: "Amy").id
        try f.service.keepMarks(marks(["a1"], note: "Remember"), from: .gleeman, ofBook: id, for: amy)
        #expect(try f.service.marks(ofBook: id, for: amy).first?.note == "Remember")
        try f.service.keepMarks(marks(["a1"]), from: .gleeman, ofBook: id, for: amy)
        #expect(try f.service.marks(ofBook: id, for: amy).first?.note == nil)
    }

    @Test func marksGoWithTheirBook() throws {
        let f = try F()
        let id = try book(f)
        let amy = try f.store.addPatron(named: "Amy").id
        try f.service.keepMarks(marks(["a1"]), from: .player, ofBook: id, for: amy)
        try f.service.removeBook(id: id, moveFilesToTrash: false)
        #expect(try f.service.marks(ofBook: id, for: amy).isEmpty)
    }
}
