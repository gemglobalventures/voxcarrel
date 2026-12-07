import Foundation

/// Finds out, without waiting long, whether the drive a file is on answers.
///
/// A network drive that was switched off while it was mounted stays mounted for a
/// minute or so, and in that time every question about a file on it waits: one
/// `fileExists` can hold its thread until the system gives the drive up. A library
/// with hundreds of files there would wait that out before showing anything.
///
/// So the first question about a drive is asked on a thread of its own, and waited for
/// only `limit` seconds. A drive that has not answered by then is taken to be away,
/// and stays so, without another wait, until that first question comes back. An
/// answer is believed for `trust` seconds before the drive is asked again.
///
/// Only drives under `/Volumes` are asked this way: this Mac's own disk always answers.
public final class DriveProbe: @unchecked Sendable {
    /// The one the app uses.
    public static let shared = DriveProbe()

    private let limit: TimeInterval
    private let trust: TimeInterval
    private let ask: @Sendable (String) -> Void
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// Drives with a question still out, by their folder under `/Volumes`.
    private var waiting: Set<String> = []
    /// When each drive last answered.
    private var answered: [String: Date] = [:]

    /// - Parameters:
    ///   - limit: How long a drive is given to answer.
    ///   - trust: How long an answer is believed.
    ///   - ask: The question put to the drive, about the path given. What it finds
    ///     does not matter, only that it comes back. A test seam.
    ///   - now: The time. A test seam.
    public init(
        limit: TimeInterval = 2, trust: TimeInterval = 5,
        ask: @escaping @Sendable (String) -> Void = { path in
            var info = stat()
            _ = lstat(path, &info)
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.limit = limit
        self.trust = trust
        self.ask = ask
        self.now = now
    }

    /// The folder of the drive a path is on, when it is under `/Volumes`; nil for a
    /// path on this Mac's own disk.
    public static func drive(of path: String) -> String? {
        let parts = (path as NSString).standardizingPath.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return "/Volumes/" + parts[1]
    }

    /// Whether a question about this file would come back promptly. False while its
    /// drive has a question out that has not been answered.
    public func answers(_ url: URL) -> Bool {
        answers(path: url.path)
    }

    /// As `answers(_:)`, for a path.
    public func answers(path: String) -> Bool {
        guard let drive = Self.drive(of: path) else { return true }
        lock.lock()
        if waiting.contains(drive) {
            lock.unlock()
            return false
        }
        if let last = answered[drive], now().timeIntervalSince(last) < trust {
            lock.unlock()
            return true
        }
        waiting.insert(drive)
        lock.unlock()

        let came = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            ask(path)
            lock.lock()
            waiting.remove(drive)
            answered[drive] = now()
            lock.unlock()
            came.signal()
        }
        thread.name = "DriveProbe"
        thread.start()
        return came.wait(timeout: .now() + limit) == .success
    }
}
