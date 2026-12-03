import CTagBridge
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// HE1–HE8: where a book is held other than as files, how, and until when.
@Suite struct HeldElsewhereTests {
    typealias F = LibraryFixture

    private func imported(_ f: F, _ title: String = "Dune") throws -> Int64 {
        let tags = F.meta(title, "Frank Herbert")
        let file = try f.makeEPUB("\(title).epub")
        return try f.importedId(try f.service.importItems([ImportItem(candidate: f.candidate([file], tags))]).outcomes[0])
    }

    private let day: TimeInterval = 86_400

    @Test func HE1_aBookIsHeldInAPlaceWithHowAndUntilWhenAndItIsKept() throws {
        let f = try F()
        let id = try imported(f)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let loan = ExternalCopy(kind: .libby, form: .audio, holding: .borrowed, since: now, until: now.addingTimeInterval(12 * day))
        try f.service.hold(loan, for: [id, 9_999], now: now)
        try f.service.hold(ExternalCopy(kind: .kobo, form: .ebook, holding: .purchased), for: [id], now: now)

        let book = try #require(try LibraryStore(libraryRoot: f.store.libraryRoot).book(id: id))
        #expect(book.externalCopies.map(\.kind) == [.libby, .kobo])
        let kept = book.externalCopies[0]
        #expect(kept.holding == .borrowed && kept.since == now && kept.until == now.addingTimeInterval(12 * day) && kept.asOf == now)
        #expect(book.isOwned(on: .kobo) && !book.isOwned(on: .audible))
    }

    @Test func HE2_whatALineSaysOfHowItIsHeld() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func status(_ holding: Holding?, until: Date? = nil) -> String {
            ExternalCopy(kind: .libby, form: .audio, holding: holding, until: until).status(now: now, calendar: utc)
        }
        #expect(status(nil) == "Owned")
        #expect(status(.purchased) == "Purchased" && status(.included) == "Included" && status(.saved) == "Saved")
        #expect(status(.borrowed) == "Borrowed")
        #expect(status(.borrowed, until: now.addingTimeInterval(12 * day)) == "Borrowed, 12 days left")
        #expect(status(.borrowed, until: now.addingTimeInterval(day)) == "Borrowed, 1 day left")
        #expect(status(.borrowed, until: now.addingTimeInterval(60)) == "Borrowed, ends today")
        #expect(status(.borrowed, until: now.addingTimeInterval(-3 * day)).hasPrefix("Borrowed, ended "))
        #expect(ExternalCopy(kind: .libby, form: .audio, holding: .borrowed, until: now.addingTimeInterval(-1)).hasEnded(by: now))
        #expect(!ExternalCopy(kind: .kobo, form: .ebook, holding: .purchased, until: now.addingTimeInterval(-1)).hasEnded(by: now))
    }

    @Test func HE3_aPlaceTheOwnerNamesIsAPlaceOfItsOwn() throws {
        let f = try F()
        let id = try imported(f)
        #expect(throws: LibraryError.self) { try f.service.hold(ExternalCopy(kind: .other, form: .ebook, placeName: "  "), for: [id]) }
        try f.service.hold(ExternalCopy(kind: .other, form: .ebook, placeName: " Humble Bundle "), for: [id])
        try f.service.hold(ExternalCopy(kind: .other, form: .ebook, placeName: "Verso"), for: [id])
        try f.service.hold(ExternalCopy(kind: .other, form: .ebook, placeName: "humble bundle", holding: .purchased), for: [id])
        let copies = try #require(try f.store.book(id: id)).externalCopies
        #expect(copies.map(\.placeTitle) == ["humble bundle", "Verso"] && copies[0].holding == .purchased)
        // A name on a place that has its own is not kept.
        try f.service.hold(ExternalCopy(kind: .kobo, form: .ebook, placeName: "Mine"), for: [id])
        #expect(try #require(try f.store.book(id: id)).externalCopies.last?.placeName == nil)
    }

    @Test func HE4_sayingItAgainReplacesHowItIsHeldAndKeepsTheItemItHad() throws {
        let f = try F()
        let id = try imported(f)
        try f.service.hold(ExternalCopy(kind: .audible, form: .audio, store: "uk", itemId: "B000000001"), for: [id])
        try f.service.hold(ExternalCopy(kind: .audible, form: .audio, holding: .included), for: [id])
        let copy = try #require(try f.store.book(id: id)?.externalCopies.first)
        #expect(copy.itemId == "B000000001" && copy.store == "uk" && copy.holding == .included)
        #expect(try f.store.book(id: id)?.externalCopies.count == 1)
    }

    @Test func HE5_aLoanCannotEndBeforeItBeganAndAnExtraIsNotAForm() throws {
        let f = try F()
        let id = try imported(f)
        let now = Date()
        #expect(throws: LibraryError.self) {
            try f.service.hold(ExternalCopy(kind: .libby, form: .audio, holding: .borrowed, since: now, until: now.addingTimeInterval(-day)), for: [id])
        }
        #expect(throws: LibraryError.self) { try f.service.hold(ExternalCopy(kind: .kobo, form: .extra), for: [id]) }
        #expect(try f.store.book(id: id)?.externalCopies.isEmpty == true)
    }

    @Test func HE6_releasingTakesThePlaceAwayButNeverTheLastOfABookWithNoFiles() throws {
        let f = try F()
        let id = try imported(f)
        let kobo = ExternalCopy(kind: .kobo, form: .ebook)
        try f.service.hold(kobo, for: [id])
        try f.service.release(copyWithIdentity: kobo.identity, ofBook: id)
        try f.service.release(copyWithIdentity: kobo.identity, ofBook: id)  // not there: nothing happens
        #expect(try f.store.book(id: id)?.externalCopies.isEmpty == true)

        guard case .added(let held) = try f.service.addExternalBook(
            metadata: BookMetadata(title: "Held", authors: ["An Author"]), cover: nil, copy: kobo)
        else {
            Issue.record("the book was not added")
            return
        }
        #expect(throws: LibraryError.wouldLeaveNothing) { try f.service.release(copyWithIdentity: kobo.identity, ofBook: held) }
        #expect(try f.store.book(id: held)?.externalCopies.count == 1)
    }

    @Test func HE7_theHistorySaysWhereAndHowAndWhenThePlaceSaysWhen() throws {
        let f = try F()
        let id = try imported(f)
        let bought = Date(timeIntervalSince1970: 1_600_000_000)
        try f.service.hold(ExternalCopy(kind: .libroFm, form: .audio, holding: .purchased, since: bought), for: [id])
        let now = Date()
        try f.service.hold(ExternalCopy(kind: .libby, form: .ebook, holding: .borrowed, until: now.addingTimeInterval(5 * day)), for: [id])
        // Bought after being borrowed: a new line. Said again the same: none.
        try f.service.hold(ExternalCopy(kind: .libby, form: .ebook, holding: .purchased), for: [id])
        try f.service.hold(ExternalCopy(kind: .libby, form: .ebook, holding: .purchased), for: [id])
        try f.service.release(copyWithIdentity: ExternalCopy(kind: .libby, form: .ebook).identity, ofBook: id)

        let lines = try f.store.events(forBook: id).filter { $0.kind == .held || $0.kind == .noLongerHeld }
        #expect(lines.map(\.kind) == [.held, .held, .held, .noLongerHeld])
        #expect(lines[0].at == bought && lines[0].basis == .source)
        #expect(lines[0].detail == ["place": "libroFm", "form": "audio", "holding": "purchased"])
        #expect(lines[1].detail["holding"] == "borrowed" && lines[1].detail["until"] != nil && lines[1].basis == .seen)
        #expect(lines[2].detail["holding"] == "purchased")
    }

    @Test func HE8_anOlderCopyReadsAsItDidAndOneFromANewerVersionIsKeptUnread() throws {
        let old = #"[{"kind":"audible","form":"audio","store":"us","itemId":"B01"}]"#
        let copies = try JSONDecoder().decode(StoredCopies.self, from: Data(old.utf8))
        #expect(copies.known == [ExternalCopy(kind: .audible, form: .audio, store: "us", itemId: "B01")] && copies.unread.isEmpty)
        #expect(copies.known[0].status() == "Owned")

        // A place this version does not know stays in the list, unread; a way of holding
        // it does not know reads as not said.
        let newer = #"[{"kind":"storygraph","form":"ebook"},{"kind":"kobo","form":"ebook","holding":"rented","until":1800000000}]"#
        let read = try JSONDecoder().decode(StoredCopies.self, from: Data(newer.utf8))
        #expect(read.known.count == 1 && read.unread.count == 1)
        #expect(read.known[0].holding == nil && read.known[0].until == Date(timeIntervalSince1970: 1_800_000_000))
        let back = try JSONDecoder().decode(StoredCopies.self, from: try JSONEncoder().encode(read))
        #expect(back == read)
    }

    // HE9: audio that says in its comment which shop it was bought from is a book held
    // there, bought; and the shop's mark is not taken for the book's description.
    @Test func HE9_audioThatSaysItWasBoughtFromLibroFmIsHeldThereAndTheMarkIsNoDescription() throws {
        #expect(AudioTagIO.shopMark(inComment: "Ann Author Purchased from Libro.fm.") == .libroFm)
        #expect(AudioTagIO.shopMark(inComment: "purchased from LIBRO.FM") == .libroFm)
        #expect(AudioTagIO.shopMark(inComment: "A novel of the sea.") == nil && AudioTagIO.shopMark(inComment: nil) == nil)

        let f = try F()
        let tags = F.meta("Bought", "Ann Author")
        func marked(_ url: URL, _ key: String) throws -> URL {
            let changes = CTBChanges()
            changes.setItems = [key: ["Ann Author Purchased from Libro.fm."]]
            if url.pathExtension == "mp3" {
                try CTBTagFile.writeMP3(atPath: url.path, changes: changes)
            } else {
                try CTBTagFile.writeMP4(atPath: url.path, changes: changes)
            }
            return url
        }
        let m4b = try marked(try f.makeM4B("bought.m4b", tags: tags), "©cmt")
        #expect(try AudioTagIO.read(m4b).metadata.summary == nil && AudioTagIO.shopMark(of: m4b) == .libroFm)
        let mp3 = try marked(try f.makeMP3("bought.mp3", tags: F.meta("Other", "Ann Author")), "COMM")
        #expect(try AudioTagIO.read(mp3).metadata.summary == nil && AudioTagIO.shopMark(of: mp3) == .libroFm)

        let id = try f.importNew([m4b], tags)
        let book = try #require(try f.store.book(id: id))
        #expect(book.externalCopies == [ExternalCopy(kind: .libroFm, form: .audio, holding: .purchased)])
        #expect(book.summary == nil)
        #expect(try f.store.events(forBook: id).map(\.kind) == [.added, .held])
        // The file still says where it came from.
        let filed = try #require(try f.store.files(bookId: id).first)
        #expect(AudioTagIO.shopMark(of: f.store.url(for: filed)) == .libroFm)

        // An ordinary book is held nowhere else.
        let plain = try f.importNew([try f.makeM4B("plain.m4b", tags: F.meta("Plain", "Ann Author"))], F.meta("Plain", "Ann Author"))
        #expect(try f.store.book(id: plain)?.externalCopies.isEmpty == true)
    }
}
