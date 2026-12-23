import Foundation
import GRDB

/// What of a smart shelf is kept as one piece of text.
private struct ShelfRule: Codable {
    var matchesAll: Bool
    var conditions: [ShelfCondition]
}

extension LibraryStore {
    static func ruleText(of shelf: SmartShelf) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(ShelfRule(matchesAll: shelf.matchesAll, conditions: shelf.conditions))
        return String(decoding: data, as: UTF8.self)
    }

    private static func rule(in text: String) -> ShelfRule? {
        try? JSONDecoder().decode(ShelfRule.self, from: Data(text.utf8))
    }

    /// What the rules of the shelves become when what they name is called something else.
    /// A rule that cannot be read here is left as it is.
    ///
    /// `someKeepTheOldName`: not every book could be given the new name. A shelf that leaves
    /// the old one out then leaves both out; any other rule stays as it is.
    static func shelfRules(
        following renames: [ShelfRename], someKeepTheOldName: Bool = false, in db: Database
    ) throws -> [ShelfRuleChange] {
        guard !renames.isEmpty else { return [] }
        return try Row.fetchAll(db, sql: "SELECT id, name, rule FROM smartShelf ORDER BY id").compactMap { row in
            let before: String = row["rule"]
            guard let rule = rule(in: before) else { return nil }
            // All at once: a name one gives up may be the name another takes.
            let conditions = rule.conditions.flatMap { condition -> [ShelfCondition] in
                guard let followed = renames.lazy.map({ condition.following($0) }).first(where: { $0 != condition }) else {
                    return [condition]
                }
                guard someKeepTheOldName else { return [followed] }
                // Where any one rule is enough, a rule more would let more in.
                guard case .not = condition, rule.matchesAll || rule.conditions.count == 1 else { return [condition] }
                return [condition, followed]
            }
            guard conditions != rule.conditions else { return nil }
            let shelf = SmartShelf(
                name: row["name"], matchesAll: rule.matchesAll || conditions.count > rule.conditions.count, conditions: conditions)
            return ShelfRuleChange(shelfId: row["id"], before: before, after: try ruleText(of: shelf))
        }
    }

    /// The first smart shelf, by name, that leaves this genre out with an "is not" rule;
    /// nil when none does. A rule that cannot be read here is passed over.
    static func shelfLeavingOut(genre name: String, in db: Database) throws -> String? {
        for row in try Row.fetchAll(db, sql: "SELECT name, rule FROM smartShelf ORDER BY position, id") {
            guard let rule = rule(in: row["rule"]) else { continue }
            let leavesOut = rule.conditions.contains { condition in
                if case .not(.genre(let held)) = condition { GenreName.same(held, name) } else { false }
            }
            if leavesOut { return row["name"] }
        }
        return nil
    }

    func shelfRules(following renames: [ShelfRename], someKeepTheOldName: Bool = false) throws -> [ShelfRuleChange] {
        try dbQueue.read { try Self.shelfRules(following: renames, someKeepTheOldName: someKeepTheOldName, in: $0) }
    }

    /// Writes each rule where it still reads as it did. In a shelf the owner has changed
    /// since, only the conditions the change was about are written, and the rest is theirs.
    static func write(_ changes: [ShelfRuleChange], in db: Database) throws {
        for change in changes {
            guard let held = try String.fetchOne(db, sql: "SELECT rule FROM smartShelf WHERE id = ?", arguments: [change.shelfId]) else { continue }
            let text = held == change.before ? change.after : try changed(held, by: change)
            guard let text, text != held else { continue }
            try db.execute(sql: "UPDATE smartShelf SET rule = ? WHERE id = ?", arguments: [text, change.shelfId])
        }
    }

    /// The rule with the conditions of the change put as it puts them; nil when it has none.
    private static func changed(_ held: String, by change: ShelfRuleChange) throws -> String? {
        // A rule that gained conditions leaves out both names, and may go on doing so.
        guard let rule = rule(in: held), let before = self.rule(in: change.before), let after = self.rule(in: change.after),
              before.conditions.count == after.conditions.count
        else { return nil }
        var conditions: [ShelfCondition] = []
        for condition in rule.conditions {
            let put = zip(before.conditions, after.conditions).first { $0 == condition && $0 != $1 }?.1
            // What the shelf leaves out now may be the owner's own wish: both are left out.
            if let put, case .not = condition, rule.matchesAll { conditions += [condition, put] } else { conditions.append(put ?? condition) }
        }
        var seen = Set<ShelfCondition>()
        conditions = conditions.filter { seen.insert($0).inserted }
        return try ruleText(of: SmartShelf(name: "", matchesAll: rule.matchesAll, conditions: conditions))
    }

    func write(_ changes: [ShelfRuleChange]) throws {
        try dbQueue.write { try Self.write(changes, in: $0) }
    }

    /// The library's smart shelves in their order. A shelf whose conditions this code
    /// cannot read (one made by a later version) is given with none, so that it is
    /// still listed and holds nothing.
    public func smartShelves() throws -> [SmartShelf] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, rule FROM smartShelf ORDER BY position, id").map { row in
                let text: String = row["rule"]
                let rule = Self.rule(in: text)
                var shelf = SmartShelf(
                    id: row["id"], name: row["name"], matchesAll: rule?.matchesAll ?? true,
                    conditions: rule?.conditions ?? [])
                shelf.isUnreadable = rule == nil
                return shelf
            }
        }
    }

    /// Stores a shelf: a new one (no id) goes last; one with an id replaces what was
    /// stored under it. Returns the shelf as stored.
    ///
    /// - Throws: `LibraryError.invalidDetails` when what is stored was made by a later
    ///   version and cannot be read here: saving would lose it.
    @discardableResult
    public func save(_ shelf: SmartShelf) throws -> SmartShelf {
        try dbQueue.write { db in
            let rule = try Self.ruleText(of: shelf)
            var stored = shelf
            if let id = shelf.id, let held = try String.fetchOne(db, sql: "SELECT rule FROM smartShelf WHERE id = ?", arguments: [id]) {
                guard Self.rule(in: held) != nil else {
                    throw LibraryError.invalidDetails(
                        "“\(shelf.name)” was made with a later version of VoxCarrel, and its rules cannot be read here. Change it there.")
                }
                try db.execute(sql: "UPDATE smartShelf SET name = ?, rule = ? WHERE id = ?", arguments: [shelf.name, rule, id])
            } else {
                let last = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) FROM smartShelf") ?? -1
                try db.execute(
                    sql: "INSERT INTO smartShelf (name, rule, position) VALUES (?, ?, ?)",
                    arguments: [shelf.name, rule, last + 1])
                stored.id = db.lastInsertedRowID
            }
            return stored
        }
    }

    public func deleteSmartShelf(id: Int64) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM smartShelf WHERE id = ?", arguments: [id]) }
    }

    /// The books put on the Up Next list by hand, in the order they were put there.
    /// One that is no longer in the library is not given.
    public func upNextIds() throws -> [Int64] {
        let scope = BookScope.sql
        return try dbQueue.read { db in
            try Int64.fetchAll(
                db, sql: "SELECT bookId FROM upNext WHERE bookId IN (SELECT id FROM book WHERE 1\(scope)) ORDER BY position, bookId")
        }
    }

    /// Puts books at the end of the Up Next list, in the order given. One that is on
    /// it already keeps its place.
    public func addToUpNext(_ ids: [Int64]) throws {
        try dbQueue.write { db in
            var last = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) FROM upNext") ?? -1
            for id in ids {
                guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book WHERE id = ?", arguments: [id]) == 1,
                      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM upNext WHERE bookId = ?", arguments: [id]) == 0
                else { continue }
                last += 1
                try db.execute(sql: "INSERT INTO upNext (bookId, position) VALUES (?, ?)", arguments: [id, last])
            }
        }
    }

    public func removeFromUpNext(_ ids: [Int64]) throws {
        try dbQueue.write { db in
            for id in ids { try db.execute(sql: "DELETE FROM upNext WHERE bookId = ?", arguments: [id]) }
        }
    }
}
