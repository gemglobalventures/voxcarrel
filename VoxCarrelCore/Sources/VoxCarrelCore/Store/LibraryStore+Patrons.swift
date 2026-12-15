import Foundation
import GRDB

/// What a person is offered of the library.
public enum PatronOffer: Equatable, Sendable {
    case everything
    /// Only the books in these collections and on these smart shelves (their ids).
    case lists(collections: Set<Int64>, shelves: Set<Int64>)

    public var isLimited: Bool {
        if case .lists = self { return true }
        return false
    }
}

/// Someone who reads from the library: the owner, or another person.
public struct Patron: Equatable, Identifiable, Sendable {
    public var id: Int64
    public var name: String
    public var isOwner: Bool
    public var isRemoved: Bool
    /// Always `.everything` for the owner, whatever is stored.
    public var offer: PatronOffer

    /// The id a reading or line of theirs carries: nil for the owner, whose carry none.
    public var idUnlessOwner: Int64? { isOwner ? nil : id }

    /// Their readings, as the figures pick them.
    public var readingsOf: ReadingsOf { idUnlessOwner.map(ReadingsOf.patron) ?? .owner }
}

extension PatronOffer {
    private struct Stored: Codable {
        var collections: [Int64]
        var shelves: [Int64]
    }

    /// Null means every book; text that cannot be read means nothing.
    init(stored text: String?) {
        guard let text else {
            self = .everything
            return
        }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: Data(text.utf8)) else {
            self = .lists(collections: [], shelves: [])
            return
        }
        self = .lists(collections: Set(stored.collections), shelves: Set(stored.shelves))
    }

    var stored: String? {
        guard case .lists(let collections, let shelves) = self else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(Stored(collections: collections.sorted(), shelves: shelves.sorted()))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

extension LibraryStore {
    public static let ownerName = "Me"

    private static let patronColumns = "id, name, isOwner, isRemoved, offer"

    private static func patron(_ row: Row) -> Patron {
        let isOwner: Bool = row["isOwner"]
        return Patron(
            id: row["id"], name: row["name"], isOwner: isOwner, isRemoved: row["isRemoved"],
            offer: isOwner ? .everything : PatronOffer(stored: row["offer"]))
    }

    /// The people of the library, the owner first and the rest by name without regard to case.
    public func patrons(includingRemoved: Bool = false) throws -> [Patron] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.patronColumns) FROM patron
                    \(includingRemoved ? "" : "WHERE isRemoved = 0")
                    ORDER BY isOwner DESC, name COLLATE NOCASE, id
                    """
            ).map(Self.patron)
        }
    }

    /// One person by id, a removed one too.
    public func patron(id: Int64) throws -> Patron? {
        try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.patronColumns) FROM patron WHERE id = ?", arguments: [id])
                .map(Self.patron)
        }
    }

    /// The person a new reading or line is written for: nil for the owner, whether given as
    /// nil or as the owner's own id, and the id itself for anyone else of the library.
    /// - Throws: `LibraryError.invalidDetails` for a removed person, or an id the library
    ///   does not have. Their readings already written are kept and read as before.
    public func checkedPatronId(_ id: Int64?) throws -> Int64? {
        try dbQueue.read { db in try Self.checkedPatronId(id, in: db) }
    }

    static func checkedPatronId(_ id: Int64?, in db: Database) throws -> Int64? {
        guard let id else { return nil }
        guard let row = try Row.fetchOne(db, sql: "SELECT isOwner, isRemoved FROM patron WHERE id = ?", arguments: [id])
        else { throw LibraryError.invalidDetails("No one here has that id") }
        if row["isOwner"] as Bool { return nil }
        if row["isRemoved"] as Bool { throw LibraryError.invalidDetails("That person has been removed") }
        return id
    }

    /// - Throws: `LibraryError.invalidDetails` when the name is blank or another person has it.
    @discardableResult
    public func addPatron(named name: String) throws -> Patron {
        try dbQueue.write { db in
            let clean = try Self.cleanName(name, excluding: nil, in: db)
            try db.execute(sql: "INSERT INTO patron (name) VALUES (?)", arguments: [clean])
            let id = db.lastInsertedRowID
            let rows = try Row.fetchAll(db, sql: "SELECT \(Self.patronColumns) FROM patron WHERE id = ?", arguments: [id])
            return Self.patron(rows[0])
        }
    }

    public func renamePatron(id: Int64, to name: String) throws {
        try dbQueue.write { db in
            let clean = try Self.cleanName(name, excluding: id, in: db)
            try db.execute(sql: "UPDATE patron SET name = ? WHERE id = ?", arguments: [clean, id])
        }
    }

    /// Marks the person removed. Nothing is deleted.
    public func removePatron(id: Int64) throws {
        try dbQueue.write { db in
            if try Bool.fetchOne(db, sql: "SELECT isOwner FROM patron WHERE id = ?", arguments: [id]) == true {
                throw LibraryError.invalidDetails("The owner cannot be removed")
            }
            try db.execute(sql: "UPDATE patron SET isRemoved = 1 WHERE id = ?", arguments: [id])
        }
    }

    /// The person last removed under this name (trimmed, any case), so that typing it
    /// again can bring them back with their readings. Nil when no one removed has it, or
    /// when someone in the library has it now.
    public func removedPatron(named name: String) throws -> Patron? {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !clean.isEmpty else { return nil }
        return try dbQueue.read { db in
            let live = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM patron WHERE isRemoved = 0 AND name = ? COLLATE NOCASE)",
                arguments: [clean])
            if live == true { return nil }
            return try Row.fetchOne(
                db,
                sql: """
                    SELECT \(Self.patronColumns) FROM patron
                    WHERE isRemoved = 1 AND name = ? COLLATE NOCASE ORDER BY id DESC LIMIT 1
                    """,
                arguments: [clean]
            ).map(Self.patron)
        }
    }

    /// Brings a removed person back, with everything kept for them.
    /// - Throws: `LibraryError.invalidDetails` when someone in the library now has the name.
    public func restorePatron(id: Int64) throws {
        try dbQueue.write { db in
            guard let name = try String.fetchOne(db, sql: "SELECT name FROM patron WHERE id = ?", arguments: [id])
            else { throw LibraryError.invalidDetails("No one here has that id") }
            _ = try Self.cleanName(name, excluding: id, in: db)
            try db.execute(sql: "UPDATE patron SET isRemoved = 0 WHERE id = ?", arguments: [id])
        }
    }

    public func setOffer(_ offer: PatronOffer, forPatron id: Int64) throws {
        try dbQueue.write { db in
            if try Bool.fetchOne(db, sql: "SELECT isOwner FROM patron WHERE id = ?", arguments: [id]) == true {
                throw LibraryError.invalidDetails("The owner is always offered every book")
            }
            try db.execute(sql: "UPDATE patron SET offer = ? WHERE id = ?", arguments: [offer.stored, id])
        }
    }

    /// A name trimmed and cut to 60 characters, which must not be blank or another person's.
    private static func cleanName(_ name: String, excluding id: Int64?, in db: Database) throws -> String {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !clean.isEmpty else { throw LibraryError.invalidDetails("A person needs a name") }
        let taken = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM patron WHERE isRemoved = 0 AND name = ? COLLATE NOCASE AND id IS NOT ?)",
            arguments: [clean, id])
        if taken == true { throw LibraryError.invalidDetails("Someone here already has that name") }
        return clean
    }
}
