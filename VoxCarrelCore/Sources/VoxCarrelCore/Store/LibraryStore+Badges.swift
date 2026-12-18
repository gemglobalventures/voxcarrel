import Foundation
import GRDB

/// What badges and goals keep in the library: each person's goal, and which of their
/// badges have been announced. The badges themselves are worked out, never stored.
extension LibraryStore {
    /// The setting name for `who`'s thing called `name`; nil for everyone together, who
    /// has none.
    private static func badgeKey(_ name: String, _ who: ReadingsOf) -> String? {
        switch who {
        case .owner: "\(name).owner"
        case .patron(let id): "\(name).\(id)"
        case .everyone: nil
        }
    }

    private func setting(_ key: String) throws -> String? {
        try dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM librarySetting WHERE key = ?", arguments: [key])
        }
    }

    private func setSetting(_ key: String, _ value: String?) throws {
        try dbQueue.write { db in
            if let value {
                try db.execute(
                    sql: "INSERT INTO librarySetting (key, value) VALUES (?, ?) "
                        + "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM librarySetting WHERE key = ?", arguments: [key])
            }
        }
    }

    public func readingGoal(for who: ReadingsOf) throws -> ReadingGoal? {
        guard let key = Self.badgeKey("readingGoal", who), let text = try setting(key) else { return nil }
        return try? JSONDecoder().decode(ReadingGoal.self, from: Data(text.utf8))
    }

    /// Sets `who`'s goal; nil takes it away. Nothing for everyone together.
    public func setReadingGoal(_ goal: ReadingGoal?, for who: ReadingsOf) throws {
        guard let key = Self.badgeKey("readingGoal", who) else { return }
        let text = try goal.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try setSetting(key, text)
    }

    /// The badges of `who` already announced, or kept quietly; nil before their badges
    /// were first worked out.
    public func announcedBadges(for who: ReadingsOf) throws -> Set<Badge>? {
        guard let key = Self.badgeKey("announcedBadges", who), let text = try setting(key) else { return nil }
        return Set(text.split(separator: ",").compactMap { Badge(rawValue: String($0)) })
    }

    public func setAnnouncedBadges(_ badges: Set<Badge>, for who: ReadingsOf) throws {
        guard let key = Self.badgeKey("announcedBadges", who) else { return }
        try setSetting(key, Badge.allCases.filter(badges.contains).map(\.rawValue).joined(separator: ","))
    }

    /// When each of `who`'s marks was made, nil when not known: the library's highlights
    /// for the owner, a person's own marks for them.
    public func markDates(for who: ReadingsOf) throws -> [Date?] {
        try dbQueue.read { db in
            switch who {
            case .owner:
                return try Row.fetchAll(db, sql: "SELECT madeAt FROM highlight").map { $0["madeAt"] as Date? }
            case .patron(let id):
                return try Row.fetchAll(db, sql: "SELECT madeAt FROM patronMark WHERE patronId = ?", arguments: [id])
                    .map { $0["madeAt"] as Date? }
            case .everyone:
                return try Row.fetchAll(db, sql: "SELECT madeAt FROM highlight UNION ALL SELECT madeAt FROM patronMark")
                    .map { $0["madeAt"] as Date? }
            }
        }
    }
}
