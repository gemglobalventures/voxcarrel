import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// Signing in to Readwise in the app: on its page, for reading, and kept where keys are kept.
@MainActor
@Suite struct ReadwiseSignInTests {
    struct Setup {
        var h: Harness
        var signIns: InMemoryReadwiseSignInStore
        var back: FakeHardcoverReturn
    }

    static func setup() async throws -> Setup {
        let h = try await Harness.empty()
        let signIns = InMemoryReadwiseSignInStore(), back = FakeHardcoverReturn()
        h.model.useReadwiseSignIns(signIns)
        h.model.readwiseReturn = back
        let opener = h.opener
        back.comesBack = { port in
            guard let page = opener.openedWeb.last,
                  let state = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value
            else { return nil }
            return URL(string: "http://127.0.0.1:\(port)/readwise/callback?code=C0DE&state=\(state)")
        }
        // The path of "/o/token/" as `URL.path` gives it.
        h.audible.answer("/o/token", with: ["access_token": "rw_at_one", "refresh_token": "rw_rt_one", "expires_in": 26_265_600])
        h.audible.answer("/o/revoke-token", with: [:] as [String: String])
        return Setup(h: h, signIns: signIns, back: back)
    }

    private func expiring(inDays days: Double) -> ReadwiseSession {
        ReadwiseSession(accessToken: "rw_at_old", refreshToken: "rw_rt_old", expiresAt: Date().addingTimeInterval(days * 86_400))
    }

    @Test func connectingKeepsTheSignInAndNothingInThePreferences() async throws {
        let s = try await Self.setup()
        let model = s.h.model
        #expect(!model.isReadwiseConnected && model.canConnectReadwise)
        await model.connectReadwise()
        #expect(model.isReadwiseConnected && model.isSignedInToReadwise && model.readwiseProblem == nil && !model.canConnectReadwise)
        let page = try #require(s.h.opener.openedWeb.last)
        #expect(page.host == "readwise.io" && page.absoluteString.contains("scope=read&"))
        #expect(s.signIns.load()?.accessToken == "rw_at_one")
        #expect(!s.h.defaults.dictionaryRepresentation().description.contains("rw_"))
        let again = s.h.relaunched()
        again.useReadwiseSignIns(s.signIns)
        #expect(again.isReadwiseConnected)
    }

    @Test func aTokenIsAConnectionTooAndTheTwoAreNotOfferedTogether() async throws {
        let s = try await Self.setup()
        s.h.model.readwiseTokenDraft = "abc123"
        s.h.model.saveReadwiseToken()
        #expect(s.h.model.isReadwiseConnected && !s.h.model.isSignedInToReadwise && !s.h.model.canConnectReadwise)
        #expect(try await s.h.model.readwiseKey() == .token("abc123"))
    }

    /// The window that waited for the sign-in has gone with the library it was about.
    @Test func openingAnotherLibraryStopsWaitingForTheSignIn() async throws {
        let s = try await Self.setup()
        s.back.comesBack = nil
        s.h.model.beginReadwiseBooks()
        #expect(s.h.model.readwiseBooks != nil)
        let connecting = Task { await s.h.model.connectReadwise() }
        for _ in 0..<400 where s.h.opener.openedWeb.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(s.h.model.readwiseIsConnecting)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        _ = try LibraryStore(libraryRoot: other)
        await s.h.model.chooseLibrary(other)
        for _ in 0..<200 where s.h.model.readwiseIsConnecting { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(!s.h.model.readwiseIsConnecting)
        s.h.model.cancelReadwiseConnect()
        await connecting.value
    }

    @Test func cancellingSaysNothingAndTimingOutSaysSo() async throws {
        let s = try await Self.setup()
        s.back.comesBack = nil
        let connecting = Task { await s.h.model.connectReadwise() }
        for _ in 0..<400 where s.h.opener.openedWeb.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(s.h.model.readwiseIsConnecting && !s.h.model.canConnectReadwise)
        s.h.model.cancelReadwiseConnect()
        await connecting.value
        #expect(!s.h.model.readwiseIsConnecting && !s.h.model.isReadwiseConnected && s.h.model.readwiseProblem == nil)
        s.h.model.readwiseWaitsFor = 0.05
        await s.h.model.connectReadwise()
        #expect(s.h.model.readwiseProblem == ReadwiseText.timedOut)
    }

    @Test func whyItWasNotConnectedIsSaidAndNothingIsKept() async throws {
        let s = try await Self.setup()
        s.h.audible.fails = true
        await s.h.model.connectReadwise()
        #expect(s.h.model.readwiseProblem == ReadwiseText.problem(ReadwiseLinkError.notReachable))
        s.h.audible.fails = false
        s.back.comesBack = { port in URL(string: "http://127.0.0.1:\(port)/readwise/callback?code=C&state=OTHER") }
        await s.h.model.connectReadwise()
        #expect(s.h.model.readwiseProblem == ReadwiseText.problem(ReadwiseLinkError.notThisSignIn))
        #expect(s.signIns.load() == nil && !s.h.model.isReadwiseConnected)
    }

    @Test func disconnectingRemovesTheKeyEvenWhenReadwiseCannotBeTold() async throws {
        let s = try await Self.setup()
        await s.h.model.connectReadwise()
        s.h.audible.fails = true
        await s.h.model.disconnectReadwise()
        #expect(s.signIns.load() == nil && !s.h.model.isReadwiseConnected)
        #expect(s.h.audible.asked.last?.url?.path == "/o/revoke-token")
    }

    @Test func aKeyNearItsEndIsRenewedOnceAndKept() async throws {
        let s = try await Self.setup()
        try s.signIns.save(expiring(inDays: 5))
        s.h.model.useReadwiseSignIns(s.signIns)
        // Two things asking at once spend the renewal key once.
        async let one = s.h.model.readwiseKey()
        async let two = s.h.model.readwiseKey()
        let keys = try await [one, two]
        #expect(keys == [.signIn("rw_at_one"), .signIn("rw_at_one")])
        #expect(s.h.audible.asked.count == 1 && s.signIns.load()?.refreshToken == "rw_rt_one")
    }

    @Test func aKeyThatStillWorksIsUsedWhenItCannotBeRenewedNow() async throws {
        let s = try await Self.setup()
        try s.signIns.save(expiring(inDays: 5))
        s.h.model.useReadwiseSignIns(s.signIns)
        s.h.audible.fails = true
        #expect(try await s.h.model.readwiseKey() == .signIn("rw_at_old"))
        #expect(s.h.model.isSignedInToReadwise)
    }

    @Test func aSignInThatHasEndedIsForgottenAndSaid() async throws {
        let s = try await Self.setup()
        try s.signIns.save(expiring(inDays: 5))
        s.h.model.useReadwiseSignIns(s.signIns)
        s.h.audible.answer("/o/token", with: ["error": "invalid_grant"], status: 400)
        await #expect(throws: ReadwiseError.refused) { _ = try await s.h.model.readwiseKey() }
        #expect(!s.h.model.isReadwiseConnected && s.signIns.load() == nil && s.h.model.readwiseProblem == ReadwiseText.ended)
    }

    @Test func highlightsAreReadWithTheSignIn() async throws {
        let s = try await Self.setup()
        await s.h.model.connectReadwise()
        s.h.audible.answer("/api/v2/export", with: ["results": [], "nextPageCursor": NSNull()] as [String: Any])
        s.h.model.beginHighlightsImport()
        let session = try #require(s.h.model.highlightsImport)
        session.start()
        await session.reading?.value
        #expect(session.phase == .review)
        #expect(s.h.audible.asked.last?.value(forHTTPHeaderField: "Authorization") == "Bearer rw_at_one")
    }

    @Test func nothingIsSentWithASignInThatMayOnlyRead() async throws {
        let s = try await Self.setup()
        await s.h.model.connectReadwise()
        let asked = s.h.audible.asked.count
        #expect(try await s.h.model.askReadwise(path: "/api/v2/highlights/", method: "POST", body: Data("{}".utf8)) == nil)
        #expect(s.h.audible.asked.count == asked)
    }

    @Test func theListenerTakesOnlyItsOwnPath() async throws {
        let listener = LoopbackReturn(path: ReadwiseLink.returnPath)
        let port = try await listener.start()
        let other = try #require(URL(string: "http://127.0.0.1:\(port)/hardcover/callback?code=x"))
        let own = try #require(URL(string: "http://127.0.0.1:\(port)/readwise/callback?code=x"))
        let refused = try await URLSession.shared.data(from: other).1 as? HTTPURLResponse
        #expect(refused?.statusCode == 404)
        _ = try await URLSession.shared.data(from: own)
        #expect(await listener.returned() == own)
    }

    /// Keeps what it is first given, and nothing after.
    private final class FullStore: ReadwiseSignInStore, @unchecked Sendable {
        var kept: ReadwiseSession?
        init(_ kept: ReadwiseSession) { self.kept = kept }
        func load() -> ReadwiseSession? { kept }
        func save(_ session: ReadwiseSession) throws { throw CocoaError(.fileWriteOutOfSpace) }
        func remove() { kept = nil }
    }

    @Test func aRenewedKeyThatCannotBeKeptIsSaid() async throws {
        let s = try await Self.setup()
        s.h.model.useReadwiseSignIns(FullStore(expiring(inDays: 5)))
        #expect(try await s.h.model.readwiseKey() == .signIn("rw_at_one"))
        #expect(s.h.model.readwiseProblem == ReadwiseText.renewedNotKept)
    }

    @Test func disconnectingWhenReadwiseCannotBeToldSaysWhatToDo() async throws {
        let s = try await Self.setup()
        await s.h.model.connectReadwise()
        s.h.audible.fails = true
        await s.h.model.disconnectReadwise()
        #expect(s.h.model.readwiseProblem == ReadwiseText.notToldOfTheEnd)
        // A token pasted after it is a connection, and nothing is wrong any more.
        s.h.model.readwiseTokenDraft = "abc123"
        s.h.model.saveReadwiseToken()
        #expect(s.h.model.isReadwiseConnected && s.h.model.readwiseProblem == nil)
    }
}
