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
/// and stays so, without another wait, until that first question comes back. Whoever
/// asks while a question is out and not yet overdue waits for that same answer. An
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
    /// Held to read or change what follows; told when a question comes back.
    private let lock = NSCondition()
    /// Drives with a question still out, by their folder under `/Volumes`, and when each
    /// question is overdue.
    private var waiting: [String: Date] = [:]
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
        if let overdue = waiting[drive] { return answerComes(from: drive, by: overdue) }
        if let last = answered[drive], now().timeIntervalSince(last) < trust {
            lock.unlock()
            return true
        }
        // By the Mac's own clock, as it is waited for, and not by `now`.
        let overdue = Date().addingTimeInterval(limit)
        waiting[drive] = overdue
        let thread = Thread { [self] in
            ask(path)
            lock.lock()
            waiting[drive] = nil
            answered[drive] = now()
            lock.broadcast()
            lock.unlock()
        }
        thread.name = "DriveProbe"
        thread.start()
        return answerComes(from: drive, by: overdue)
    }

    /// Waits for the question out to a drive, until it is overdue. The lock is held when
    /// this is called, and let go when it returns.
    private func answerComes(from drive: String, by overdue: Date) -> Bool {
        defer { lock.unlock() }
        // The same question, by when it is overdue: a later one is not waited for.
        while waiting[drive] == overdue {
            guard lock.wait(until: overdue) else { return waiting[drive] != overdue }
        }
        return true
    }
}
