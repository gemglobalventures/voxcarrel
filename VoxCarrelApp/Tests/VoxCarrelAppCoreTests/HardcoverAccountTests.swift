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
        h.audible.answer("/v1/graphql", with: ["data": ["me": [["id": 77, "username": "ann"]]]])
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
        // Three things were asked: the keys, whose account it is, and nothing else. The listener was let go.
        #expect(s.h.audible.asked.map { $0.url?.path ?? "" } == ["/oauth2/token", "/v1/graphql"])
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
