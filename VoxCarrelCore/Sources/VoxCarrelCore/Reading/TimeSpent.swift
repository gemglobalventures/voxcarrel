import Foundation

/// The hours sat with books in a year, month by month, or in all time, year by year.
/// Not the hours of finished books, which are the books' lengths: the two are never added.
public struct TimeSpent: Equatable, Sendable {
    public struct Bar: Equatable, Sendable {
        /// The month, 1 to 12, or the year.
        public var key: Int
        public var seconds: Int
    }

    /// The year these are of; nil for all time.
    public var year: Int?
    public var seconds = 0
    public var sessions = 0
    public var bars: [Bar] = []
    /// The month the first session of all fell in, when that is in this year and not its
    /// first: the months before are empty because nothing was kept yet.
    public var beginsIn: Int?

    /// A session counts where it began, whole.
    public static func make(year: Int?, sessions: [ReadingSession], calendar: Calendar = .current) -> TimeSpent {
        var spent = TimeSpent(year: year)
        var byKey: [Int: Int] = [:]
        for session in sessions {
            let parts = calendar.dateComponents([.year, .month], from: session.start)
            guard let its = parts.year, let month = parts.month, year == nil || its == year else { continue }
            spent.seconds += session.seconds
            spent.sessions += 1
            byKey[year == nil ? its : month, default: 0] += session.seconds
        }
        let keys: ClosedRange<Int>? = year != nil ? 1...12 : byKey.keys.min().flatMap { first in byKey.keys.max().map { first...$0 } }
        spent.bars = keys.map { $0.map { Bar(key: $0, seconds: byKey[$0] ?? 0) } } ?? []
        if let year, let first = sessions.map(\.start).min() {
            let parts = calendar.dateComponents([.year, .month], from: first)
            if parts.year == year, let month = parts.month, month > 1 { spent.beginsIn = month }
        }
        return spent
    }

    /// The years that have a session, newest first.
    public static func years(in sessions: [ReadingSession], calendar: Calendar = .current) -> [Int] {
        Set(sessions.map { calendar.component(.year, from: $0.start) }).sorted(by: >)
    }

    /// "7 h 40 min", "40 min", "under a minute".
    public static func text(seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes == 0 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
