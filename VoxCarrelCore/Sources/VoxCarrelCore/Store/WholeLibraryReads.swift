import Foundation

/// Counts the readings of the whole library (`LibraryStore.books(having:...)` and
/// `allFiles()`, each when not already read for the step) made while it is set: a
/// test's way of holding a step to a reading or two however many books it touches.
public final class WholeLibraryReads: @unchecked Sendable {
    @TaskLocal static var counter: WholeLibraryReads?

    private let lock = NSLock()
    private var made = 0

    public init() {}

    public var count: Int { lock.withLock { made } }

    func add() { lock.withLock { made += 1 } }

    /// How many readings of the whole library `work` makes.
    public static func counted(_ work: () throws -> Void) rethrows -> Int {
        let counter = WholeLibraryReads()
        try $counter.withValue(counter) { try work() }
        return counter.count
    }

    /// As `counted(_:)` for work that waits.
    public static func counted(_ work: () async throws -> Void) async rethrows -> Int {
        let counter = WholeLibraryReads()
        try await $counter.withValue(counter) { try await work() }
        return counter.count
    }
}
