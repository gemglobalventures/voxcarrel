import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Comics in the app: the review, the list of their own, and the counts.
@MainActor
@Suite struct ComicsAppTests {
    /// A comic's archive with two pages in it, and its details when given: a zip made
    /// with the Mac's own tool.
    static func comic(in folder: URL, _ name: String, info: String? = nil) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pages = try makeTempDir()
        var names = ["001.png", "002.png", "name.txt"]
        try MediaFixtures.makeImage(.png).write(to: pages.appendingPathComponent("001.png"))
        try MediaFixtures.makeImage(.png).write(to: pages.appendingPathComponent("002.png"))
        try Data(name.utf8).write(to: pages.appendingPathComponent("name.txt"))
        if let info {
            try Data(info.utf8).write(to: pages.appendingPathComponent("ComicInfo.xml"))
            names.append("ComicInfo.xml")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.currentDirectoryURL = pages
        process.arguments = ["--format", "zip", "-cf", url.path, "--"] + names
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return url
    }

    // CA1
    @Test func comicsComeInAsBooksOfTheirOwnAndHaveAListOfTheirOwn() async throws {
        let h = try await Harness.empty()
        #expect(!h.model.showsComics && h.model.comicCount == 0)

        let folder = try makeTempDir().appendingPathComponent("Saga (2012)")
        _ = try Self.comic(in: folder, "003.cbz")
        _ = try Self.comic(in: folder, "004.cbz")
        _ = try Self.comic(in: folder, "Tagged.cbz", info: """
            <ComicInfo><Series>Saga</Series><Number>1</Number><Volume>2012</Volume><Format>TPB</Format>
            <Title>Volume One</Title><Writer>Brian K. Vaughan</Writer></ComicInfo>
            """)
        await h.model.beginImport([folder])
        await h.model.settle()

        let review = try #require(h.model.review)
        #expect(review.entries.count == 3)
        #expect(review.entries.allSatisfy { $0.kind == .comic && $0.candidate.files.count == 1 })
        // Where each goes is its series' folder, whatever the library's layout, and none
        // is offered a book of the library to join.
        #expect(Set(review.entries.compactMap(\.destination)) == ["Comics/Saga (2012)"])
        #expect(review.entries.allSatisfy { $0.existingMatch == nil })
        // With no Metron token and no ISBN there is nothing to look a comic up by.
        #expect(review.entries.allSatisfy { !h.model.canLookUpEntry($0.id) })
        // And the sheet no longer says comics cannot be read.
        #expect(!review.tidyingLines.contains { $0.contains("comic") })

        await h.model.confirmImport()
        await h.model.settle()

        #expect(h.model.showsComics && h.model.comicCount == 3)
        #expect(h.model.sidebar.counts[.ebooks] == 0)
        #expect(h.model.sidebar.counts[.allBooks] == 3)
        #expect(h.model.title(of: .comics) == "Comics")

        h.model.sidebarSelection = .comics
        await h.model.settle()
        #expect(h.model.rows.map(\.book.title).sorted() == ["Saga #3", "Saga #4", "Volume One"])
        #expect(Set(h.model.rows.map(\.book.series)) == ["Saga (2012)"])
        h.model.sidebarSelection = .ebooks
        await h.model.settle()
        #expect(h.model.rows.isEmpty)

        let files = try h.store().allFiles().map(\.path).sorted()
        #expect(files == [
            "Comics/Saga (2012)/Saga (2012) #003.cbz",
            "Comics/Saga (2012)/Saga (2012) #004.cbz",
            "Comics/Saga (2012)/Saga (2012) v01.cbz",
        ])
    }

    // CA2
    @Test func aComicCanOnlyBeRead() {
        for format in [FileFormat.cbz, .cbr, .cb7] {
            #expect(FileRow.allowedRoles(for: format) == [.ebook])
        }
        #expect(FileRow.allowedRoles(for: .epub) == [.ebook, .extra])
    }
}
