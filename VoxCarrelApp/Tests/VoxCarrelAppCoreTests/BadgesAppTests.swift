import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Quill, the badges and the book goal, in the app: worked out after every change, each
/// person's own, a new one said once.
@MainActor
@Suite struct BadgesAppTests {
    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func titles(_ h: Harness) -> [String] {
        h.model.rows.map(\.book.title)
    }

    @Test func theFirstWorkingOutIsQuiet() async throws {
        let h = try await Harness.demo()
        try h.store().addReading(toBook: try h.id(titles(h)[0]), on: noon(2026, 3, 1), basis: .byHand, for: nil)
        await h.model.reloadAll()
        #expect(h.model.newBadges == nil)
        #expect(try h.store().announcedBadges(for: .owner)?.contains(.firstBook) == true)
        #expect(h.model.badgeCountText == "\(h.model.earnedBadgeCount) of 11")
        #expect(h.model.earnedBadgeCount >= 1)
    }

    @Test func aBadgeEarnedLaterIsSaidOnce() async throws {
        let h = try await Harness.demo()
        let amy = try h.store().addPatron(named: "Amy").id
        await h.model.reloadAll()
        #expect(h.model.newBadges == nil)

        // Amy finishes her first book.
        try h.store().addReading(toBook: try h.id(titles(h)[0]), on: noon(2026, 3, 1), basis: .byHand, for: amy)
        await h.model.reloadAll()
        let notice = try #require(h.model.newBadges)
        #expect(notice.badges == [.firstBook])
        #expect(notice.who == .patron(amy))
        #expect(notice.message == "New badge for Amy: First Book.")

        h.model.dismissNewBadges()
        await h.model.reloadAll()
        #expect(h.model.newBadges == nil)
    }

    @Test func aBadgeLostAndEarnedAgainIsSaidAgain() async throws {
        let h = try await Harness.demo()
        let book = try h.id(titles(h)[0])
        let year = Calendar.current.component(.year, from: .now)
        try h.store().addReading(toBook: book, on: noon(year, 1, 5), basis: .byHand, for: nil)
        await h.model.statistics.reload()
        await h.model.reloadAll()
        let done = h.model.statistics.booksThisYear
        // A goal of this year's count is met at once; one more takes it away again.
        await h.model.statistics.setGoal(books: done)
        #expect(h.model.newBadges?.badges.contains(.goalMet) == true)
        h.model.dismissNewBadges()
        await h.model.statistics.setGoal(books: done + 1)
        #expect(try h.store().announcedBadges(for: .owner)?.contains(.goalMet) == false)
        try h.store().addReading(toBook: try h.id(titles(h)[1]), on: noon(year, 1, 6), basis: .byHand, for: nil)
        await h.model.reloadAll()
        #expect(h.model.newBadges?.badges == [.goalMet])
    }

    @Test func theNoticeWordsTheOwnersAndSeveral() {
        #expect(BadgeText.notice([.firstBook], name: nil) == "New badge: First Book.")
        #expect(BadgeText.notice([.firstBook, .tenBooks, .goalMet], name: "Amy")
            == "New badges for Amy: First Book, Ten Books and Goal Met.")
    }

    @Test func quillSaysHowManyAndWhatTheGoalNeeds() {
        #expect(BadgeText.summary(earned: 0, booksToGoal: nil) == "No badges yet. The first comes with the first book finished.")
        #expect(BadgeText.summary(earned: 5, booksToGoal: 10) == "5 badges so far. 10 more books this year meets the goal.")
        #expect(BadgeText.summary(earned: 1, booksToGoal: 1) == "One badge so far. 1 more book this year meets the goal.")
        #expect(BadgeText.summary(earned: 2, booksToGoal: 0) == "2 badges so far. This year's goal is met.")
    }

    @Test func theGoalLineSaysBookForOne() {
        #expect(BadgeText.goalLine(done: 14, goal: 24, year: 2026) == "14 of 24 books in 2026")
        #expect(BadgeText.goalLine(done: 3, goal: 1, year: 2026) == "3 of 1 book in 2026")
    }

    @Test func theGoalIsSetForThePersonShownFromThisYear() async throws {
        let h = try await Harness.demo()
        let stats = h.model.statistics
        await stats.reload()
        #expect(stats.goal == nil)
        await stats.setGoal(books: 24)
        let year = Calendar.current.component(.year, from: .now)
        #expect(stats.goal == ReadingGoal(books: 24, since: year))
        #expect(try h.store().readingGoal(for: .owner) == ReadingGoal(books: 24, since: year))
        // Changing the number keeps the year it was first set.
        try h.store().setReadingGoal(ReadingGoal(books: 24, since: 2020), for: .owner)
        await stats.reload()
        await stats.setGoal(books: 30)
        #expect(stats.goal == ReadingGoal(books: 30, since: 2020))
        await stats.setGoal(books: nil)
        #expect(stats.goal == nil)
    }

    @Test func theCardFollowsThePersonAndTheYear() async throws {
        let h = try await Harness.demo()
        let amy = try h.store().addPatron(named: "Amy").id
        try h.store().addReading(toBook: try h.id(titles(h)[0]), on: noon(2031, 1, 1), basis: .byHand, for: amy)
        let stats = h.model.statistics
        await stats.reload()
        stats.who = .patron(amy)
        stats.year = 2031
        #expect(stats.badges[.firstBook] != nil)
        #expect(stats.badges[.newYear] != nil)
        #expect(stats.fact.isEmpty == false)
        stats.who = .everyone
        // Everyone together has the fact and no badges of their own.
        #expect(stats.badges.isEmpty)
        #expect(stats.showsBadges == false)
    }

    @Test func badgesIsAPlaceOfTheSidebarAfterStatistics() async throws {
        let h = try await Harness.demo()
        h.model.setInSidebar(.badges, false)
        #expect(h.model.readingEntries == [.statistics])
        #expect(SidebarItem.choices.suffix(2) == [.statistics, .badges])
        #expect(SidebarItem.badges.showsNoBookRows)
    }
}
