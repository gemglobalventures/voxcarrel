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

    /// Adding says whether it was done, so Settings keeps what was typed when it was not.
    @Test func aNameAlreadyTakenIsRefusedAndSaid() async throws {
        let h = try await Harness.demo()
        #expect(await h.model.addPatron(named: "Maya"))
        #expect(h.model.alert == nil)
        #expect(await !h.model.addPatron(named: "maya"))
        #expect(h.model.patrons.count == 2)
        #expect(h.model.alert != nil)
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

    /// Typing a removed person's name again offers them back, readings and all.
    @Test func aRemovedPersonIsFoundAndBroughtBack() async throws {
        let h = try await Harness.demo()
        await h.model.addPatron(named: "Maya")
        let maya = try #require(h.model.patrons.last).id
        await h.model.removePatron(id: maya)
        #expect(await h.model.removedPatron(named: " maya ")?.id == maya)
        #expect(await h.model.removedPatron(named: "Zed") == nil)
        await h.model.restorePatron(id: maya)
        #expect(h.model.patrons.map(\.id).contains(maya))
        #expect(await h.model.removedPatron(named: "Maya") == nil)
    }

    /// Devices belong to Pro, so the free app's warnings say nothing of them.
    @Test func theWarningsNameDevicesOnlyWhereThereAreAny() {
        #expect(!PatronsText.removalWarning("Maya", devices: false).contains("device"))
        #expect(PatronsText.removalWarning("Maya", devices: true).contains(PatronsText.devicesNote))
        #expect(!PatronsText.restoreMessage("Maya", devices: false).contains("device"))
        #expect(PatronsText.restoreMessage("Maya", devices: true).contains("device"))
        #expect(!AppExtensions().peopleHaveDevices)
    }

    @Test func theOwnerCannotBeRemoved() async throws {
        let h = try await Harness.demo()
        let owner = try #require(h.model.patrons.first).id
        await h.model.removePatron(id: owner)
        #expect(h.model.patrons.count == 1)
        #expect(h.model.alert != nil)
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
