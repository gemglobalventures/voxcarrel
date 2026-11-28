import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// The owner's return from Hardcover's page, as a test has it happen.
final class FakeHardcoverReturn: HardcoverReturning, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<URL?, Never>?
    private var stoppedCount = 0
    private var startedCount = 0
    var cannotListen = false
    /// Given the port, the address the owner comes back to; nil has them never come back until stopped.
    var comesBack: (@Sendable (Int) -> URL?)?

    var started: Int { lock.withLock { startedCount } }
    var stopped: Int { lock.withLock { stoppedCount } }

    func start() async throws -> Int {
        if cannotListen { throw HardcoverError.notReachable }
        lock.withLock { startedCount += 1 }
        return 51_000
    }

    func returned() async -> URL? {
        if let url = comesBack?(51_000) { return url }
        return await withCheckedContinuation { continuation in lock.withLock { waiting = continuation } }
    }

    func stop() {
        let held = lock.withLock { () -> CheckedContinuation<URL?, Never>? in
            stoppedCount += 1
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
        await h.model.readHardcover(now: now)
        #expect(h.model.hardcoverProblem == nil && !h.model.hardcoverIsReading)
        #expect(Set(h.model.hardcoverByBook.keys) == [salt.id, rivers.id])
        let lines = h.model.hardcoverReadLines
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
        // Only questions were asked, each a query, and nothing of this library was sent but the account's number.
        let bodies = h.audible.asked.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        #expect(bodies.count == 2 && bodies.allSatisfy { !$0.contains("mutation") && !$0.contains("Salt Road") })

        // Hardcover out of reach on a later reading: said, and what was read before is kept.
        h.audible.fails = true
        await h.model.readHardcover()
        #expect(h.model.hardcoverProblem == HardcoverText.problem(HardcoverError.notReachable) && h.model.hardcoverByBook.count == 2)
        // Disconnected, nothing of the account is kept or shown.
        h.audible.fails = false
        await h.model.disconnectHardcover()
        #expect(h.model.hardcoverByBook.isEmpty && h.model.hardcoverReadLines.isEmpty && !h.model.canReadHardcover)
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
