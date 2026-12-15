import Foundation
import VoxCarrelCore

/// What the badges say in the window.
public enum BadgeText {
    /// "New badge: First Book." for the owner; "New badges for Amy: First Book and Ten
    /// Books." for someone else.
    public static func notice(_ badges: [Badge], name: String?) -> String {
        let names = badges.map(\.name)
        let list = names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
        let what = badges.count == 1 ? "New badge" : "New badges"
        return name.map { "\(what) for \($0): \(list)." } ?? "\(what): \(list)."
    }

    /// What Quill says on the Badges page: how many so far, then what the goal still
    /// needs this year, when there is a goal.
    public static func summary(earned: Int, booksToGoal: Int?) -> String {
        var text = earned == 0 ? "No badges yet. The first comes with the first book finished."
            : earned == 1 ? "One badge so far." : "\(earned) badges so far."
        if let books = booksToGoal {
            text += books == 0 ? " This year's goal is met."
                : " \(books) more \(books == 1 ? "book" : "books") this year meets the goal."
        }
        return text
    }

    /// "14 of 24 books in 2026", "1 of 1 book in 2026".
    public static func goalLine(done: Int, goal: Int, year: Int) -> String {
        "\(done) of \(goal) \(goal == 1 ? "book" : "books") in \(String(year))"
    }

    /// "5 of 9", beside Badges in the sidebar.
    public static func count(_ earned: Int) -> String { "\(earned) of \(Badge.allCases.count)" }
}

/// Badges someone has just earned, to say once.
public struct NewBadges: Equatable, Sendable {
    public var who: ReadingsOf
    /// The person's name; nil for the owner.
    public var name: String?
    public var badges: [Badge]

    public var message: String { BadgeText.notice(badges, name: name) }
}

extension AppModel {
    public var badgeCountText: String { BadgeText.count(earnedBadgeCount) }

    public func dismissNewBadges() { newBadges = nil }

    /// Opens the Badges page of whoever earned the badges said, and puts the strip away.
    public func showNewBadges() {
        if let who = newBadges?.who { statistics.who = who }
        newBadges = nil
        sidebarSelection = .badges
    }

    /// Works out everyone's badges after a change, and says those newly earned. The first
    /// time a person's badges are worked out they are kept quietly, so that a library
    /// brought in or opened for the first time does not announce them all.
    func checkBadges() async {
        guard let worker, let (read, announced) = try? await worker.badgeRead() else { return }
        let calendar = Calendar.current
        var said: [NewBadges] = []
        let people = [ReadingsOf.owner] + read.patrons.filter { !$0.isOwner }.map(\.readingsOf)
        for who in people {
            let earned = Set(Badges.earned(
                readings: read.readings, books: read.books, audioBookIds: read.audioBookIds,
                markDates: read.markDates[who] ?? [], goal: read.goals[who], of: who, calendar: calendar).keys)
            if who == .owner { earnedBadgeCount = earned.count }
            guard let before = announced[who] else {
                try? await worker.setAnnouncedBadges(earned, for: who)
                continue
            }
            let new = earned.subtracting(before)
            // A badge no longer held (Goal Met under a higher goal, a reading taken away) is
            // forgotten, so that it is said again when earned again.
            if earned != before { try? await worker.setAnnouncedBadges(earned, for: who) }
            guard !new.isEmpty else { continue }
            let name = read.patrons.first { !$0.isOwner && $0.readingsOf == who }?.name
            said.append(NewBadges(who: who, name: name, badges: Badge.allCases.filter(new.contains)))
        }
        // One strip at a time: the latest person's, the owner's first when both.
        if let first = said.first { newBadges = first }
    }
}
