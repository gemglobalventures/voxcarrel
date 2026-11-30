import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Metron in the app: the owner's token, and what is asked of it.
@MainActor
@Suite struct MetronAppTests {
    // MA1
    @Test func aSavedTokenPutsMetronAmongTheSourcesAndRemovingItTakesItOut() throws {
        let h = try Harness(root: try makeTempDir())
        #expect(!h.model.hasMetronToken && !h.model.canSaveMetronToken)
        #expect(!h.model.lookupConfiguration.sources.contains(.metron))
        #expect(h.model.lookupConfiguration.metronToken == nil)

        h.model.metronTokenDraft = "  has a space  "
        #expect(!h.model.canSaveMetronToken)
        h.model.metronTokenDraft = " abc123 "
        #expect(h.model.canSaveMetronToken)
        h.model.saveMetronToken()
        #expect(h.model.hasMetronToken && h.model.metronTokenDraft.isEmpty)
        #expect(h.metronTokens.load() == "abc123")
        #expect(h.model.lookupConfiguration.sources.contains(.metron))
        #expect(h.model.lookupConfiguration.metronToken == "abc123")
        // The token is in no preference.
        #expect(!h.defaults.dictionaryRepresentation().values.contains { "\($0)".contains("abc123") })

        #expect(h.model.canRemoveMetronToken)
        h.model.removeMetronToken()
        #expect(!h.model.hasMetronToken && h.metronTokens.load() == nil)
        #expect(!h.model.lookupConfiguration.sources.contains(.metron))
        #expect(h.model.lookupConfiguration.metronToken == nil)
    }

    // MA2
    @Test func theSettingsSayWhatMetronIsSentOnlyWhileItsTokenIsSaved() throws {
        let h = try Harness(root: try makeTempDir())
        #expect(!h.model.lookupSourceRows.contains { $0.source == .metron })
        #expect(!h.model.lookupPrivacyText.contains("Metron"))
        h.model.metronTokenDraft = "abc123"
        h.model.saveMetronToken()
        #expect(!h.model.lookupSourceRows.contains { $0.source == .metron })
        #expect(h.model.lookupPrivacyText.hasSuffix(
            "For a comic, Look Up sends its series, its number and the year its run began to Metron, with your Metron token to Metron, and downloads cover images from Metron."))
        // The Grand Comics Database has a switch of its own, off until it is turned on.
        #expect(h.model.lookupSourceRows.first { $0.source == .gcd }?.isOn == false)
        h.model.setLookupSource(.gcd, on: true)
        #expect(h.model.lookupPrivacyText.contains("to Metron and the Grand Comics Database, with your Metron token to Metron"))
        h.model.removeMetronToken()
        #expect(h.model.lookupPrivacyText.hasSuffix(
            "For a comic, Look Up sends its series, its number and the year its run began to the Grand Comics Database."))
        #expect(h.model.canLookUpComic(isbn: nil))
        h.model.setLookupSource(.gcd, on: false)
        #expect(!h.model.canLookUpComic(isbn: nil))
        #expect(LookupSource.metron.detail == "Comics: issues and collected volumes, their writers and covers")
    }

    // MA3
    @Test func aComicIsAskedOfMetronAndOfTheBookSourcesOnlyByAnISBN() throws {
        let h = try Harness(root: try makeTempDir())
        var comic = BookMetadata(title: "The Will")
        comic.series = "Saga (2012)"
        comic.seriesNumber = "3"

        // With no token and no ISBN there is nothing to look a comic up by.
        #expect(!h.model.canLookUpComic(isbn: nil))
        #expect(h.model.canLookUpComic(isbn: "9781607066019"))
        h.model.metronTokenDraft = "abc123"
        h.model.saveMetronToken()
        #expect(h.model.canLookUpComic(isbn: nil))

        let session = LookupSession(target: .book(1), current: comic, hasCover: false, hasAudio: false, isComic: true)
        #expect(session.query.comic == ComicQuery(series: "Saga", number: "3", yearBegan: 2012))
        #expect(session.asks(.metron) && !session.asks(.openLibrary) && !session.asks(.audible))
        comic.isbn = "9781607066019"
        let volume = LookupSession(target: .book(1), current: comic, hasCover: false, hasAudio: false, isComic: true)
        #expect(volume.asks(.metron) && volume.asks(.openLibrary))

        // A comic's boxes are its series and number; typing another series lets go of the run.
        var typed = session.query
        #expect(session.searchesAsComic && typed.comicSeriesText == "Saga" && typed.comicNumberText == "3")
        typed.comicNumberText = " "
        #expect(typed.comic == ComicQuery(series: "Saga", yearBegan: 2012))
        typed.comicSeriesText = "Saga"
        #expect(typed.comic?.yearBegan == 2012)
        typed.comicSeriesText = "Paper Girls"
        typed.comicNumberText = "7"
        #expect(typed.comic == ComicQuery(series: "Paper Girls", number: "7"))
        #expect(typed != session.query)

        // A book is asked of no source for comics.
        let book = LookupSession(target: .book(1), current: BookMetadata(title: "Dune"), hasCover: false, hasAudio: false)
        #expect(book.query.comic == nil && !book.asks(.metron) && book.asks(.openLibrary) && !book.searchesAsComic)
    }
}
