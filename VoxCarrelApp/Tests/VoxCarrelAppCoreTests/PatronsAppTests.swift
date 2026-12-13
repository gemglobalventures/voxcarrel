import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// The people of a library, added, renamed and removed in Settings.
@MainActor
@Suite struct PatronsAppTests {
    @Test func addingAPersonListsThemAndTurnsThePickerOn() async throws {
        let h = try await Harness.demo()
        #expect(h.model.patrons.map(\.name) == ["Me"])
        await h.model.addPatron(named: "Maya")
        #expect(h.model.patrons.map(\.name) == ["Me", "Maya"])
        let stats = h.model.statistics
        await stats.reload()
        #expect(stats.showsPeople)
    }

    @Test func aNameAlreadyTakenIsRefusedAndSaid() async throws {
        let h = try await Harness.demo()
        await h.model.addPatron(named: "Maya")
        #expect(h.model.alert == nil)
        await h.model.addPatron(named: "maya")
        #expect(h.model.patrons.count == 2)
        #expect(h.model.alert == "Someone here already has that name.")
    }

    @Test func renamingChangesTheNameShown() async throws {
        let h = try await Harness.demo()
        await h.model.addPatron(named: "Maya")
        let maya = try #require(h.model.patrons.last)
        await h.model.renamePatron(id: maya.id, to: "Mia")
        #expect(h.model.patrons.map(\.name) == ["Me", "Mia"])
        #expect(h.model.patronNames[maya.id] == "Mia")
    }

    @Test func removingKeepsTheirReadingsUnderTheirName() async throws {
        let h = try await Harness.demo()
        await h.model.addPatron(named: "Maya")
        let maya = try #require(h.model.patrons.last).id
        let book = try #require(h.model.rows.first).book.id!
        try h.store().addReading(toBook: book, on: Date(), basis: .byHand, for: maya)
        await h.model.removePatron(id: maya)
        #expect(h.model.patrons.map(\.name) == ["Me"])
        #expect(h.model.patronNames[maya] == "Maya")
        #expect(try h.store().readings(forBook: book).contains { $0.patronId == maya })
    }

    @Test func theOwnerCannotBeRemoved() async throws {
        let h = try await Harness.demo()
        let owner = try #require(h.model.patrons.first).id
        await h.model.removePatron(id: owner)
        #expect(h.model.patrons.count == 1)
        #expect(h.model.alert != nil)
    }

    @Test(arguments: ["everything", "lists"]) func theWarningSpeaksOfDevices(_ offer: String) async throws {
        let h = try await Harness.demo()
        await h.model.addPatron(named: "Maya")
        let maya = try #require(h.model.patrons.last).id
        if offer == "lists" { try h.store().setOffer(.lists(collections: [], shelves: []), forPatron: maya) }
        await h.model.reloadAll()
        let patron = try #require(h.model.patrons.first { $0.id == maya })
        let warning = h.model.removalWarning(for: patron)
        #expect(warning.contains("\n\nA device of theirs is offered no books until you give it to someone else."))
        #expect(warning.contains("Maya leaves Statistics."))
    }

    @Test func anotherLibraryHasItsOwnPeople() async throws {
        let h = try await Harness.demo()
        await h.model.addPatron(named: "Maya")
        #expect(h.model.patrons.count == 2)
        await h.model.chooseLibrary(try makeTempDir())
        #expect(h.model.isLibraryOpen)
        #expect(h.model.patrons.count == 1)
        #expect(h.model.patronNames.count == 1)
    }
}
