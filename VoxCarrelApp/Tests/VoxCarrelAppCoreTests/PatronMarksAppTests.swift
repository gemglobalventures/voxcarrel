import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Another person's marks are shown on the book under their name, and are not the book's highlights.
@MainActor
@Suite struct PatronMarksAppTests {
    typealias S = HighlightSamples

    private let title = "Quiet Rivers"

    /// Maya, with one mark of the book.
    private func mayaMarks(_ h: Harness) async throws -> Int64 {
        await h.model.addPatron(named: "Maya")
        let maya = try #require(h.model.patrons.last).id
        let service = LibraryService(store: try h.store())
        try service.keepMarks([S.incoming("m1", "A heron stood still.", location: 12, kind: .time)], from: .gleeman, ofBook: try h.id(title), for: maya)
        return maya
    }

    @Test func theSheetShowsAnotherPersonsMarksUnderTheirName() async throws {
        let h = try await Harness.demo()
        try await h.highlight(title, [S.incoming("a", "The river runs slow.", location: 20)])
        let maya = try await mayaMarks(h)
        try await h.select(title)
        let session = try await h.highlightsSheet()
        #expect(session.rows.map(\.text) == ["The river runs slow."])
        #expect(session.others.map(\.id) == [maya])
        #expect(session.others.map(\.name) == ["Maya"])
        #expect(session.others.first?.rows.map(\.text) == ["A heron stood still."])
    }

    /// The sheet's filter narrows other people's marks as it narrows the book's own highlights.
    @Test func theFilterNarrowsTheirMarksToo() async throws {
        let h = try await Harness.demo()
        try await h.highlight(title, [S.incoming("a", "The river runs slow.", location: 20)])
        let maya = try await mayaMarks(h)
        let service = LibraryService(store: try h.store())
        try service.keepMarks(
            [S.incoming("m1", "A heron stood still.", location: 12, kind: .time),
             S.incoming("m2", "The river bends.", location: 30, kind: .time)],
            from: .gleeman, ofBook: try h.id(title), for: maya)
        try await h.select(title)
        let session = try await h.highlightsSheet()
        session.filterText = "heron"
        #expect(session.rows.isEmpty)
        #expect(session.others.map(\.id) == [maya])
        #expect(session.others.first?.rows.count == 1)
        session.filterText = "river"
        #expect(session.rows.count == 1)
        #expect(session.others.first?.rows.count == 1)
        session.filterText = "lighthouse"
        #expect(session.others.isEmpty)
        session.filterText = ""
        #expect(session.others.first?.rows.count == 2)
    }

    /// A book the owner has not highlighted still leads to the marks someone else made of it.
    @Test func theInspectorLeadsToTheirMarksWhenTheOwnerHasNone() async throws {
        let h = try await Harness.demo()
        try await h.select(title)
        let none = try #require(h.model.inspectedHighlights)
        #expect(!none.canShowAll)
        #expect(none.others.isEmpty)
        let maya = try await mayaMarks(h)
        await h.model.reloadAll()
        await h.model.settle()
        let summary = try #require(h.model.inspectedHighlights)
        #expect(summary.first.isEmpty)
        #expect(summary.canShowAll)
        #expect(summary.others.count == 1)
        #expect(summary.others.first?.contains("Maya") == true)
        let session = try await h.highlightsSheet()
        #expect(session.others.map(\.id) == [maya])
    }

    @Test func theBookIsNotCountedAsHighlightedForTheirMarksAlone() async throws {
        let h = try await Harness.demo()
        _ = try await mayaMarks(h)
        h.model.sidebarSelection = .highlights
        await h.model.settle()
        await h.model.reloadAll()
        #expect(!h.titles.contains(title))
        #expect(h.model.highlightCount(for: try h.id(title)) == 0)
    }
}
