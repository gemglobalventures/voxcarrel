import Foundation
import Testing

@testable import VoxCarrelCore

/// The time spent with books, by month of a year and by year.
@Suite struct TimeSpentTests {
    private let calendar = Calendar.current

    private func at(_ y: Int, _ m: Int, _ d: Int, hour: Int = 20, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour, minute: minute))!
    }

    private func session(_ start: Date, hours: Double) -> ReadingSession {
        ReadingSession(
            source: "Readwise", sourceId: UUID().uuidString, bookId: 1, start: start, end: start.addingTimeInterval(hours * 3600),
            seconds: Int(hours * 3600))
    }

    @Test func aYearIsShownMonthByMonth() {
        let all = [session(at(2026, 10, 3), hours: 3), session(at(2026, 12, 1), hours: 4), session(at(2026, 12, 9), hours: 5)]
        let spent = TimeSpent.make(year: 2026, sessions: all)
        #expect(spent.seconds == 12 * 3600 && spent.sessions == 3)
        #expect(spent.bars.map(\.key) == Array(1...12))
        #expect(spent.bars.map { $0.seconds / 3600 } == [0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 9])
        // They begin part of the way through this year, so the empty months before say nothing.
        #expect(spent.beginsIn == 10)
    }

    @Test func aLaterYearDoesNotSayWhenSessionsBegan() {
        let all = [session(at(2025, 10, 3), hours: 3), session(at(2026, 2, 1), hours: 4)]
        #expect(TimeSpent.make(year: 2026, sessions: all).beginsIn == nil)
        #expect(TimeSpent.make(year: 2026, sessions: [session(at(2026, 1, 1), hours: 1)]).beginsIn == nil)
        #expect(TimeSpent.make(year: 2024, sessions: all).sessions == 0)
    }

    @Test func allTimeIsShownYearByYearWithNoYearLeftOut() {
        let all = [session(at(2024, 10, 3), hours: 3), session(at(2026, 2, 1), hours: 4)]
        let spent = TimeSpent.make(year: nil, sessions: all)
        #expect(spent.bars.map(\.key) == [2024, 2025, 2026] && spent.bars.map { $0.seconds / 3600 } == [3, 0, 4])
        #expect(TimeSpent.make(year: nil, sessions: []).bars.isEmpty)
    }

    @Test func aSessionAcrossMidnightIsOfTheDayItBegan() {
        let spent = TimeSpent.make(year: 2026, sessions: [session(at(2026, 12, 31, hour: 23, minute: 30), hours: 2)])
        #expect(spent.bars.last?.seconds == 7200)
        #expect(TimeSpent.make(year: 2027, sessions: [session(at(2026, 12, 31, hour: 23, minute: 30), hours: 2)]).sessions == 0)
    }

    @Test func itIsSaidInHoursAndMinutes() {
        #expect(TimeSpent.text(seconds: 27_600) == "7 h 40 min" && TimeSpent.text(seconds: 7200) == "2 h")
        #expect(TimeSpent.text(seconds: 2400) == "40 min" && TimeSpent.text(seconds: 20) == "under a minute")
    }
}
