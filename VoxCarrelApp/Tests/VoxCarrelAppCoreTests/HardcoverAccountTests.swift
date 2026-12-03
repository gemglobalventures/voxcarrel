import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// The owner's return from Hardcover's page, as a test has it happen.
final class FakeHardcoverReturn: HardcoverReturning, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<URL?, Never>?
    private var stoppedCount = 0
    private var startedCount = 0
    /// True from a stop until the next start: a stop that comes before anyone waits is not lost.
    private var isStopped = false
    var cannotListen = false
    /// Given the port, the address the owner comes back to; nil has them never come back until stopped.
    var comesBack: (@Sendable (Int) -> URL?)?

    var started: Int { lock.withLock { startedCount } }
    var stopped: Int { lock.withLock { stoppedCount } }

    func start() async throws -> Int {
        if cannotListen { throw HardcoverError.notReachable }
        lock.withLock {
            startedCount += 1
            isStopped = false
        }
        return 51_000
    }

    func returned() async -> URL? {
        if let url = comesBack?(51_000) { return url }
        return await withCheckedContinuation { continuation in
            // Stopped already, as the real listener remembers: nobody is coming.
            let already = lock.withLock { () -> Bool in
                if isStopped { return true }
                waiting = continuation
                return false
            }
            if already { continuation.resume(returning: nil) }
        }
    }

    func stop() {
        let held = lock.withLock { () -> CheckedContinuation<URL?, Never>? in
            stoppedCount += 1
            isStopped = true
            defer { waiting = nil }
            return waiting
        }
        held?.resume(returning: nil)
    }
}

/// HC10–HC15: connecting a Hardcover account in the app.
@MainActor
@Suite struct HardcoverAccountTests {
    struct Setup {
        var h: Harness
        var keys: InMemoryHardcoverKeyStore
        var back: FakeHardcoverReturn
    }

    /// A model with an app ID, keys that are only remembered, and a return that sends back the state it was sent.
    private func setup(appId: String? = "client-of-a-test") async throws -> Setup {
        let h = try await Harness.empty()
        let keys = InMemoryHardcoverKeyStore()
        let back = FakeHardcoverReturn()
        h.model.hardcoverBuiltInClientId = appId
        h.model.useHardcoverKeys(keys)
        h.model.hardcoverReturn = back
        let opener = h.opener
        back.comesBack = { port in
            // The page that was opened carries the state; the answer brings it back with a code.
            guard let page = opener.openedWeb.last, let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems,
                  let state = items.first(where: { $0.name == "state" })?.value
            else { return nil }
            return URL(string: "http://127.0.0.1:\(port)/hardcover/callback?code=C0DE&state=\(state)&iss=https%3A%2F%2Fapi.hardcover.app")
        }
        h.audible.answer("/oauth2/token", with: ["access_token": "hc_at_one", "refresh_token": "hc_rt_one", "expires_in": 604_800])
        h.audible.answer(bodyContaining: "query Me", with: ["data": ["me": [["id": 77, "username": "ann"]]]])
        h.audible.answer(bodyContaining: "query Library", with: ["data": ["user_books": []]])
        h.audible.answer("/oauth2/revoke", with: [:])
        return Setup(h: h, keys: keys, back: back)
    }

    @Test func HC10_connectingSignsInOnHardcoversPageAndKeepsTheKeys() async throws {
        let s = try await setup()
        let model = s.h.model
        #expect(!model.isHardcoverConnected && model.hardcoverSummary == nil && model.canConnectHardcover && !model.hardcoverNeedsAppId)
        await model.connectHardcover()
        #expect(model.isHardcoverConnected && model.hardcoverSummary == "Connected as ann" && model.hardcoverProblem == nil)
        #expect(!model.hardcoverIsConnecting && !model.canConnectHardcover)
        // Hardcover's own page was opened in the browser, with this app's ID and a return to this Mac.
        let page = try #require(s.h.opener.openedWeb.last)
        #expect(page.host == "hardcover.app" && page.absoluteString.contains("client_id=client-of-a-test"))
        #expect(page.absoluteString.contains("redirect_uri=http://127.0.0.1:51000/hardcover/callback"))
        // The keys are kept where keys are kept, and nowhere in the preferences.
        #expect(s.keys.load()?.accessToken == "hc_at_one" && s.keys.load()?.refreshToken == "hc_rt_one")
        let saved = s.h.defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        #expect(!saved.contains { $0.contains("hc_at_") || $0.contains("hc_rt_") } && saved.contains("ann"))
        // What was asked: the keys, whose account it is, and then the library, read at once. Nothing was sent
        // to change anything: every question to the library's address is a query.
        #expect(s.h.audible.asked.map { $0.url?.path ?? "" } == ["/oauth2/token", "/v1/graphql", "/v1/graphql", "/v1/graphql"])
        #expect(s.h.audible.asked.dropFirst().allSatisfy { !String(decoding: $0.httpBody ?? Data(), as: UTF8.self).contains("mutation") })
        #expect(s.back.started == 1 && s.back.stopped >= 1)
        // Started again, the app is still connected.
        let again = s.h.relaunched()
        again.useHardcoverKeys(s.keys)
        #expect(again.isHardcoverConnected && again.hardcoverSummary == "Connected as ann")
    }

    @Test func HC11_disconnectingTellsHardcoverAndRemovesTheKeys() async throws {
        let s = try await setup()
        await s.h.model.connectHardcover()
        await s.h.model.disconnectHardcover()
        #expect(!s.h.model.isHardcoverConnected && s.h.model.hardcoverSummary == nil && s.keys.load() == nil)
        #expect(s.h.defaults.string(forKey: "hardcoverAccountName") == nil && s.h.model.canConnectHardcover)
        let last = try #require(s.h.audible.asked.last)
        #expect(last.url?.path == "/oauth2/revoke" && String(decoding: last.httpBody ?? Data(), as: UTF8.self).contains("token=hc_rt_one"))
        // With Hardcover out of reach the keys are removed all the same.
        await s.h.model.connectHardcover()
        s.h.audible.fails = true
        await s.h.model.disconnectHardcover()
        #expect(!s.h.model.isHardcoverConnected && s.keys.load() == nil)
        // Nothing to disconnect: nothing is asked.
        s.h.audible.fails = false
        let asked = s.h.audible.asked.count
        await s.h.model.disconnectHardcover()
        #expect(s.h.audible.asked.count == asked)
    }

    @Test func HC12_whyAnAccountWasNotConnectedIsSaidAndNothingIsKept() async throws {
        // The owner said no.
        var s = try await setup()
        s.back.comesBack = { port in URL(string: "http://127.0.0.1:\(port)/hardcover/callback?error=access_denied&state=x") }
        await s.h.model.connectHardcover()
        // (The state is not this sign-in's, so it is not even taken as a refusal.)
        #expect(!s.h.model.isHardcoverConnected && s.h.model.hardcoverProblem == HardcoverText.problem(HardcoverError.notThisSignIn))
        #expect(s.keys.load() == nil && s.h.audible.asked.isEmpty)

        // Another sign-in's answer.
        s = try await setup()
        s.back.comesBack = { port in URL(string: "http://127.0.0.1:\(port)/hardcover/callback?code=C0DE&state=SOMEONE-ELSES") }
        await s.h.model.connectHardcover()
        #expect(s.h.model.hardcoverProblem == HardcoverText.problem(HardcoverError.notThisSignIn) && s.h.audible.asked.isEmpty)

        // Hardcover refuses the code.
        s = try await setup()
        s.h.audible.answer("/oauth2/token", with: ["error": "invalid_client", "error_description": "unknown app"], status: 401)
        await s.h.model.connectHardcover()
        #expect(s.h.model.hardcoverProblem == "Hardcover refused the sign-in. It said: unknown app." && s.keys.load() == nil)

        // No network.
        s = try await setup()
        s.h.audible.fails = true
        await s.h.model.connectHardcover()
        #expect(s.h.model.hardcoverProblem == HardcoverText.problem(HardcoverError.notReachable) && !s.h.model.isHardcoverConnected)

        // This Mac cannot listen.
        s = try await setup()
        s.back.cannotListen = true
        await s.h.model.connectHardcover()
        #expect(s.h.model.hardcoverProblem == HardcoverText.cannotListen && s.h.opener.openedWeb.isEmpty)
        // A problem is forgotten when the next attempt begins and succeeds.
        s.back.cannotListen = false
        await s.h.model.connectHardcover()
        #expect(s.h.model.isHardcoverConnected && s.h.model.hardcoverProblem == nil)
    }

    @Test func HC13_waitingCanBeCancelledAndEndsByItself() async throws {
        let s = try await setup()
        s.back.comesBack = nil
        let connecting = Task { await s.h.model.connectHardcover() }
        for _ in 0..<200 where !s.h.model.hardcoverIsConnecting || s.h.opener.openedWeb.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(s.h.model.hardcoverIsConnecting && !s.h.model.canConnectHardcover)
        s.h.model.cancelHardcoverConnect()
        await connecting.value
        // Cancelled by the owner: nothing is said, nothing is kept, nothing was asked.
        #expect(!s.h.model.hardcoverIsConnecting && !s.h.model.isHardcoverConnected && s.h.model.hardcoverProblem == nil)
        #expect(s.h.audible.asked.isEmpty && s.h.model.canConnectHardcover)

        // Left alone, the waiting runs out and says so.
        s.h.model.hardcoverWaitsFor = 0.05
        await s.h.model.connectHardcover()
        #expect(!s.h.model.isHardcoverConnected && s.h.model.hardcoverProblem == HardcoverText.timedOut)
    }

    @Test func HC14_aBuildWithoutAnAppIdAsksItsOwnerForOne() async throws {
        let s = try await setup(appId: nil)
        let model = s.h.model
        #expect(model.hardcoverNeedsAppId && !model.canConnectHardcover && model.hardcoverEnteredAppId.isEmpty)
        await model.connectHardcover()
        #expect(s.h.opener.openedWeb.isEmpty && !model.isHardcoverConnected)
        model.hardcoverEnteredAppId = "  my-own-app \n"
        #expect(model.hardcoverEnteredAppId == "my-own-app" && model.canConnectHardcover)
        await model.connectHardcover()
        #expect(model.isHardcoverConnected && s.h.opener.openedWeb.last?.absoluteString.contains("client_id=my-own-app") == true)
        // A build with its own ID uses that, whatever was entered before.
        let official = try await setup(appId: "official")
        official.h.model.hardcoverEnteredAppId = "ignored"
        await official.h.model.connectHardcover()
        #expect(official.h.opener.openedWeb.last?.absoluteString.contains("client_id=official") == true && !official.h.model.hardcoverNeedsAppId)
        // The help says what to register, with the very line Hardcover is given.
        #expect(HardcoverText.appIdHelp.contains("http://127.0.0.1/hardcover/callback") && HardcoverText.appIdHelp.contains("read:library"))
        #expect(HardcoverClient.builtIn(in: Bundle(for: FakeHardcoverReturn.self)) == nil)
    }

    @Test func HC15_keysAboutToRunOutAreRenewedAndThoseNoLongerTakenAreForgotten() async throws {
        let s = try await setup()
        await s.h.model.connectHardcover()
        let now = Date()
        // Six days left: used as they are, and nothing is asked.
        let asked = s.h.audible.asked.count
        #expect(try await s.h.model.hardcoverSessionForUse(now: now).accessToken == "hc_at_one" && s.h.audible.asked.count == asked)
        // Less than a day left: renewed, and the new keys kept at once.
        s.h.audible.answer("/oauth2/token", with: ["access_token": "hc_at_two", "refresh_token": "hc_rt_two", "expires_in": 604_800])
        let later = now.addingTimeInterval(6.5 * 86_400)
        #expect(try await s.h.model.hardcoverSessionForUse(now: later).accessToken == "hc_at_two")
        #expect(s.keys.load()?.refreshToken == "hc_rt_two" && s.h.model.isHardcoverConnected)
        // Hardcover busy at renewal: the keys are kept for another try.
        s.h.audible.answer("/oauth2/token", with: [:], status: 503)
        await #expect(throws: HardcoverError.busy(503)) { _ = try await s.h.model.hardcoverSessionForUse(now: later.addingTimeInterval(7 * 86_400)) }
        #expect(s.h.model.isHardcoverConnected && s.keys.load() != nil)
        // Hardcover no longer takes them: forgotten, and the app says it is not connected.
        s.h.audible.answer("/oauth2/token", with: ["error": "invalid_grant"], status: 400)
        await #expect(throws: HardcoverError.signedOut) { _ = try await s.h.model.hardcoverSessionForUse(now: later.addingTimeInterval(7 * 86_400)) }
        #expect(!s.h.model.isHardcoverConnected && s.keys.load() == nil)
        await #expect(throws: HardcoverError.signedOut) { _ = try await s.h.model.hardcoverSessionForUse() }
    }

    private func entry(_ id: Int, title: String, author: String, status: Int, extra: [String: Any] = [:]) -> [String: Any] {
        var item: [String: Any] = [
            "id": id, "book_id": id + 1_000, "status_id": status, "rating": NSNull(), "privacy_setting_id": 3,
            "updated_at": "2026-11-28T11:43:37+00:00", "book": ["title": title, "cached_contributors": [["author": ["name": author]]]],
            "edition": NSNull(), "user_book_reads": [],
        ]
        for (key, value) in extra { item[key] = value }
        return item
    }

    @Test func HC17_theLibraryIsReadMatchedAndShownOnItsBooks() async throws {
        let h = try await Harness.demo()
        let keys = InMemoryHardcoverKeyStore()
        // Keys with no end said, so that none of this depends on the day the test is run.
        try keys.save(HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: nil))
        h.model.hardcoverBuiltInClientId = "client-of-a-test"
        h.model.useHardcoverKeys(keys)
        #expect(h.model.isHardcoverConnected && h.model.hardcoverReadLines == [HardcoverText.notReadYet] && h.model.canReadHardcover)
        let salt = try #require(h.model.rows.first { $0.book.title == "Salt Road" })
        let rivers = try #require(h.model.rows.first { $0.book.title == "Quiet Rivers" })
        let paper: [String: Any] = ["id": 8, "isbn_13": NSNull(), "isbn_10": NSNull(), "asin": NSNull(), "pages": 400, "audio_seconds": NSNull(), "reading_format_id": 1]
        let audio: [String: Any] = ["id": 9, "isbn_13": NSNull(), "isbn_10": NSNull(), "asin": NSNull(), "pages": NSNull(), "audio_seconds": 36_000, "reading_format_id": 2]
        h.audible.answer(bodyContaining: "query Me", with: ["data": ["me": [["id": 77, "username": "ann"]]]])
        h.audible.answer(bodyContaining: "query Library", with: ["data": ["user_books": [
            entry(1, title: "Salt Road", author: salt.book.authors.first ?? "", status: 2, extra: [
                "rating": 4.5, "edition": paper,
                "user_book_reads": [["id": 501, "progress_pages": 100, "progress_seconds": NSNull(), "started_at": NSNull(), "edition": paper]],
            ]),
            entry(2, title: "Quiet Rivers", author: rivers.book.authors.first ?? "", status: 2, extra: [
                "user_book_reads": [["id": 502, "progress_pages": NSNull(), "progress_seconds": 9_000, "started_at": NSNull(), "edition": audio]],
            ]),
            // The same title by someone else, and a book this library does not have: neither is matched.
            entry(3, title: "Salt Road", author: "Someone Else", status: 3),
            entry(4, title: "A Book Not Here", author: "Nobody Known", status: 1),
        ]]])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let kept = try makeTempDir().appendingPathComponent("Hardcover", isDirectory: true)
        h.model.hardcoverReadFolder = kept
        await h.model.readHardcover(now: now)
        #expect(h.model.hardcoverProblem == nil && !h.model.hardcoverIsReading)
        #expect(Set(h.model.hardcoverByBook.keys) == [salt.id, rivers.id])
        let lines = h.model.hardcoverReadLines
        // The reading is kept on this Mac: started again, the app shows it as it was, and asks Hardcover nothing.
        func startedAgain() async throws -> AppModel {
            let again = h.relaunched()
            let keys = InMemoryHardcoverKeyStore()
            try keys.save(HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: nil))
            again.hardcoverBuiltInClientId = "client-of-a-test"
            again.useHardcoverKeys(keys)
            again.hardcoverReadFolder = kept
            await again.start()
            return again
        }
        let askedBefore = h.audible.asked.count
        let again = try await startedAgain()
        #expect(again.hardcoverByBook == h.model.hardcoverByBook && again.hardcoverReadLines == lines)
        #expect(h.audible.asked.count == askedBefore)
        // It is the owner's alone, and names no folder in its own name.
        let files = try FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: nil)
        let mode = try FileManager.default.attributesOfItem(atPath: try #require(files.first).path)[.posixPermissions] as? Int
        #expect(files.count == 1 && mode == 0o600)
        // Without an account connected, what was kept is not shown.
        let unconnected = h.relaunched()
        unconnected.hardcoverReadFolder = kept
        await unconnected.start()
        #expect(unconnected.hardcoverByBook.isEmpty && unconnected.hardcoverReadLines.isEmpty)
        #expect(lines.first == "4 books in your Hardcover library; 2 are matched to books here." && lines.count == 2)
        #expect(lines.last?.hasPrefix("Read ") == true && lines.last?.hasSuffix("Nothing is changed on Hardcover.") == true)
        // On the book itself: its status, the rating and how far.
        _ = try await h.select("Salt Road")
        #expect(h.model.inspectorHardcoverText == "On Hardcover: Currently Reading · rated 4.5 · page 100 of 400 (25%)")
        _ = try await h.select("Quiet Rivers")
        #expect(h.model.inspectorHardcoverText == "On Hardcover: Currently Reading · 2:30:00 of 10:00:00 (25%)")
        // A book Hardcover does not have says nothing of Hardcover; nor do two books at once.
        let other = try #require(h.model.rows.first { $0.id != salt.id && $0.id != rivers.id })
        h.model.click(other.id, modifiers: [])
        await h.model.settle()
        #expect(h.model.inspectorHardcoverText == nil)
        try await h.select(["Salt Road", "Quiet Rivers"])
        #expect(h.model.inspectorHardcoverText == nil)
        // What is listed in the window just now makes no difference: with the list narrowed to one
        // other book, both are still matched.
        h.model.searchText = other.book.title
        await h.model.settle()
        await h.model.readHardcover(now: now)
        #expect(Set(h.model.hardcoverByBook.keys) == [salt.id, rivers.id])
        h.model.searchText = ""
        await h.model.settle()
        // A book whose entry there the catalogue knows is that entry, though nothing else ties them.
        try h.store().saveHardcoverTie(HardcoverTie(bookId: other.id, tracked: true, hardcoverBookId: 1_004, userBookId: 4))
        await h.model.readHardcover(now: now)
        #expect(h.model.hardcoverByBook[other.id]?.title == "A Book Not Here" && h.model.hardcoverByBook.count == 3)
        try h.store().setHardcoverTracked(false, bookIds: [other.id])
        try h.store().forgetHardcoverEntries()
        await h.model.readHardcover(now: now)
        #expect(Set(h.model.hardcoverByBook.keys) == [salt.id, rivers.id])
        let askedSoFar = h.audible.asked.count
        // Only questions were asked, each a query, and nothing of this library was sent but the account's number.
        let bodies = h.audible.asked.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        #expect(bodies.count == askedSoFar && bodies.count >= 2 && bodies.allSatisfy { !$0.contains("mutation") && !$0.contains("Salt Road") })

        // Hardcover out of reach on a later reading: said, and what was read before is kept.
        h.audible.fails = true
        await h.model.readHardcover()
        #expect(h.model.hardcoverProblem == HardcoverText.problem(HardcoverError.notReachable) && h.model.hardcoverByBook.count == 2)
        // Disconnected, nothing of the account is kept or shown.
        h.audible.fails = false
        await h.model.disconnectHardcover()
        #expect(h.model.hardcoverByBook.isEmpty && h.model.hardcoverReadLines.isEmpty && !h.model.canReadHardcover)
        // Nor is anything of it left on this Mac: started again and connected, there is nothing to show.
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        let after = try await startedAgain()
        #expect(after.hardcoverByBook.isEmpty && after.hardcoverReadLines == [HardcoverText.notReadYet])
        _ = try await h.select("Salt Road")
        #expect(h.model.inspectorHardcoverText == nil)
        // Not connected, a reading asks nothing.
        let asked = h.audible.asked.count
        await h.model.readHardcover()
        #expect(h.audible.asked.count == asked)
    }

    @Test func HC18_whatHardcoverHasOfABookIsSaidInOneLine() {
        func book(status: HardcoverStatus?, rating: Double? = nil, read: HardcoverRead? = nil) -> HardcoverOwnedBook {
            HardcoverOwnedBook(id: 1, bookId: 2, title: "T", status: status, rating: rating, privacy: 3, edition: nil, read: read, updated: nil)
        }
        let paper = HardcoverEdition(id: 1, pages: 320, formatId: 1)
        #expect(HardcoverText.line(for: book(status: .wantToRead)) == "On Hardcover: Want to Read")
        #expect(HardcoverText.line(for: book(status: .read, rating: 4)) == "On Hardcover: Read · rated 4")
        #expect(HardcoverText.line(for: book(status: .didNotFinish, rating: 2.5)) == "On Hardcover: Did Not Finish · rated 2.5")
        #expect(HardcoverText.line(for: book(status: nil)) == "On Hardcover")
        #expect(HardcoverText.line(for: book(status: .paused, read: HardcoverRead(id: 1, pages: 80, edition: paper)))
            == "On Hardcover: Paused · page 80 of 320 (25%)")
        // An edition that does not say how long it is: the page alone.
        #expect(HardcoverText.line(for: book(status: .reading, read: HardcoverRead(id: 1, pages: 80, edition: HardcoverEdition(id: 2))))
            == "On Hardcover: Currently Reading · page 80")
        // A read not begun says nothing of how far.
        #expect(HardcoverText.line(for: book(status: .reading, read: HardcoverRead(id: 1, pages: 0, edition: paper))) == "On Hardcover: Currently Reading")
        #expect(HardcoverText.read(books: 1, matched: 1, at: Date()).first == "1 book in your Hardcover library; 1 is matched to a book here.")
        #expect(HardcoverStatus.allCases.map(HardcoverText.status).count == 6)
    }

    /// A started model on the test library, connected to Hardcover, whose library there is empty until a test says otherwise.
    private func connected() async throws -> Harness {
        let h = try await Harness.demo()
        let keys = InMemoryHardcoverKeyStore()
        try keys.save(HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: nil))
        h.model.hardcoverBuiltInClientId = "client-of-a-test"
        h.model.useHardcoverKeys(keys)
        h.audible.answer(bodyContaining: "query Me", with: ["data": ["me": [["id": 77, "username": "ann"]]]])
        h.audible.answer(bodyContaining: "query Library", with: ["data": ["user_books": []]])
        h.audible.answer(bodyContaining: "query Edition", with: ["data": ["editions": []]])
        return h
    }

    /// Changes a book of the test library as the catalogue has it.
    private func change(_ h: Harness, _ title: String, _ body: (inout Book) -> Void) async throws -> Int64 {
        let store = try h.store()
        var book = try #require(try store.books().first { $0.title == title })
        body(&book)
        try store.update(book)
        return try #require(book.id)
    }

    /// The sheet, opened and waited for until it has worked out what would change.
    private func review(_ h: Harness) async throws -> HardcoverSyncSession {
        await h.model.settle()
        h.model.beginHardcoverSync()
        let session = try #require(h.model.hardcoverSync)
        for _ in 0..<400 where session.phase == .reading { try? await Task.sleep(nanoseconds: 5_000_000) }
        return session
    }

    private func bodies(_ h: Harness, containing words: String) -> [[String: Any]] {
        h.audible.asked.compactMap { request -> [String: Any]? in
            guard let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any],
                  (body["query"] as? String)?.contains(words) == true
            else { return nil }
            return body["variables"] as? [String: Any]
        }
    }

    @Test func HC23_aBookIsTickedInTheCatalogueAndNothingIsSent() async throws {
        let h = try await connected()
        let salt = try h.id("Salt Road")
        #expect(h.model.canTrackOnHardcover([salt]) && !h.model.isTrackedOnHardcover([salt]) && !h.model.canTrackOnHardcover([]))
        let asked = h.audible.asked.count
        await h.model.setTrackedOnHardcover(true, for: [salt])
        #expect(h.model.isTrackedOnHardcover([salt]) && h.audible.asked.count == asked)
        #expect(try h.store().hardcoverTies()[salt]?.tracked == true)
        await h.model.setTrackedOnHardcover(false, for: [salt])
        let unticked = try h.store().hardcoverTies()[salt]?.tracked
        #expect(!h.model.isTrackedOnHardcover([salt]) && unticked == false && h.model.alert == nil)
        // It is the library's own: ticked again, it is there when the app is started again.
        await h.model.setTrackedOnHardcover(true, for: [salt])
        let again = h.relaunched()
        let keys = InMemoryHardcoverKeyStore()
        try keys.save(HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: nil))
        again.hardcoverBuiltInClientId = "client-of-a-test"
        again.useHardcoverKeys(keys)
        let before = h.audible.asked.count
        await again.start()
        #expect(again.isTrackedOnHardcover([salt]))
        // Starting asks Hardcover nothing, connected or not: it is read when the owner asks.
        for _ in 0..<50 { await Task.yield() }
        await again.settle()
        #expect(again.isHardcoverConnected && h.audible.asked.count == before && again.hardcoverByBook.isEmpty)
        #expect(again.hardcoverReadLines == [HardcoverText.notReadYet])
        await again.readHardcover()
        #expect(h.audible.asked.count > before && again.hardcoverLastRead != nil)
        // Which books are kept in step is the owner's to say: only those ticked, and added privately, until they say otherwise.
        #expect(h.model.hardcoverScope == .ticked && h.model.hardcoverAddsPrivately)
        h.model.hardcoverScope = .all
        h.model.hardcoverAddsPrivately = false
        #expect(h.model.hardcoverScope == .all && !h.model.hardcoverAddsPrivately)
        #expect(HardcoverScope.allCases.map(\.title) == ["Only books I tick", "All but hidden books", "All books"])
    }

    @Test func HC24_aTickedBookIsAddedOnlyWhenTheOwnerSaysSo() async throws {
        let h = try await connected()
        // With nothing ticked there is nothing to do, and the sheet says how to tick.
        var session = try await review(h)
        #expect(session.phase == .review && session.entries.isEmpty && session.message == HardcoverSyncText.noneInScope && !session.canApply)
        session.close()
        #expect(h.model.hardcoverSync == nil)

        let salt = try await change(h, "Salt Road") { $0.isbn = "0-306-40615-2"; $0.readStatus = .finished; $0.rating = 4 }
        let rivers = try await change(h, "Quiet Rivers") { $0.isbn = nil; $0.asin = nil }
        await h.model.setTrackedOnHardcover(true, for: [salt, rivers])
        h.audible.answer(bodyContaining: "query Edition", with: ["data": ["editions": [
            ["id": 80, "book_id": 8, "title": "Salt Road", "book": ["title": "Salt Road", "cached_contributors": []]],
        ]]])
        h.audible.answer(bodyContaining: "mutation Add", with: ["data": ["insert_user_book": ["id": 4_321, "error": NSNull()]]])
        session = try await review(h)
        #expect(session.phase == .review && session.entries.map(\.title) == ["Quiet Rivers", "Salt Road"])
        // A book with no number to find it by is said, and cannot be included.
        #expect(session.entries[0].lines == [HardcoverSyncText.notFound] && !session.entries[0].canInclude && !session.entries[0].isIncluded)
        #expect(session.entries[1].lines == ["On Hardcover: add it as Read, rated 4."] && session.entries[1].isIncluded)
        #expect(session.summary == "1 book would change." && session.canApply)
        // Working it out changed nothing: no change was sent, and the catalogue knows of no entry.
        let known = try h.store().hardcoverTies()[salt]?.userBookId
        #expect(bodies(h, containing: "mutation").isEmpty && known == nil)
        // The book was looked for by its ISBN as thirteen digits; the one with no number was not looked for.
        #expect(bodies(h, containing: "query Edition").compactMap { $0["value"] as? String } == ["9780306406157"])

        // Unticked in the sheet, it is not applied.
        session.setIncluded(false, for: salt)
        #expect(!session.canApply)
        session.setIncluded(true, for: salt)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await session.apply(now: now)
        #expect(h.model.hardcoverSync == nil && h.model.alert == "1 book was put in step with Hardcover.")
        let added = try #require(bodies(h, containing: "mutation Add").first?["object"] as? [String: Any])
        #expect(added["book_id"] as? Int == 8 && added["edition_id"] as? Int == 80 && added["status_id"] as? Int == 3)
        #expect(added["rating"] as? Double == 4 && added["privacy_setting_id"] as? Int == 3)
        #expect(bodies(h, containing: "mutation").count == 1)
        // The catalogue remembers which entry it is there and how both sides stood.
        let tie = try #require(try h.store().hardcoverTies()[salt])
        #expect(tie.tracked && tie.hardcoverBookId == 8 && tie.userBookId == 4_321 && tie.editionId == 80 && tie.syncedAt == now)
        #expect(tie.before == HardcoverPlan.Before(here: .finished, hereRating: 4, there: .read, thereRating: 4))
        // The book here is as it was.
        let book = try #require(try h.store().book(id: salt))
        #expect(book.readStatus == .finished && book.rating == 4)
    }

    @Test func HC25_whatChangedOnEitherSideIsFollowedAndThenTheyAreInStep() async throws {
        let h = try await connected()
        let rivers = try await change(h, "Quiet Rivers") { $0.readStatus = .unread; $0.rating = 0 }
        await h.model.setTrackedOnHardcover(true, for: [rivers])
        let author = try #require(try h.store().book(id: rivers)?.authors.first)
        func there(status: Int, rating: Any) -> [String: Any] {
            ["data": ["user_books": [entry(55, title: "Quiet Rivers", author: author, status: status, extra: ["rating": rating])]]]
        }
        // Finished and rated on Hardcover, untouched here: here follows.
        h.audible.answer(bodyContaining: "query Library", with: there(status: 3, rating: 4.5))
        var session = try await review(h)
        #expect(session.entries.first?.lines == ["Here: Unread becomes Finished.", "Here: the rating becomes 5 stars."])
        await session.apply()
        var book = try #require(try h.store().book(id: rivers))
        #expect(book.readStatus == .finished && book.rating == 5 && bodies(h, containing: "mutation").isEmpty)
        #expect(try h.store().hardcoverTies()[rivers]?.userBookId == 55)
        // Now they are in step: nothing would change.
        session = try await review(h)
        #expect(session.entries.isEmpty && session.message == HardcoverSyncText.nothing && !session.canApply)
        session.close()

        // Begun again here: Hardcover follows, backwards, because here is the side that moved.
        await h.model.setReadStatus(.inProgress, for: [rivers])
        h.audible.answer(bodyContaining: "mutation Update", with: ["data": ["update_user_book": ["id": 55, "error": NSNull()]]])
        session = try await review(h)
        #expect(session.entries.first?.lines == ["On Hardcover: Read becomes Currently Reading."])
        await session.apply()
        let sent = try #require(bodies(h, containing: "mutation Update").first)
        #expect(sent["id"] as? Int == 55 && (sent["object"] as? [String: Int]) == ["status_id": 2])
        book = try #require(try h.store().book(id: rivers))
        #expect(book.readStatus == .inProgress)

        // Two ratings that differ with nothing to say which is newer: said, and nothing to apply.
        _ = try await change(h, "Quiet Rivers") { $0.rating = 2 }
        h.audible.answer(bodyContaining: "query Library", with: there(status: 2, rating: 4))
        session = try await review(h)
        #expect(session.entries.first?.lines == ["The rating is 2 stars here and 4 on Hardcover. Neither is changed."])
        #expect(session.entries.first?.canInclude == false && !session.canApply)
        session.close()
    }

    @Test func HC26_whatAudibleHasOfListeningIsSaidOnHardcoverAndOnlyForwards() async throws {
        let h = try await connected()
        try h.link()
        let salt = try await change(h, "Salt Road") { $0.asin = "B000TEST01"; $0.readStatus = .inProgress; $0.rating = 0 }
        await h.model.setTrackedOnHardcover(true, for: [salt])
        let author = try #require(try h.store().book(id: salt)?.authors.first)
        let audio: [String: Any] = ["id": 9, "isbn_13": NSNull(), "isbn_10": NSNull(), "asin": "B000TEST01", "pages": NSNull(), "audio_seconds": 36_000, "reading_format_id": 2]
        func library(heard: Int) -> [String: Any] {
            ["data": ["user_books": [entry(60, title: "Salt Road", author: author, status: 2, extra: [
                "edition": audio, "user_book_reads": [["id": 601, "progress_pages": NSNull(), "progress_seconds": heard, "started_at": NSNull(), "edition": audio]],
            ])]]]
        }
        h.audible.answer(bodyContaining: "query Library", with: library(heard: 3_600))
        h.audible.holds([AudibleSamples.item("B000TEST01", "Salt Road", percent: 50)])
        h.audible.answer(bodyContaining: "mutation Progress", with: ["data": ["update_user_book_read": ["id": 601, "error": NSNull()]]])
        var session = try await review(h)
        #expect(session.entries.first?.lines == ["On Hardcover: listened to 5:00:00 of 10:00:00, as Audible has it."])
        await session.apply()
        let sent = try #require(bodies(h, containing: "mutation Progress").first)
        #expect(sent["id"] as? Int == 601 && (sent["object"] as? [String: Int]) == ["progress_seconds": 18_000])
        // Hardcover further on than Audible: nothing is sent back.
        h.audible.answer(bodyContaining: "query Library", with: library(heard: 30_000))
        session = try await review(h)
        #expect(session.entries.isEmpty && session.message == HardcoverSyncText.nothing)
        session.close()
    }

    @Test func HC27_aRefusalLeavesTheBookAsItWasAndTheRestGoOn() async throws {
        let h = try await connected()
        let salt = try await change(h, "Salt Road") { $0.isbn = "9780306406157"; $0.readStatus = .finished; $0.rating = 0 }
        let rivers = try await change(h, "Quiet Rivers") { $0.readStatus = .unread; $0.rating = 0 }
        await h.model.setTrackedOnHardcover(true, for: [salt, rivers])
        let author = try #require(try h.store().book(id: rivers)?.authors.first)
        h.audible.answer(bodyContaining: "query Library", with: ["data": ["user_books": [entry(70, title: "Quiet Rivers", author: author, status: 3)]]])
        h.audible.answer(bodyContaining: "query Edition", with: ["data": ["editions": [["id": 80, "book_id": 8, "title": "Salt Road", "book": NSNull()]]]])
        h.audible.answer(bodyContaining: "mutation Add", with: ["data": ["insert_user_book": ["id": NSNull(), "error": "Book not found"]]])
        h.model.hardcoverAddsPrivately = false
        let session = try await review(h)
        #expect(session.entries.count == 2 && session.summary == "2 books would change.")
        await session.apply()
        #expect(h.model.alert == "1 book was put in step with Hardcover. 1 could not be: Salt Road (Hardcover refused the sign-in. It said: Book not found.).")
        // The one that went through is remembered; the one refused has no entry kept and is still ticked.
        #expect(try h.store().book(id: rivers)?.readStatus == .finished)
        #expect(try h.store().hardcoverTies()[rivers]?.userBookId == 70)
        let refused = try #require(try h.store().hardcoverTies()[salt])
        #expect(refused.tracked && refused.userBookId == nil && refused.before == nil)
        // Asked to add openly, no privacy was sent.
        #expect(((bodies(h, containing: "mutation Add").first?["object"] as? [String: Any])?["privacy_setting_id"]) == nil)

        // Hardcover no longer taking the sign-in: said in the sheet, and nothing is offered.
        h.audible.answer(bodyContaining: "query Me", with: ["error": "invalid_token"], status: 401)
        let failed = try await review(h)
        #expect(failed.phase == .failed && failed.message == HardcoverText.problem(HardcoverError.signedOut) && !failed.canApply)
        failed.close()
        // Not connected: the sheet is not offered at all.
        await h.model.disconnectHardcover()
        #expect(!h.model.canSyncHardcover)
        h.model.beginHardcoverSync()
        #expect(h.model.hardcoverSync == nil)
    }

    @Test func HC28_aBookWithNoNumberIsFoundByNameAndTheOwnerSaysWhichItIs() async throws {
        let h = try await connected()
        let began = Date(timeIntervalSince1970: 1_795_600_000)
        let rivers = try await change(h, "Quiet Rivers") {
            $0.isbn = nil; $0.asin = nil; $0.readStatus = .finished; $0.rating = 0
            $0.dateStarted = began; $0.dateFinished = began.addingTimeInterval(2 * 86_400); $0.durationSeconds = 21_437
        }
        await h.model.setTrackedOnHardcover(false, for: [rivers])
        await h.model.setTrackedOnHardcover(true, for: [rivers])
        let author = try #require(try h.store().book(id: rivers)?.authors.first)
        h.audible.answer(bodyContaining: "query Search", with: ["data": ["search": ["ids": [11, "12", 13]]]])
        h.audible.answer(bodyContaining: "query Books", with: ["data": ["books": [
            ["id": 11, "title": "Quiet Rivers Run Deep", "cached_contributors": [], "release_year": 2019, "users_count": 400, "editions_count": 6],
            ["id": 12, "title": "Quiet Rivers", "cached_contributors": [["author": ["name": "Bo Writer"]]], "release_year": 2010, "users_count": 18, "editions_count": 1],
            ["id": 13, "title": "Quiet Rivers", "cached_contributors": [["author": ["name": "Bo Writer"]]], "release_year": 2010, "users_count": 70, "editions_count": 4],
        ]]])
        let session = try await review(h)
        // Not found by a number, so it cannot be included yet; but it can be looked for by name.
        var entry = try #require(session.entries.first)
        #expect(entry.lines == [HardcoverSyncText.notFound] && !entry.canInclude && entry.canSearch && entry.candidates == nil && !session.canApply)
        await session.search(for: rivers)
        entry = try #require(session.entries.first)
        #expect(entry.lines == [HardcoverSyncText.choose] && !entry.isSearching && !entry.canInclude)
        // What Hardcover's search gave, in its order, each as a choice.
        // Books of exactly this title come first, the one more readers have before the other; each says what
        // tells it from one of the same name.
        #expect(entry.candidates?.map(HardcoverSyncText.choice) == [
            "Quiet Rivers · Bo Writer · 2010 · 70 readers · 4 editions", "Quiet Rivers · Bo Writer · 2010 · 18 readers · 1 edition",
            "Quiet Rivers Run Deep · 2019 · 400 readers · 6 editions",
        ])
        // It was asked for by the title and the first author, and nothing was changed by asking.
        #expect(bodies(h, containing: "query Search").first?["words"] as? String == "Quiet Rivers \(author)")
        #expect(bodies(h, containing: "mutation").isEmpty)

        // None of them: back to not found. Looked for again and chosen: it can be added.
        session.choose(nil, for: rivers)
        #expect(session.entries.first?.lines == [HardcoverSyncText.notFound] && session.entries.first?.candidates == nil && !session.canApply)
        await session.search(for: rivers)
        session.choose(12, for: rivers)
        entry = try #require(session.entries.first)
        #expect(entry.lines == ["On Hardcover it is \u{201C}Quiet Rivers · Bo Writer\u{201D}.", "On Hardcover: add it as Read."])
        #expect(entry.canInclude && entry.isIncluded && entry.candidates == nil && session.canApply && session.summary == "1 book would change.")
        // A book that is not among the choices cannot be chosen.
        session.choose(999, for: rivers)
        #expect(session.entries.first?.canInclude == false)
        await session.search(for: rivers)
        session.choose(12, for: rivers)

        // Applied: the recording nearest in length is taken, the book is added, and its read is given this library's dates.
        h.audible.answer(bodyContaining: "query Audio", with: ["data": ["editions": [["id": 1, "audio_seconds": 30_000], ["id": 2, "audio_seconds": 21_420]]]])
        h.audible.answer(bodyContaining: "mutation Add", with: ["data": ["insert_user_book": ["id": 900, "error": NSNull()]]])
        h.audible.answer(bodyContaining: "query Entry", with: ["data": ["user_books": [["edition_id": 2, "edition": ["audio_seconds": 21_420, "reading_format_id": 2], "user_book_reads": [["id": 77]]]]]])
        h.audible.answer(bodyContaining: "mutation Dates", with: ["data": ["update_user_book_read": ["id": 77, "error": NSNull()]]])
        await session.apply()
        #expect(h.model.alert == "1 book was put in step with Hardcover.")
        let added = try #require(bodies(h, containing: "mutation Add").first?["object"] as? [String: Any])
        #expect(added["book_id"] as? Int == 12 && added["edition_id"] as? Int == 2 && added["status_id"] as? Int == 3)
        let dated = try #require(bodies(h, containing: "mutation Dates").first)
        let days = try #require(dated["object"] as? [String: String])
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        #expect(dated["id"] as? Int == 77)
        #expect(days == ["started_at": format.string(from: began), "finished_at": format.string(from: began.addingTimeInterval(2 * 86_400))])
        let tie = try #require(try h.store().hardcoverTies()[rivers])
        #expect(tie.tracked && tie.hardcoverBookId == 12 && tie.userBookId == 900 && tie.editionId == 2)
        #expect(tie.before == HardcoverPlan.Before(here: .finished, hereRating: 0, there: .read, thereRating: nil))
    }

    @Test func HC29_whenTheSearchFindsNothingOrTheDatesAreRefusedItIsSaidAndTheBookStillGoes() async throws {
        let h = try await connected()
        let rivers = try await change(h, "Quiet Rivers") {
            $0.isbn = nil; $0.asin = nil; $0.readStatus = .inProgress; $0.rating = 3; $0.dateStarted = Date(timeIntervalSince1970: 1_795_600_000)
            $0.durationSeconds = nil
        }
        await h.model.setTrackedOnHardcover(true, for: [rivers])
        h.audible.answer(bodyContaining: "query Search", with: ["data": ["search": ["ids": []]]])
        let session = try await review(h)
        await session.search(for: rivers)
        #expect(session.entries.first?.lines == [HardcoverSyncText.noneFound] && session.entries.first?.candidates == [] && !session.canApply)
        // Found on a second asking; with no length here no recording is asked for; the dates being refused does not stop the adding.
        h.audible.answer(bodyContaining: "query Search", with: ["data": ["search": ["ids": [12]]]])
        h.audible.answer(bodyContaining: "query Books", with: ["data": ["books": [["id": 12, "title": "Quiet Rivers", "cached_contributors": []]]]])
        await session.search(for: rivers)
        session.choose(12, for: rivers)
        #expect(session.entries.first?.lines == ["On Hardcover it is \u{201C}Quiet Rivers\u{201D}.", "On Hardcover: add it as Currently Reading, rated 3."])
        h.audible.answer(bodyContaining: "mutation Add", with: ["data": ["insert_user_book": ["id": 901, "error": NSNull()]]])
        // No recording was asked for: the edition Hardcover took of its own is read back and kept.
        h.audible.answer(bodyContaining: "query Entry", with: ["data": ["user_books": [["edition_id": 555, "edition": ["audio_seconds": NSNull(), "reading_format_id": 1], "user_book_reads": [["id": 78]]]]]])
        h.audible.answer(bodyContaining: "mutation Dates", with: ["data": ["update_user_book_read": ["error": "No"]]])
        await session.apply()
        #expect(h.model.alert == "1 book was put in step with Hardcover." && bodies(h, containing: "query Audio").isEmpty)
        let added = try #require(bodies(h, containing: "mutation Add").first?["object"] as? [String: Any])
        #expect(added["edition_id"] == nil && added["status_id"] as? Int == 2 && added["rating"] as? Double == 3)
        // Begun and not finished: only the day it was begun is said.
        #expect(((bodies(h, containing: "mutation Dates").first?["object"] as? [String: String])?.keys.sorted()) == ["started_at"])
        #expect(try h.store().hardcoverTies()[rivers]?.userBookId == 901)
        #expect(try h.store().hardcoverTies()[rivers]?.editionId == 555)
    }

    @Test func HC30_theSheetAsksAudibleOnlyWhereItCouldMatterAndABookBegunIsAddedWithHowFar() async throws {
        let h = try await connected()
        try h.link()
        // A finished book with an Audible ID, not on Hardcover: nothing Audible says could be said there, so it is not asked.
        let salt = try await change(h, "Salt Road") { $0.asin = "B000TEST01"; $0.isbn = nil; $0.readStatus = .finished; $0.rating = 0 }
        await h.model.setTrackedOnHardcover(true, for: [salt])
        h.audible.holds([AudibleSamples.item("B000TEST01", "Salt Road", percent: 50)])
        h.audible.answer(bodyContaining: "query Edition", with: ["data": ["editions": [["id": 80, "book_id": 8, "title": "Salt Road", "book": NSNull()]]]])
        var session = try await review(h)
        #expect(session.entries.first?.lines == ["On Hardcover: add it as Read."])
        #expect(!h.audible.asked.contains { $0.url?.path == "/1.0/library" })
        session.close()

        // The same book begun and not finished: Audible is asked, and adding it says how far, on the recording Hardcover has it on.
        _ = try await change(h, "Salt Road") { $0.readStatus = .inProgress }
        h.audible.answer(bodyContaining: "mutation Add", with: ["data": ["insert_user_book": ["id": 910, "error": NSNull()]]])
        h.audible.answer(bodyContaining: "query Entry", with: ["data": ["user_books": [["edition_id": 80, "edition": ["audio_seconds": 36_000, "reading_format_id": 2], "user_book_reads": [["id": 91]]]]]])
        h.audible.answer(bodyContaining: "mutation Progress", with: ["data": ["update_user_book_read": ["id": 91, "error": NSNull()]]])
        session = try await review(h)
        #expect(h.audible.asked.contains { $0.url?.path == "/1.0/library" })
        #expect(session.entries.first?.lines == ["On Hardcover: add it as Currently Reading."])
        await session.apply()
        let said = try #require(bodies(h, containing: "mutation Progress").first)
        #expect(said["id"] as? Int == 91 && (said["object"] as? [String: Int]) == ["progress_seconds": 18_000])
        #expect(try h.store().hardcoverTies()[salt]?.editionId == 80)
    }

    @Test func HC31_aReadDatedByTheDayItWasAddedIsOfferedThisLibrarysDaysAndNoOther() async throws {
        let h = try await connected()
        let began = Date(timeIntervalSince1970: 1_795_600_000)
        let added = began.addingTimeInterval(3 * 86_400)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let (day, stamped) = (format.string(from: began), format.string(from: added))
        let salt = try await change(h, "Salt Road") { $0.readStatus = .finished; $0.rating = 0; $0.dateStarted = began; $0.dateFinished = began }
        let rivers = try await change(h, "Quiet Rivers") { $0.readStatus = .finished; $0.rating = 0; $0.dateStarted = began; $0.dateFinished = began }
        // Both were put in step on the day they were added, as the catalogue remembers.
        for (id, entryId) in [(salt, 60), (rivers, 61)] {
            try h.store().saveHardcoverTie(HardcoverTie(
                bookId: id, tracked: true, hardcoverBookId: entryId + 1_000, userBookId: entryId,
                before: HardcoverPlan.Before(here: .finished, hereRating: 0, there: .read, thereRating: nil), syncedAt: added))
        }
        await h.model.readHardcoverTracked()
        let saltAuthor = try #require(try h.store().book(id: salt)?.authors.first)
        let riversAuthor = try #require(try h.store().book(id: rivers)?.authors.first)
        h.audible.answer(bodyContaining: "query Library", with: ["data": ["user_books": [
            // Dated by the day it was added, with no start: this library's days are offered.
            entry(60, title: "Salt Road", author: saltAuthor, status: 3, extra: ["latest": [["id": 601, "started_at": NSNull(), "finished_at": stamped]]]),
            // Dated by the owner on Hardcover to another day altogether: left alone.
            entry(61, title: "Quiet Rivers", author: riversAuthor, status: 3, extra: ["latest": [["id": 611, "started_at": "2020-01-01", "finished_at": "2020-02-02"]]]),
        ]]])
        h.audible.answer(bodyContaining: "mutation Dates", with: ["data": ["update_user_book_read": ["id": 601, "error": NSNull()]]])
        let session = try await review(h)
        #expect(session.entries.map(\.title) == ["Salt Road"] && session.summary == "1 book would change; 1 already in step.")
        let line = try #require(session.entries.first?.lines.first)
        #expect(session.entries.first?.lines.count == 1 && line.hasPrefix("On Hardcover: the read is dated ") && line.hasSuffix(", as this library has it."))
        #expect(line.contains("(it says ") && session.canApply)
        await session.apply()
        let sent = try #require(bodies(h, containing: "mutation Dates").first)
        #expect(sent["id"] as? Int == 601 && (sent["object"] as? [String: String]) == ["started_at": day, "finished_at": day])
        #expect(bodies(h, containing: "mutation").count == 1)
        #expect(HardcoverSyncText.datesLine(started: nil, finished: nil, was: nil) == "On Hardcover: the read is dated as it is, as this library has it.")
    }

    @Test func HC32_everyBookNotFoundIsLookedForByNameInOneGo() async throws {
        let h = try await connected()
        let salt = try await change(h, "Salt Road") { $0.isbn = nil; $0.asin = nil; $0.readStatus = .finished }
        let rivers = try await change(h, "Quiet Rivers") { $0.isbn = nil; $0.asin = nil; $0.readStatus = .finished }
        await h.model.setTrackedOnHardcover(true, for: [salt, rivers])
        h.audible.answer(bodyContaining: "query Search", with: ["data": ["search": ["ids": [12]]]])
        h.audible.answer(bodyContaining: "query Books", with: ["data": ["books": [["id": 12, "title": "Something", "cached_contributors": []]]]])
        let session = try await review(h)
        #expect(Set(session.unsearched) == [salt, rivers])
        await session.searchAll()
        #expect(session.unsearched.isEmpty && session.entries.allSatisfy { $0.candidates?.count == 1 && !$0.canInclude })
        #expect(bodies(h, containing: "query Search").count == 2 && bodies(h, containing: "mutation").isEmpty)
        // One that has been answered is not asked again.
        await session.searchAll()
        #expect(bodies(h, containing: "query Search").count == 2)
        session.close()
    }

    @Test func HC16_theRealListenerHearsOnlyThisMacAndOnlyTheReturn() async throws {
        let listener = LoopbackReturn()
        let port = try await listener.start()
        #expect(port > 1_024)
        let waiting = Task { await listener.returned() }
        // Another path is answered "not found" and is not taken for the return.
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!)
        request.timeoutInterval = 5
        let (_, other) = try await URLSession.shared.data(for: request)
        #expect((other as? HTTPURLResponse)?.statusCode == 404)
        // The return is answered with a line to close the tab, and given to whoever waits.
        request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/hardcover/callback?code=C0DE&state=S")!)
        request.timeoutInterval = 5
        let (body, answer) = try await URLSession.shared.data(for: request)
        #expect((answer as? HTTPURLResponse)?.statusCode == 200 && String(decoding: body, as: UTF8.self).contains("close this tab"))
        let back = await waiting.value
        #expect(back?.path == "/hardcover/callback" && back?.query == "code=C0DE&state=S" && back?.port == port)
        // Asked again, the same answer; and once it has come, nothing is listening any more.
        #expect(await listener.returned() == back)
        request.timeoutInterval = 2
        await #expect(throws: (any Error).self) { _ = try await URLSession.shared.data(for: request) }
        // Stopped before anyone comes back: nil.
        let second = LoopbackReturn()
        _ = try await second.start()
        let idle = Task { await second.returned() }
        second.stop()
        #expect(await idle.value == nil)
    }
}
