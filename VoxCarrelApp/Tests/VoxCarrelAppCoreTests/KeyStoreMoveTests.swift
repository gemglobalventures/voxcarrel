import Foundation
import Testing
import VoxCarrelCore
@testable import VoxCarrelAppCore

/// KM1–KM3: a copy of the app that keeps its sign-ins in a new place takes over what an
/// earlier copy kept in the old one, so that an update never loses a link.
@Suite struct KeyStoreMoveTests {
    /// A place that will not keep anything, as a Keychain that refuses.
    struct Refusing: AudibleKeyStore, ReadwiseTokenStore, HardcoverKeyStore {
        func load() -> AudibleAccount? { nil }
        func save(_ account: AudibleAccount) throws { throw AudibleKeyStoreError(status: -25308) }
        func load() -> String? { nil }
        func save(_ token: String) throws { throw ReadwiseTokenStoreError(status: -25308) }
        func load() -> HardcoverSession? { nil }
        func save(_ session: HardcoverSession) throws { throw HardcoverKeyStoreError(status: -25308) }
        func remove() {}
    }

    static let account = AudibleAccount(
        store: .us, serial: "SERIAL", adpToken: "{adp}", devicePrivateKey: "key", accessToken: "access",
        refreshToken: "refresh", deviceName: "Ann's 2nd Audible for iPhone")

    @Test func KM1_theAudibleLinkAnEarlierCopyKeptIsTakenOverOnce() throws {
        let old = InMemoryAudibleKeyStore()
        let new = InMemoryAudibleKeyStore()
        let moving = MovingAudibleKeyStore(to: new, from: old)
        // Nothing anywhere: nothing.
        #expect(moving.load() == nil)
        // The earlier copy's link is found, moved across, and gone from where it was.
        try old.save(Self.account)
        #expect(moving.load() == Self.account)
        #expect(new.load() == Self.account && old.load() == nil)
        #expect(moving.load() == Self.account)
        // What the new place has is what counts, whatever turns up in the old.
        var other = Self.account
        other.serial = "OTHER"
        try old.save(other)
        #expect(moving.load() == Self.account && old.load() == other)
        // Linking afresh, and unlinking, leave nothing behind in either.
        try moving.save(other)
        #expect(new.load() == other && old.load() == nil)
        try old.save(Self.account)
        moving.remove()
        #expect(new.load() == nil && old.load() == nil && moving.load() == nil)
        // Where it cannot be moved it is used from where it is, and left there.
        try old.save(Self.account)
        let stuck = MovingAudibleKeyStore(to: Refusing(), from: old)
        #expect(stuck.load() == Self.account && old.load() == Self.account)
        #expect(throws: AudibleKeyStoreError.self) { try stuck.save(other) }
        #expect(old.load() == Self.account)
    }

    @Test func KM2_theReadwiseTokenIsTakenOverTheSameWay() throws {
        let old = InMemoryReadwiseTokenStore()
        let new = InMemoryReadwiseTokenStore()
        let moving = MovingReadwiseTokenStore(to: new, from: old)
        #expect(moving.load() == nil)
        try old.save("token-one")
        #expect(moving.load() == "token-one" && new.load() == "token-one" && old.load() == nil)
        try moving.save("token-two")
        #expect(moving.load() == "token-two" && old.load() == nil)
        try old.save("token-one")
        let stuck = MovingReadwiseTokenStore(to: Refusing(), from: old)
        #expect(stuck.load() == "token-one" && old.load() == "token-one")
        moving.remove()
        #expect(new.load() == nil && old.load() == nil)
    }

    @Test func KM3_theHardcoverSignInIsTakenOverTheSameWay() throws {
        let old = InMemoryHardcoverKeyStore()
        let new = InMemoryHardcoverKeyStore()
        let moving = MovingHardcoverKeyStore(to: new, from: old)
        let session = HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: nil)
        #expect(moving.load() == nil)
        try old.save(session)
        #expect(moving.load() == session && new.load() == session && old.load() == nil)
        try old.save(session)
        let stuck = MovingHardcoverKeyStore(to: Refusing(), from: old)
        #expect(stuck.load() == session && old.load() == session)
        moving.remove()
        #expect(new.load() == nil && old.load() == nil)
    }

    @Test func KM4_aFileKeptByAnEarlierCopyIsReadAndRemovedOnceMoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("km-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = FileAudibleKeyStore(url: folder.appendingPathComponent("audible-account.json"))
        try file.save(Self.account)
        let new = InMemoryAudibleKeyStore()
        #expect(MovingAudibleKeyStore(to: new, from: file).load() == Self.account)
        #expect(new.load() == Self.account)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("audible-account.json").path))
    }
}
