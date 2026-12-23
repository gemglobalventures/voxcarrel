import Foundation
import Security
import VoxCarrelCore

/// Where the keys of a sign-in to Readwise are kept: the Mac's Keychain, or a private file
/// for a build no developer signed. A model that is told nothing only remembers them,
/// which is what tests have. They are written nowhere else.
public protocol ReadwiseSignInStore: Sendable {
    func load() -> ReadwiseSession?
    /// Keeps the sign-in, in place of any kept before.
    func save(_ session: ReadwiseSession) throws
    func remove()
}

/// The keys as one item of the Mac's Keychain: readable only while the Mac is unlocked,
/// kept on this Mac alone, and never synchronised to iCloud.
public struct KeychainReadwiseSignInStore: ReadwiseSignInStore {
    public init() {}

    static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.voxcarrel.VoxCarrel.readwise",
            kSecAttrAccount as String: "session",
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func load() -> ReadwiseSession? {
        var query = Self.item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data
        else { return nil }
        return try? JSONDecoder().decode(ReadwiseSession.self, from: data)
    }

    public func save(_ session: ReadwiseSession) throws {
        let data = try JSONEncoder().encode(session)
        remove()
        var adding = Self.item
        adding[kSecValueData as String] = data
        adding[kSecAttrLabel as String] = "VoxCarrel Readwise sign-in"
        adding[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(adding as CFDictionary, nil)
        if status == errSecParam {
            // A keychain that does not take that attribute keeps its items on this Mac anyway.
            adding[kSecAttrAccessible as String] = nil
            status = SecItemAdd(adding as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ReadwiseTokenStoreError(status: status) }
    }

    public func remove() {
        SecItemDelete(Self.item as CFDictionary)
    }
}

/// The keys as one file that only the owner's account on this Mac can read.
public struct FileReadwiseSignInStore: ReadwiseSignInStore {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `Application Support/VoxCarrel/readwise-session.json` in the owner's Library.
    public static var standardURL: URL {
        FileAudibleKeyStore.standardURL.deletingLastPathComponent().appendingPathComponent("readwise-session.json")
    }

    public func load() -> ReadwiseSession? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ReadwiseSession.self, from: data)
    }

    public func save(_ session: ReadwiseSession) throws {
        let data = try JSONEncoder().encode(session)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Made private before anything is in it, then filled.
        remove()
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw ReadwiseTokenStoreError(status: -1) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Keys that are only remembered while the process runs.
public final class InMemoryReadwiseSignInStore: ReadwiseSignInStore, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: ReadwiseSession?

    public init() {}

    public func load() -> ReadwiseSession? { lock.withLock { kept } }
    public func save(_ session: ReadwiseSession) throws { lock.withLock { kept = session } }
    public func remove() { lock.withLock { kept = nil } }
}

/// A sign-in kept in one place that may still lie in another, from an earlier copy of
/// the app: as `MovingReadwiseTokenStore` does for the token.
public struct MovingReadwiseSignInStore: ReadwiseSignInStore {
    let new: any ReadwiseSignInStore
    let old: any ReadwiseSignInStore

    public init(to new: any ReadwiseSignInStore, from old: any ReadwiseSignInStore) {
        self.new = new
        self.old = old
    }

    public func load() -> ReadwiseSession? {
        if let kept = new.load() { return kept }
        guard let earlier = old.load() else { return nil }
        if (try? new.save(earlier)) != nil, new.load() != nil { old.remove() }
        return earlier
    }

    public func save(_ session: ReadwiseSession) throws {
        try new.save(session)
        old.remove()
    }

    public func remove() {
        new.remove()
        old.remove()
    }
}

public enum ReadwiseSignInStores {
    /// Where this build of the app keeps the keys: the Keychain when a developer's
    /// certificate signed it, a private file when none did.
    public static func standard() -> any ReadwiseSignInStore {
        let file = FileReadwiseSignInStore(url: FileReadwiseSignInStore.standardURL)
        return AudibleKeyStores.isSignedByADeveloper ? MovingReadwiseSignInStore(to: KeychainReadwiseSignInStore(), from: file) : file
    }
}
