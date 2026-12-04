import Foundation
import GRDB

/// What kind of thing a field of the owner's own holds.
public enum CustomFieldKind: String, Codable, Sendable, CaseIterable {
    /// One line of text: a translator, where the book came from.
    case text
    /// Several names, in order.
    case names
    /// Text of any length.
    case longText
    /// A number, whole or not.
    case number
    /// Yes or no; a book may say neither.
    case yesNo
    /// Half-stars, 0 to 10.
    case rating
    /// A day, as "2026-03-14".
    case date
    /// One of a fixed list, which the field keeps.
    case choice
    /// A series of the owner's own, and the book's number in it.
    case series
}

/// A value of one of the owner's own fields, as its kind reads it.
public enum CustomValue: Equatable, Sendable {
    case text(String)
    case names([String])
    case number(Double)
    case yesNo(Bool)
    /// Half-stars, 0 to 10.
    case rating(Int)
    /// A day, as "2026-03-14".
    case date(String)
    case series(name: String, number: String?)

    /// The value as it is kept; nil for one that says nothing (empty text, no names),
    /// which is not kept at all.
    public var stored: JSONValue? {
        switch self {
        case .text(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .string(trimmed)
        case .names(let names):
            let kept = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return kept.isEmpty ? nil : .array(kept.map(JSONValue.string))
        case .number(let number): return number.isFinite ? .number(number) : nil
        case .yesNo(let said): return .bool(said)
        case .rating(let halves): return halves > 0 ? .number(Double(min(10, halves))) : nil
        case .date(let day): return Self.isDay(day) ? .string(day) : nil
        case .series(let name, let number):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            var object: [String: JSONValue] = ["name": .string(trimmed)]
            if let number = number?.trimmingCharacters(in: .whitespaces), !number.isEmpty { object["number"] = .string(number) }
            return .object(object)
        }
    }

    /// What is kept, read as a field of this kind; nil when it is not a value of that kind.
    public init?(_ stored: JSONValue, as kind: CustomFieldKind) {
        switch (kind, stored) {
        case (.text, .string(let text)), (.longText, .string(let text)), (.choice, .string(let text)):
            self = .text(text)
        case (.names, .array(let items)):
            self = .names(items.compactMap { if case .string(let name) = $0 { name } else { nil } })
        case (.names, .string(let name)): self = .names([name])
        case (.number, .number(let number)): self = .number(number)
        case (.yesNo, .bool(let said)): self = .yesNo(said)
        case (.rating, .number(let halves)): self = .rating(max(0, min(10, Int(halves.rounded()))))
        case (.date, .string(let day)) where Self.isDay(day): self = .date(day)
        case (.series, .object(let object)):
            guard case .string(let name)? = object["name"] else { return nil }
            var number: String?
            if case .string(let said)? = object["number"] { number = said }
            self = .series(name: name, number: number)
        default: return nil
        }
    }

    /// True for text that is a day written "2026-03-14".
    public static func isDay(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let month = Int(parts[1]), let day = Int(parts[2]), Int(parts[0]) != nil
        else { return false }
        return (1...12).contains(month) && (1...31).contains(day)
    }
}

/// A field the owner has defined for the books of a library: a name and a kind.
public struct CustomField: Codable, Equatable, Identifiable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "customField"

    public var id: Int64?
    public var name: String
    /// The kind's name as the catalogue has it. One this version does not know (a later
    /// version's) is kept: the field is listed, and its values are left as they are.
    public var kindName: String
    /// For a field that is one of a list: the list, in order.
    public var options: [String]
    /// Where the field stands among the others, from 0.
    public var position: Int
    /// For a field brought from a calibre library: the column's label there, so that
    /// importing from it again fills the same field.
    public var calibreLabel: String?

    enum CodingKeys: String, CodingKey {
        case id, name, options, position, calibreLabel
        case kindName = "kind"
    }

    public init(id: Int64? = nil, name: String, kind: CustomFieldKind, options: [String] = [], position: Int = 0, calibreLabel: String? = nil) {
        self.id = id
        self.name = name
        self.kindName = kind.rawValue
        self.options = options
        self.position = position
        self.calibreLabel = calibreLabel
    }

    /// The field's kind; nil for a kind this version does not know.
    public var kind: CustomFieldKind? { CustomFieldKind(rawValue: kindName) }

    /// What a book's values are kept under for this field.
    public var key: String { id.map(String.init) ?? "" }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension Book {
    /// The book's value for a field; nil when it has none, or what is kept is not a
    /// value of the field's kind.
    public func value(of field: CustomField) -> CustomValue? {
        guard let kind = field.kind, let stored = customValues[field.key] else { return nil }
        return CustomValue(stored, as: kind)
    }

    /// Sets, or with nil takes away, the book's value for a field.
    public mutating func setValue(_ value: CustomValue?, of field: CustomField) {
        guard field.id != nil else { return }
        customValues[field.key] = value?.stored
    }
}

extension LibraryStore {
    /// The owner's fields, in their order.
    public func customFields() throws -> [CustomField] {
        try dbQueue.read { db in try CustomField.order(Column("position"), Column("id")).fetchAll(db) }
    }

    /// Keeps a field: a new one (no id) goes last; one with an id replaces what was kept
    /// under it. A name is kept without the spaces around it; a field must have one.
    /// Returns the field as kept.
    @discardableResult
    public func save(_ field: CustomField) throws -> CustomField {
        var field = field
        field.name = field.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !field.name.isEmpty else { throw LibraryError.invalidName }
        return try dbQueue.write { db in
            if field.id == nil {
                field.position = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) FROM customField") ?? -1) + 1
                try field.insert(db)
            } else {
                try field.update(db)
            }
            return field
        }
    }

    /// Takes a field away. The books' values for it stay in the catalogue, under a
    /// number no field has, until each book is next saved; nothing shows them.
    public func deleteCustomField(id: Int64) throws {
        try dbQueue.write { db in _ = try CustomField.deleteOne(db, key: id) }
    }

    /// Puts the fields in this order. A field that is not named keeps its place after those that are.
    public func orderCustomFields(_ ids: [Int64]) throws {
        try dbQueue.write { db in
            let all = try Int64.fetchAll(db, sql: "SELECT id FROM customField ORDER BY position, id")
            let ordered = ids.filter(all.contains) + all.filter { !ids.contains($0) }
            for (position, id) in ordered.enumerated() {
                try db.execute(sql: "UPDATE customField SET position = ? WHERE id = ?", arguments: [position, id])
            }
        }
    }
}

// MARK: Search

extension CustomFieldKind {
    /// Whether the search box looks in a field of this kind. Text of any length is left
    /// out: notes would answer to almost any word.
    public var isSearched: Bool {
        switch self {
        case .text, .names, .choice, .series: true
        case .longText, .number, .yesNo, .rating, .date: false
        }
    }
}

extension LibraryStore {
    /// The words of some text as the search compares them: letters and digits, without
    /// regard to case or accents.
    static func searchWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// What a search finds when some word of it is found in a value of one of the
    /// owner's own fields; nil when none is, and the search is the catalogue's own.
    /// Every word must begin a word of the book's details or of such a value.
    func searchWithOwnFields(_ text: String) throws -> [Book]? {
        let keys = Set(try customFields().filter { $0.kind?.isSearched == true }.map(\.key))
        let words = Self.searchWords(text)
        guard !keys.isEmpty, !words.isEmpty else { return nil }
        let scope = BookScope.sql
        return try dbQueue.read { db in
            let holders = try Book.fetchAll(
                db, sql: "SELECT book.* FROM book WHERE customValues IS NOT NULL AND customValues NOT IN ('', '{}')\(scope)")
            var valueWords: [Int64: [String]] = [:]
            for book in holders {
                guard let id = book.id else { continue }
                var said: [String] = []
                for (key, stored) in book.customValues where keys.contains(key) {
                    switch stored {
                    case .string(let text): said += Self.searchWords(text)
                    case .array(let items):
                        for case .string(let name) in items { said += Self.searchWords(name) }
                    case .object(let object):
                        if case .string(let name)? = object["name"] { said += Self.searchWords(name) }
                    default: break
                    }
                }
                if !said.isEmpty { valueWords[id] = said }
            }
            var found: Set<Int64>?
            var anyFromFields = false
            for word in words {
                let inFields = Set(valueWords.filter { $0.value.contains { $0.hasPrefix(word) } }.keys)
                if !inFields.isEmpty { anyFromFields = true }
                var ids = inFields
                if let pattern = FTS5Pattern(matchingAllPrefixesIn: word) {
                    ids.formUnion(try Int64.fetchAll(
                        db, sql: "SELECT book.id FROM book JOIN bookSearch ON bookSearch.rowid = book.id WHERE bookSearch MATCH ?\(scope)",
                        arguments: [pattern]))
                }
                found = found.map { $0.intersection(ids) } ?? ids
            }
            guard anyFromFields, let found else { return nil }
            guard !found.isEmpty else { return [] }
            let list = found.map(String.init).joined(separator: ",")
            return try Book.fetchAll(db, sql: "SELECT book.* FROM book WHERE id IN (\(list)) ORDER BY book.title COLLATE NOCASE")
        }
    }
}
