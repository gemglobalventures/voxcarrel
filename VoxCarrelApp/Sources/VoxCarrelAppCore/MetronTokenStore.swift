import Foundation
import Security

/// Where the owner's Metron token is kept: as their Readwise token is, in the Mac's
/// Keychain, or in a private file for a build no developer signed. It is a token in
/// the same sense, so it is kept behind the same few calls (`ReadwiseTokenStore`).
///
/// The token is never written anywhere else: not to the preferences, not to a log.
public struct KeychainMetronTokenStore: ReadwiseTokenStore {
    public init() {}

    static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.voxcarrel.VoxCarrel.metron",
            kSecAttrAccount as String: "token",
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func load() -> String? {
        var query = Self.item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)?.trimmedOrNil
    }

    public func save(_ token: String) throws {
        remove()
        var adding = Self.item
        adding[kSecValueData as String] = Data(token.utf8)
        adding[kSecAttrLabel as String] = "VoxCarrel Metron token"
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

public enum MetronTokenStores {
    /// `Application Support/VoxCarrel/metron-token` in the owner's Library.
    static var fileURL: URL {
        FileAudibleKeyStore.standardURL.deletingLastPathComponent().appendingPathComponent("metron-token")
    }

    /// Where this build of the app keeps the token: the Keychain when a developer's
    /// certificate signed it, a private file when none did.
    public static func standard() -> any ReadwiseTokenStore {
        AudibleKeyStores.isSignedByADeveloper ? KeychainMetronTokenStore() : FileReadwiseTokenStore(url: fileURL)
    }
}
