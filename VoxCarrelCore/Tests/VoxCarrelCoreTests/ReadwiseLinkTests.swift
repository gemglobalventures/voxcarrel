import Foundation
import Testing

@testable import VoxCarrelCore

/// Signing in to Readwise: on its own page, for reading only.
@Suite struct ReadwiseLinkTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fields(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func aSignInAsksOnReadwisesPageToReadAndNoMore() throws {
        let attempt = ReadwiseLink.begin(port: 51_234, state: "STATE", verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(attempt.page.absoluteString.hasPrefix("https://readwise.io/o/authorize/?"))
        let asked = fields(attempt.page)
        #expect(asked["scope"] == "read" && asked["response_type"] == "code" && asked["state"] == "STATE")
        #expect(asked["client_id"] == "saDV4p7aAbtap2em7ru2FKbhfmKLgeOCRSe0teu1")
        #expect(asked["redirect_uri"] == "http://127.0.0.1:51234/readwise/callback" && attempt.returnAddress == asked["redirect_uri"])
        #expect(asked["code_challenge"] == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM" && asked["code_challenge_method"] == "S256")
        #expect(!attempt.page.absoluteString.contains(attempt.verifier))
        #expect(ReadwiseLink.begin(port: 1).state != ReadwiseLink.begin(port: 1).state)
    }

    @Test func onlyTheAnswerToThisSignInIsTaken() throws {
        let attempt = ReadwiseLink.begin(port: 5, state: "STATE", verifier: "v")
        func back(_ query: String, path: String = "/readwise/callback") -> URL { URL(string: "http://127.0.0.1:5\(path)?\(query)")! }
        #expect(try ReadwiseLink.code(in: back("code=C0DE&state=STATE"), for: attempt) == "C0DE")
        for wrong in [back("code=C0DE&state=OTHER"), back("code=C0DE"), back("code=&state=STATE"), back("code=C0DE&state=STATE", path: "/x")] {
            #expect(throws: ReadwiseLinkError.notThisSignIn) { _ = try ReadwiseLink.code(in: wrong, for: attempt) }
        }
        #expect(throws: ReadwiseLinkError.denied) { _ = try ReadwiseLink.code(in: back("error=access_denied&state=STATE"), for: attempt) }
        #expect(throws: ReadwiseLinkError.refused(0)) { _ = try ReadwiseLink.code(in: back("error=invalid_scope&state=STATE"), for: attempt) }
    }

    @Test func theCodeIsExchangedWithItsProofAndNoSecret() async throws {
        let transport = FakeHardcover()
        transport.answer(["access_token": "A", "refresh_token": "R", "expires_in": 864_000])
        let attempt = ReadwiseLink.begin(port: 5, state: "S", verifier: "VERIFIER")
        let session = try await ReadwiseLink.exchange(code: "C0+DE", for: attempt, transport: transport, now: now)
        #expect(session == ReadwiseSession(accessToken: "A", refreshToken: "R", expiresAt: now.addingTimeInterval(864_000)))
        let request = try #require(transport.asked.first)
        #expect(request.url?.absoluteString == "https://readwise.io/o/token/" && request.httpMethod == "POST")
        #expect(FakeHardcover.form(request) == [
            "grant_type": "authorization_code", "code": "C0+DE", "code_verifier": "VERIFIER",
            "client_id": ReadwiseLink.clientId, "redirect_uri": "http://127.0.0.1:5/readwise/callback",
        ])
    }

    @Test func aRenewalKeepsTheOldRenewalKeyWhenNoneComesBack() async throws {
        let transport = FakeHardcover()
        transport.answer(["access_token": "B", "expires_in": 60])
        let renewed = try await ReadwiseLink.renew(
            ReadwiseSession(accessToken: "A", refreshToken: "R", expiresAt: nil), transport: transport, now: now)
        #expect(renewed.accessToken == "B" && renewed.refreshToken == "R")
        #expect(FakeHardcover.form(try #require(transport.asked.first))["grant_type"] == "refresh_token")
    }

    @Test func aRenewalTurnedDownIsASignInThatHasEnded() async throws {
        let transport = FakeHardcover()
        let old = ReadwiseSession(accessToken: "A", refreshToken: "R", expiresAt: nil)
        transport.answer(["error": "invalid_grant"], status: 400)
        await #expect(throws: ReadwiseLinkError.signedOut) { _ = try await ReadwiseLink.renew(old, transport: transport, now: now) }
        // A fault of Readwise's own is not the end of the sign-in.
        transport.answer([:] as [String: Any], status: 503)
        await #expect(throws: ReadwiseLinkError.busy) { _ = try await ReadwiseLink.renew(old, transport: transport, now: now) }
        transport.fails = true
        await #expect(throws: ReadwiseLinkError.notReachable) { _ = try await ReadwiseLink.renew(old, transport: transport, now: now) }
    }

    @Test func itIsRenewedInItsLastThirtyDays() {
        func session(days: Double) -> ReadwiseSession {
            ReadwiseSession(accessToken: "A", refreshToken: "R", expiresAt: now.addingTimeInterval(days * 86_400))
        }
        #expect(!session(days: 31).needsRenewing(now: now) && session(days: 29).needsRenewing(now: now))
        #expect(!ReadwiseSession(accessToken: "A", refreshToken: nil, expiresAt: nil).needsRenewing(now: now))
    }

    @Test func signingOutTellsReadwise() async throws {
        let transport = FakeHardcover()
        transport.answer([:] as [String: Any])
        let told = await ReadwiseLink.end(ReadwiseSession(accessToken: "A", refreshToken: "R", expiresAt: nil), transport: transport)
        #expect(told && transport.asked.first?.url?.absoluteString == "https://readwise.io/o/revoke-token/")
        #expect(FakeHardcover.form(try #require(transport.asked.first))["token"] == "R")
    }

    @Test func eachKindOfKeyIsSentAsReadwiseTakesIt() {
        #expect(ReadwiseKey.token(" abc \n").authorization == "Token abc")
        #expect(ReadwiseKey.signIn("xyz").authorization == "Bearer xyz")
        #expect(ReadwiseKey.token("  ").authorization == nil && ReadwiseKey.token("a b").authorization == nil)
    }
}
