import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// GM1–GM4: marks read from the file Gleeman, the iPhone audiobook player, makes of them.
@Suite struct GleemanMarksTests {
    typealias F = LibraryFixture

    static let file = """
        {
          "books" : [
            {
              "authors" : ["Ines Calloway"],
              "duration" : 40000,
              "id" : "0B0F1F5E-3C1B-4F0E-9A52-0A6E1B0C1111",
              "marks" : [
                {
                  "changed" : "2026-12-09T10:00:00Z",
                  "chapter" : "The Coast",
                  "end" : 768,
                  "id" : "5D0B8B1C-7C56-4C0A-8C2B-2F5A7F1D2222",
                  "made" : "2026-12-09T09:14:05Z",
                  "note" : "For the talk",
                  "pressed" : 768,
                  "start" : 738,
                  "text" : "The map is not the coast, only a promise of it."
                },
                {
                  "changed" : "2026-12-09T10:00:00Z",
                  "chapter" : "The Coast",
                  "end" : 900,
                  "id" : "6E1C9C2D-8D67-4D1B-9D3C-3A6B8A2E3333",
                  "made" : "2026-12-09T09:20:00Z",
                  "note" : "Only a thought.",
                  "pressed" : 900,
                  "start" : 870,
                  "text" : ""
                }
              ],
              "narrator" : "",
              "title" : "Salt Road"
            },
            { "authors" : [], "duration" : 100, "id" : "7F2DAD3E-9E78-4E2C-AE4D-4B7C9B3F4444", "marks" : [], "narrator" : "", "title" : "Empty" }
          ],
          "exported" : "2026-12-12T08:00:00Z",
          "format" : "gleeman-marks",
          "version" : 1
        }
        """

    // GM1: each book is named as the file names it, with its marks as moments in the audio.
    @Test func GM1_theFileIsReadAsBooksWithMarks() throws {
        let books = try GleemanMarks.books(from: Data(Self.file.utf8))
        #expect(books.count == 1, "a book with no marks is left out")
        let salt = try #require(books.first)
        #expect(salt.title == "Salt Road" && salt.authors == ["Ines Calloway"] && salt.source == .gleeman && salt.ownedOn == nil)
        let first = try #require(salt.highlights.first)
        #expect(first.sourceId == "5D0B8B1C-7C56-4C0A-8C2B-2F5A7F1D2222" && first.text == "The map is not the coast, only a promise of it.")
        #expect(first.note == "For the talk" && first.location == 738 && first.endLocation == 768 && first.locationKind == HighlightLocationKind.time)
        #expect(first.madeAt == ISO8601DateFormatter().date(from: "2026-12-09T09:14:05Z"))
        #expect(salt.highlights[1].text.isEmpty && salt.highlights[1].note == "Only a thought.")
    }

    // GM2: any other file is said not to be one, and so is a later version this code cannot read.
    @Test func GM2_anotherFileIsNotOne() {
        #expect(throws: GleemanMarks.Problem.notGleemanMarks) { try GleemanMarks.books(from: Data("{\"format\":\"other\"}".utf8)) }
        #expect(throws: GleemanMarks.Problem.notGleemanMarks) { try GleemanMarks.books(from: Data("My Clippings".utf8)) }
        #expect(throws: GleemanMarks.Problem.newerVersion) {
            try GleemanMarks.books(from: Data("{\"format\":\"gleeman-marks\",\"version\":2,\"books\":[]}".utf8))
        }
        #expect(GleemanMarks.looksLikeMarks(Data(Self.file.utf8)) && !GleemanMarks.looksLikeMarks(Data("My Clippings".utf8)))
    }

    // GM3: marks land on the library's book by title and author; done again, nothing changes.
    @Test func GM3_marksLandOnTheLibrarysBook() throws {
        let f = try F()
        var tags = BookMetadata(title: "Salt Road", authors: ["Ines Calloway"])
        tags.genres = []
        let audio = try f.makeM4B("Salt Road.m4b", tags: tags)
        let salt = try f.importedId(try f.service.importItems([ImportItem(candidate: f.candidate([audio], tags))]).outcomes[0])
        let books = try GleemanMarks.books(from: Data(Self.file.utf8))
        let done = try f.service.bringInHighlights(books, apply: true)
        #expect(done.added == 2 && done.booksMatched == 1)
        let kept = try f.service.highlights(forBook: salt)
        #expect(kept.map(\.source) == [.gleeman, .gleeman] && kept.contains { $0.note == "For the talk" && $0.locationKind == HighlightLocationKind.time })
        #expect(try f.service.bringInHighlights(books, apply: true).changesNothing)
        #expect(HighlightSource.gleeman.title == "Gleeman")
    }

    // GM4: a note changed on the phone is changed here when the file is brought in again.
    @Test func GM4_aNoteChangedOnThePhoneIsChangedHere() throws {
        let f = try F()
        var tags = BookMetadata(title: "Salt Road", authors: ["Ines Calloway"])
        tags.genres = []
        let audio = try f.makeM4B("Salt Road.m4b", tags: tags)
        let salt = try f.importedId(try f.service.importItems([ImportItem(candidate: f.candidate([audio], tags))]).outcomes[0])
        _ = try f.service.bringInHighlights(try GleemanMarks.books(from: Data(Self.file.utf8)), apply: true)
        let changed = Self.file.replacingOccurrences(of: "For the talk", with: "For the talk in March")
        _ = try f.service.bringInHighlights(try GleemanMarks.books(from: Data(changed.utf8)), apply: true)
        #expect(try f.service.highlights(forBook: salt).contains { $0.note == "For the talk in March" })
        #expect(try f.service.highlights(forBook: salt).count == 2)
    }
}
