import Darwin
import Foundation
import SystemConfiguration

// What Send to Phone asks of the system: keeping the Mac awake, and the addresses the
// Mac has on the local network. Each is behind a protocol; tests give fakes.

// MARK: - Staying awake

/// PH25: keeps the Mac from going to sleep while a book is on its way to the phone.
public protocol SleepGuarding: AnyObject, Sendable {
    /// From now the Mac does not sleep for being idle. Asked again before `end`, it changes nothing.
    @MainActor func begin(reason: String)
    /// The Mac may sleep again. Safe to call when nothing was begun.
    @MainActor func end()
}

/// Asks the system not to sleep for being idle. The display may still sleep, and closing
/// the lid still puts the Mac to sleep. Releasing the guard ends what it began.
public final class SystemSleepGuard: SleepGuarding, @unchecked Sendable {
    private let lock = NSLock()
    private var activity: NSObjectProtocol?

    public init() {}

    deinit {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }

    @MainActor public func begin(reason: String) {
        lock.withLock {
            guard activity == nil else { return }
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: reason)
        }
    }

    @MainActor public func end() {
        let ended = lock.withLock { () -> NSObjectProtocol? in
            let ended = activity
            activity = nil
            return ended
        }
        if let ended { ProcessInfo.processInfo.endActivity(ended) }
    }
}

// MARK: - The network

/// The local network as Send to Phone needs to know it.
public protocol LocalNetworkReading: AnyObject, Sendable {
    /// This Mac's addresses that a phone on the same network can reach; empty when it has none.
    @MainActor func addresses() -> [String]
}

/// Reads the network from the system. Nothing here asks the owner for a permission.
public final class SystemLocalNetwork: LocalNetworkReading, Sendable {
    public init() {}

    @MainActor public func addresses() -> [String] {
        LocalAddress.current()
    }
}

/// The Mac's main network connection, as the system's own network settings state it.
enum DefaultRoute {
    /// The IPv4 router of the main connection, and the name of the interface it is
    /// reached through ("en0") when the system gives one. Nil when there is no router.
    static func current() -> (router: String, interface: String?)? {
        guard let store = SCDynamicStoreCreate(nil, "VoxCarrel" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let router = global["Router"] as? String, !router.isEmpty
        else { return nil }
        return (router, (global["PrimaryInterface"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}
