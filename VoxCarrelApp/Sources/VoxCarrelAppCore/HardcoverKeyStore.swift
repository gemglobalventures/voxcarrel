import Foundation
import Network
import Security
import VoxCarrelCore

/// Where the keys of a sign-in to Hardcover are kept. The app's own is the Mac's
/// Keychain, or a private file for a build no developer signed; a model that is told
/// nothing only remembers them, which is what tests have.
///
/// The keys are never written anywhere else: not to the preferences, not to a log.
public protocol HardcoverKeyStore: Sendable {
    func load() -> HardcoverSession?
    /// Keeps the sign-in, in place of any kept before.
    func save(_ session: HardcoverSession) throws
    func remove()
}

/// The keys could not be kept.
public struct HardcoverKeyStoreError: Error, Equatable {
    /// The Keychain's own number for why; -1 for a file that could not be made.
    public var status: Int32
}

/// The keys as one item of the Mac's Keychain: readable only while the Mac is unlocked,
/// kept on this Mac alone, and never synchronised to iCloud.
public struct KeychainHardcoverKeyStore: HardcoverKeyStore {
    public init() {}

    static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.voxcarrel.VoxCarrel.hardcover",
            kSecAttrAccount as String: "session",
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func load() -> HardcoverSession? {
        var query = Self.item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data
        else { return nil }
        return try? JSONDecoder().decode(HardcoverSession.self, from: data)
    }

    public func save(_ session: HardcoverSession) throws {
        let data = try JSONEncoder().encode(session)
        remove()
        var adding = Self.item
        adding[kSecValueData as String] = data
        adding[kSecAttrLabel as String] = "VoxCarrel Hardcover sign-in"
        adding[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(adding as CFDictionary, nil)
        if status == errSecParam {
            // A keychain that does not take that attribute keeps its items on this Mac anyway.
            adding[kSecAttrAccessible as String] = nil
            status = SecItemAdd(adding as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw HardcoverKeyStoreError(status: status) }
    }

    public func remove() {
        SecItemDelete(Self.item as CFDictionary)
    }
}

/// The keys as one file that only the owner's account on this Mac can read: for a build
/// of the app that no developer's certificate has signed.
public struct FileHardcoverKeyStore: HardcoverKeyStore {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `Application Support/VoxCarrel/hardcover-session.json` in the owner's Library.
    public static var standardURL: URL {
        FileAudibleKeyStore.standardURL.deletingLastPathComponent().appendingPathComponent("hardcover-session.json")
    }

    public func load() -> HardcoverSession? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(HardcoverSession.self, from: data)
    }

    public func save(_ session: HardcoverSession) throws {
        let data = try JSONEncoder().encode(session)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Made private before anything is in it, then filled.
        remove()
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw HardcoverKeyStoreError(status: -1) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Keys that are only remembered while the process runs.
public final class InMemoryHardcoverKeyStore: HardcoverKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: HardcoverSession?

    public init() {}

    public func load() -> HardcoverSession? { lock.withLock { kept } }
    public func save(_ session: HardcoverSession) throws { lock.withLock { kept = session } }
    public func remove() { lock.withLock { kept = nil } }
}

public enum HardcoverKeyStores {
    /// Where this build of the app keeps the keys: the Keychain when a developer's
    /// certificate signed it, a private file when none did.
    public static func standard() -> any HardcoverKeyStore {
        let file = FileHardcoverKeyStore(url: FileHardcoverKeyStore.standardURL)
        return AudibleKeyStores.isSignedByADeveloper ? MovingHardcoverKeyStore(to: KeychainHardcoverKeyStore(), from: file) : file
    }
}

/// A sign-in kept in one place that may still lie in another, from an earlier copy of
/// the app: as `MovingAudibleKeyStore` does for the Audible link.
public struct MovingHardcoverKeyStore: HardcoverKeyStore {
    let new: any HardcoverKeyStore
    let old: any HardcoverKeyStore

    public init(to new: any HardcoverKeyStore, from old: any HardcoverKeyStore) {
        self.new = new
        self.old = old
    }

    public func load() -> HardcoverSession? {
        if let kept = new.load() { return kept }
        guard let earlier = old.load() else { return nil }
        if (try? new.save(earlier)) != nil, new.load() == earlier { old.remove() }
        return earlier
    }

    public func save(_ session: HardcoverSession) throws {
        try new.save(session)
        old.remove()
    }

    public func remove() {
        new.remove()
        old.remove()
    }
}

/// Waiting on this Mac for the owner to come back from the page they sign in on, Hardcover's or Readwise's.
public protocol HardcoverReturning: Sendable {
    /// Begins listening, on this Mac alone, and says on which port.
    func start() async throws -> Int
    /// The address the owner's browser came back to; nil when the waiting was stopped first.
    func returned() async -> URL?
    func stop()
}

/// The listener that really listens: on the loopback address, on a port the system
/// chooses, for one request to the path the service sends the owner back to. The browser
/// is shown a line saying the tab can be closed; nothing else is ever served.
public final class LoopbackReturn: HardcoverReturning, @unchecked Sendable {
    private let lock = NSLock()
    private var listener: NWListener?
    private var port = 0
    private var arrived: URL?
    private var stopped = false
    private var waiting: CheckedContinuation<URL?, Never>?
    private let queue = DispatchQueue(label: "app.voxcarrel.hardcover.return")

    private let path: String

    public init(path: String = HardcoverLink.returnPath) {
        self.path = path
    }

    public func start() async throws -> Int {
        let parameters = NWParameters.tcp
        // This Mac only: never another machine on the network.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.includePeerToPeer = false
        parameters.acceptLocalOnly = true
        guard let listener = try? NWListener(using: parameters) else { throw HardcoverError.notReachable }
        lock.withLock {
            self.listener = listener
            arrived = nil
            stopped = false
        }
        listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
        let chosen: Int = await withCheckedContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { continuation.resume(returning: Int(listener.port?.rawValue ?? 0)) }
                case .failed, .cancelled: if once.first() { continuation.resume(returning: 0) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard chosen != 0 else {
            stop()
            throw HardcoverError.notReachable
        }
        lock.withLock { port = chosen }
        return chosen
    }

    private func take(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            // "GET /hardcover/callback?code=…&state=… HTTP/1.1"
            let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first.map(String.init) ?? ""
            let parts = line.split(separator: " ")
            let target = parts.count >= 2 && parts[0] == "GET" ? String(parts[1]) : ""
            let port = self.lock.withLock { self.port }
            let url = URL(string: "http://127.0.0.1:\(port)\(target)")
            let isReturn = url?.path == self.path
            let page = isReturn
                ? "<!doctype html><meta charset=\"utf-8\"><title>VoxCarrel</title><body style=\"font: 16px -apple-system, sans-serif; margin: 3em\">You can close this tab and go back to VoxCarrel.</body>"
                : ""
            let head = "HTTP/1.1 \(isReturn ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Content-Length: \(page.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data((head + page).utf8), completion: .contentProcessed { _ in connection.cancel() })
            if isReturn, let url { self.finish(url) }
        }
    }

    private func finish(_ url: URL?) {
        let (continuation, listener) = lock.withLock { () -> (CheckedContinuation<URL?, Never>?, NWListener?) in
            if url != nil, arrived == nil { arrived = url }
            if url == nil { stopped = true }
            defer { waiting = nil }
            let ended = self.listener
            self.listener = nil
            return (waiting, ended)
        }
        listener?.cancel()
        continuation?.resume(returning: url)
    }

    public func returned() async -> URL? {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> (Bool, URL?) in
                if arrived != nil || stopped { return (true, arrived) }
                waiting = continuation
                return (false, nil)
            }
            if ready.0 { continuation.resume(returning: ready.1) }
        }
    }

    public func stop() {
        finish(nil)
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }
}
