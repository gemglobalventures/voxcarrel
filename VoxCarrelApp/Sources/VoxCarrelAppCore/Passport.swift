import Foundation
import VoxCarrelCore

/// One edition of a work as the passport needs it: the entry and its files.
public struct PassportEdition: Equatable, Sendable {
    public var book: Book
    public var files: [BookFile]

    public init(book: Book, files: [BookFile]) {
        self.book = book
        self.files = files
    }
}

/// One line of a work's history.
public struct PassportEvent: Equatable, Identifiable, Sendable {
    public var id: Int
    /// "3 Dec 2026"
    public var day: String
    /// "Bought on Audible (audiobook)"
    public var text: String
    /// Which edition it happened to, when the work has more than one.
    public var edition: String?
    /// How the date is known, when it was not seen happen.
    public var note: String?
}

/// A titled group of rows of the passport's information.
public struct PassportSection: Equatable, Identifiable, Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        public var id: Int
        public var label: String
        public var value: String
    }

    public var title: String
    public var rows: [Row]
    public var id: String { title }
}

/// The Book Passport: everything the library knows of one work, its editions together,
/// on one page. Made only from what the catalogue holds; nothing is asked of anyone.
public struct Passport: Equatable, Sendable {
    public var title: String
    /// Who wrote it; nil when nobody is named.
    public var byline: String?
    /// "No. 1248 in this library"
    public var number: String
    /// "2 editions · 3 places"
    public var summary: String
    /// Oldest first.
    public var history: [PassportEvent]
    public var sections: [PassportSection]
}

/// Every sentence of the passport.
public enum PassportText {
    public static let commandTitle = "Passport…"
    public static let heading = "Book Passport"
    public static let historyHeading = "Collection history"
    public static let informationHeading = "Passport information"
    public static let noHistory = "Nothing is recorded of this book yet."
    public static let done = "Done"
    public static let onThisMac = "On this Mac"
    public static let noFiles = "No files in the library"
    public static let help = "Everything the library knows of this book, on one page"

    public static let editions = "Editions and formats"
    public static let people = "Authors and contributors"
    public static let publication = "Publication"
    public static let identifiers = "ISBNs and external IDs"
    public static let series = "Series"
    public static let places = "Places held"

    public static func number(_ id: Int64) -> String { "No. \(id) in this library" }

    public static func summary(editions: Int, places: Int) -> String {
        let first = editions == 1 ? "1 edition" : "\(editions) editions"
        switch places {
        case 0: return first
        case 1: return "\(first) · 1 place"
        default: return "\(first) · \(places) places"
        }
    }

    static func form(_ raw: String?) -> String? {
        switch raw {
        case FileRole.audio.rawValue: "audiobook"
        case FileRole.ebook.rawValue: "ebook"
        default: nil
        }
    }

    /// What a place is called from an event's details: its own name, the owner's name for
    /// it, or the word the event carries when this version does not know the place.
    static func place(_ detail: [String: String]) -> String {
        let raw = detail["place"] ?? ""
        if let kind = ExternalKind(rawValue: raw) {
            if kind == .other, let name = detail["name"]?.trimmedOrNil { return name }
            return kind.title
        }
        return raw.isEmpty ? "somewhere else" : raw
    }

    /// A kind this version has no sentence for, in plain words: "sentToDevice" is "Sent to device".
    static func plain(_ kind: String) -> String {
        var words = ""
        for character in kind {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            if character == "_" || character == "-" { words.append(" ") } else { words.append(contentsOf: character.lowercased()) }
        }
        let trimmed = words.trimmingCharacters(in: .whitespaces)
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    static func formats(_ list: [String]) -> String {
        list.map { $0.uppercased() }.joined(separator: ", ")
    }

    /// The sentence of one event.
    public static func line(for event: BookEvent, names: [Int64: String] = [:], day: (Date) -> String) -> String {
        let detail = event.detail
        // "by Maya" for a line that is not the owner's; "by someone else" when no name is known.
        let by = event.patronId.map { " by \(names[$0] ?? PatronsText.someoneElse.lowercased())" } ?? ""
        func placed(_ verb: String) -> String {
            let form = form(detail["form"]).map { " (\($0))" } ?? ""
            return "\(verb) \(place(detail))\(form)"
        }
        switch event.kind {
        case .added:
            let forms = (detail["formats"] ?? "").split(separator: ",").map(String.init)
            return forms.isEmpty ? "Added to the library" : "Added to the library as \(formats(forms))"
        case .formatAdded:
            return "\(formats([detail["format"] ?? "A format"])) added"
        case .formatRemoved:
            return "\(formats([detail["format"] ?? "A format"])) removed"
        case .held:
            switch detail["holding"].flatMap(Holding.init(rawValue:)) {
            case .purchased: return placed("Bought on")
            case .included: return placed("Included on")
            case .saved: return placed("Saved on")
            case .borrowed:
                let until = detail["until"].flatMap(Double.init).map { ", due \(day(Date(timeIntervalSince1970: $0)))" } ?? ""
                return placed("Borrowed from") + until
            case nil: return placed("Held on")
            }
        case .noLongerHeld:
            return detail["holding"] == Holding.borrowed.rawValue ? placed("Returned to") : placed("No longer held on")
        case .started: return "Started\(by)"
        case .finished: return event.dateIsUnknown ? "Finished\(by), date unknown" : "Finished\(by)"
        case .markedUnread: return "Marked unread"
        case .didNotFinish: return event.dateIsUnknown ? "Did not finish, date unknown" : "Did not finish"
        case .merged:
            return detail["title"]?.trimmedOrNil.map { "Merged with “\($0)”" } ?? "Merged with another entry"
        case .removed: return "Removed from the library"
        default: return plain(event.kind.rawValue)
        }
    }

    /// How an event's date is known, when it was not seen happen: the list it was imported
    /// from when the date still is that list's, otherwise by its basis. A reading of
    /// unknown date has no date to account for.
    public static func note(for event: BookEvent) -> String? {
        if event.dateIsUnknown { return nil }
        switch event.basis {
        case .seen: return nil
        case .recovered: return "date from the book’s record"
        case .source:
            if event.kind == .finished || event.kind == .didNotFinish, let list = event.detail[BookEvent.listKey]?.trimmedOrNil { return "date from \(list)" }
            return "date from where it is held"
        case .byHand: return "date as entered"
        }
    }

    /// A language as the page says it: a code ("en", "fra") by its English name, anything else as it is.
    static func language(_ stored: String) -> String {
        let value = stored.trimmingCharacters(in: .whitespaces)
        guard (2...3).contains(value.count), value.allSatisfy(\.isLetter),
              let name = Locale(identifier: "en").localizedString(forLanguageCode: value.lowercased())
        else { return value }
        return name
    }

    public static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

extension Passport {
    /// The passport of a work from its editions and their events.
    ///
    /// - Parameters:
    ///   - editions: The entries of the work that the library shows; not empty.
    ///   - first: The edition the passport was asked for: its title heads the page.
    ///   - events: The history of every edition, in any order.
    public static func make(
        editions: [PassportEdition], first: Int64, events: [BookEvent], names: [Int64: String] = [:], now: Date = Date(), calendar: Calendar = .current,
        day: (Date) -> String = PassportText.day
    ) -> Passport? {
        let editions = editions.sorted { ($0.book.id ?? 0) < ($1.book.id ?? 0) }
        guard let lead = editions.first(where: { $0.book.id == first }) ?? editions.first else { return nil }
        let books = editions.map(\.book)

        func formats(of edition: PassportEdition) -> [String] {
            var seen: [String] = []
            for file in edition.files where file.role != .extra {
                let name = URL(fileURLWithPath: file.path).pathExtension.uppercased()
                if !name.isEmpty, !seen.contains(name) { seen.append(name) }
            }
            return seen
        }
        func label(of edition: PassportEdition) -> String {
            if let suffix = edition.book.editionSuffix?.trimmedOrNil { return suffix }
            let roles = Set(edition.files.map(\.role)).union(edition.book.externalCopies.map(\.form))
            switch (roles.contains(.audio), roles.contains(.ebook)) {
            case (true, true): return "Audiobook and ebook"
            case (true, false): return "Audiobook"
            case (false, true): return "Ebook"
            case (false, false): return "Edition"
            }
        }
        /// The values of every edition, each once, in the editions' order.
        func gathered(_ values: (Book) -> [String]) -> String? {
            var seen: [String] = []
            for book in books {
                for value in values(book) {
                    guard let value = value.trimmedOrNil, !seen.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
                    else { continue }
                    seen.append(value)
                }
            }
            return seen.isEmpty ? nil : seen.joined(separator: ", ")
        }
        func section(_ title: String, _ rows: [(String, String?)]) -> PassportSection? {
            let kept = rows.compactMap { row in row.1.map { (row.0, $0) } }
            guard !kept.isEmpty else { return nil }
            return PassportSection(
                title: title, rows: kept.enumerated().map { PassportSection.Row(id: $0.offset, label: $0.element.0, value: $0.element.1) })
        }

        // The places: the Mac itself when any edition has files, and each place a copy is held.
        let onMac = editions.contains { !formats(of: $0).isEmpty }
        var placeNames: [String] = []
        var placeRows: [(String, String?)] = []
        if onMac {
            var all: [String] = []
            for edition in editions { for format in formats(of: edition) where !all.contains(format) { all.append(format) } }
            placeRows.append((PassportText.onThisMac, all.joined(separator: ", ")))
        }
        for book in books {
            for copy in book.externalCopies {
                if !placeNames.contains(copy.placeTitle) { placeNames.append(copy.placeTitle) }
                placeRows.append(("\(copy.placeTitle) · \(PassportText.form(copy.form.rawValue) ?? "book")", copy.status(now: now, calendar: calendar)))
            }
        }

        let editionRows: [(String, String?)] = editions.map { edition in
            var parts: [String] = []
            let forms = formats(of: edition)
            parts.append(forms.isEmpty ? PassportText.noFiles : forms.joined(separator: ", "))
            if let note = edition.book.editionKind, note.kind != .notKnown { parts.append(note.kind.title) }
            if let seconds = edition.book.durationSeconds, seconds >= 60 { parts.append(StatusBarText.length(seconds)) }
            if let pages = edition.book.pageCount, pages > 0 { parts.append(pages == 1 ? "1 page" : "\(pages) pages") }
            return (label(of: edition), parts.joined(separator: " · "))
        }
        let seriesText = gathered { book in
            guard let series = book.series?.trimmedOrNil else { return [] }
            return [book.seriesNumber?.trimmedOrNil.map { "\(series), book \($0)" } ?? series]
        }
        let sections = [
            section(PassportText.editions, editionRows),
            section(PassportText.people, [("Authors", gathered(\.authors)), ("Narrators", gathered(\.narrators))]),
            section(
                PassportText.publication,
                [
                    ("Publisher", gathered { [$0.publisher ?? ""] }), ("Year", gathered { [$0.year.map(String.init) ?? ""] }),
                    ("Language", gathered { [PassportText.language($0.language ?? "")] }),
                ]),
            section(PassportText.identifiers, [("ISBN", gathered { [$0.isbn ?? ""] }), ("Audible ID", gathered { [$0.asin ?? ""] })]),
            section(PassportText.series, [("Series", seriesText)]),
            section(PassportText.places, placeRows),
        ].compactMap { $0 }

        let labels = Dictionary(editions.compactMap { edition in edition.book.id.map { ($0, label(of: edition)) } }, uniquingKeysWith: { a, _ in a })
        let ordered = events.sorted { ($0.at, $0.id ?? 0) < ($1.at, $1.id ?? 0) }
        let history = ordered.enumerated().map { index, event in
            PassportEvent(
                id: index, day: (event.kind == .finished || event.kind == .didNotFinish) && event.dateIsUnknown ? "" : day(event.at), text: PassportText.line(for: event, names: names, day: day),
                edition: editions.count > 1 ? labels[event.bookId] : nil, note: PassportText.note(for: event))
        }

        return Passport(
            title: lead.book.title.trimmedOrNil ?? "Untitled book", byline: gathered(\.authors),
            number: PassportText.number(books.compactMap(\.id).min() ?? first),
            summary: PassportText.summary(editions: editions.count, places: placeNames.count + (onMac ? 1 : 0)),
            history: history, sections: sections)
    }
}

extension AppModel {
    /// Whether the passport of these books can be shown now: they are one book of the
    /// library, nothing is running, no question is waiting, and no sheet is up.
    public func canShowPassport(for books: Set<Int64>) -> Bool {
        guard books.count == 1, let id = books.first, id > 0 else { return false }
        return isLibraryOpen && busyLabel == nil && storedPrompt == nil && windowSheet(progressDue: false) == nil
    }

    /// Opens the passport of the one book given. Only reads the catalogue.
    public func beginPassport(for books: Set<Int64>) async {
        guard canShowPassport(for: books), let id = books.first, let worker else { return }
        guard let parts = try? await worker.passportParts(forBook: id), canShowPassport(for: books) else { return }
        passport = Passport.make(editions: parts.editions, first: id, events: parts.events, names: patronNames)
    }

    public func closePassport() {
        passport = nil
    }
}
