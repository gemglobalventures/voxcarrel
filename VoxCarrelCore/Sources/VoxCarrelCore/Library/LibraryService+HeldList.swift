import Foundation

/// One book of a list a shop or a lending library lets its customer save as a file.
public struct HeldListItem: Equatable, Sendable {
    public var title: String
    public var authors: [String]
    public var narrators: [String]
    /// When it was bought or borrowed, when the list says.
    public var since: Date?
    public var year: Int?
    /// The number the place knows this edition by, when the list gives one: its ISBN.
    public var isbn: String?
    /// Audio or ebook, when the list says which; nil when it does not.
    public var form: FileRole?
    public var series: String?
    public var seriesNumber: String?
    /// Where this row says the book is held, when the list has a column for it; nil when
    /// the whole list is of one place.
    public var place: ExternalKind?
    /// The place's name as the row writes it, when it is none of the places known.
    public var placeName: String?
    /// How this row says the book is held, when it says.
    public var holding: Holding?

    public init(
        title: String, authors: [String] = [], narrators: [String] = [], since: Date? = nil, year: Int? = nil,
        isbn: String? = nil, form: FileRole? = nil, series: String? = nil, seriesNumber: String? = nil,
        place: ExternalKind? = nil, placeName: String? = nil, holding: Holding? = nil
    ) {
        self.series = series
        self.seriesNumber = seriesNumber
        self.place = place
        self.placeName = placeName
        self.holding = holding
        self.title = title
        self.authors = authors
        self.narrators = narrators
        self.since = since
        self.year = year
        self.isbn = isbn
        self.form = form
    }
}

/// Reads such a list from a spreadsheet saved as comma-separated text. The columns are
/// found by what their headings say, whatever their order: one that says "title", and
/// where there are any, ones that say "author", "narrator", "purchase" or "bought", and
/// "publi" or "release", "isbn", and "type" or "format". Anything else in the file is
/// passed over. Libro.fm's own export has the headings Title, Type, Author(s),
/// Narrator(s), ISBN, Publication Date, Date Purchased, URL, with days written
/// "August 12, 2025".
///
/// A list made by hand can say more, a column each: Series, Number, Place (where the
/// book is held: "Apple Books", "Libby", or any name) and How ("bought", "borrowed",
/// "subscription", "saved"). Only the title is needed.
///
/// Goodreads' export is read as it comes: Author with Additional Authors, ISBN13 before
/// ISBN (each written `="…"`), Binding for audio or ebook, Date Added, and the series
/// it writes inside the title, "Title (Series, #3)".
public enum HeldListFile {
    public enum Problem: Error, Equatable {
        /// Not text, or no row of headings with a title among them.
        case notAList
    }

    public static func items(in data: Data) throws -> [HeldListItem] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw Problem.notAList
        }
        var rows = rows(of: text)
        guard !rows.isEmpty else { throw Problem.notAList }
        let headings = rows.removeFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func column(_ words: String...) -> Int? {
            headings.firstIndex { heading in words.contains { heading.contains($0) } }
        }
        // "Title", not "Subtitle" or "Series title", when there is a choice.
        guard let title = headings.firstIndex(of: "title") ?? column("title") else { throw Problem.notAList }
        let author = headings.firstIndex(of: "author") ?? column("author"), narrator = column("narrator")
        let moreAuthors = headings.firstIndex(of: "additional authors")
        let bought = column("purchase", "bought", "order date", "date added", "acquired")
        // "Year Published" and "Publication Date", not "Publisher".
        let published = headings.firstIndex { ($0.contains("publi") || $0.contains("release")) && $0 != "publisher" }
        let isbn = headings.firstIndex(of: "isbn13") ?? column("isbn"), shortISBN = headings.firstIndex(of: "isbn")
        let type = ["type", "format", "binding"].lazy.compactMap { headings.firstIndex(of: $0) }.first
        func exact(_ words: String...) -> Int? { words.lazy.compactMap { headings.firstIndex(of: $0) }.first }
        let series = exact("series", "series name", "series title")
        let number = exact("number", "series number", "number in series", "series index", "volume", "#")
        let place = exact("place", "held on", "where", "store", "shop", "source", "platform", "app")
        let how = exact("how", "holding", "held as", "owned")

        return rows.compactMap { row in
            func cell(_ index: Int?) -> String? {
                guard let index, index < row.count else { return nil }
                let text = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            guard var name = cell(title) else { return nil }
            var inSeries = cell(series), itsNumber = cell(number)
            // With no column for it, the series may be in the title, as Goodreads writes it.
            if series == nil, let parted = seriesInTitle(name) { (name, inSeries, itsNumber) = parted }
            let where_ = cell(place).map(Self.place)
            var people = names(cell(author))
            for more in names(cell(moreAuthors)) where !people.contains(where: { $0.caseInsensitiveCompare(more) == .orderedSame }) {
                people.append(more)
            }
            return HeldListItem(
                title: name, authors: people, narrators: names(cell(narrator)),
                since: cell(bought).flatMap(date),
                year: cell(published).flatMap(date).map { Calendar(identifier: .gregorian).component(.year, from: $0) }
                    ?? cell(published).flatMap { Int($0) }.flatMap { (1000...2999).contains($0) ? $0 : nil },
                isbn: cell(isbn).flatMap(Self.isbn) ?? cell(shortISBN).flatMap(Self.isbn), form: cell(type).flatMap(Self.form),
                series: inSeries, seriesNumber: inSeries == nil ? nil : itsNumber,
                place: where_?.kind, placeName: where_?.name, holding: cell(how).flatMap(Self.holding))
        }
    }

    /// An ISBN as a list writes it: ten or thirteen digits (the last of ten may be X),
    /// with or without hyphens and spaces. Nil for anything else.
    static func isbn(_ text: String) -> String? {
        // Goodreads writes ="9780441013593", to keep a spreadsheet from reading a number.
        let text = text.trimmingCharacters(in: CharacterSet(charactersIn: "=\"' "))
        let digits = text.uppercased().filter { $0.isNumber || $0 == "X" }
        let rest = text.filter { !$0.isNumber && $0 != "-" && $0 != " " && $0 != "x" && $0 != "X" }
        guard rest.isEmpty, digits.count == 13 || digits.count == 10 else { return nil }
        return digits
    }

    /// What kind of book a row says it is: "Audiobook", "Audio", "Ebook", "eBook".
    static func form(_ text: String) -> FileRole? {
        let word = text.lowercased().filter(\.isLetter)
        if word.hasPrefix("audio") || word.hasPrefix("audible") { return .audio }
        if word.hasPrefix("ebook") || word.hasPrefix("kindle") || word == "epub" { return .ebook }
        return nil
    }

    /// The place a row names: one of the places known, by its name however it is spaced
    /// and capitalised ("apple books", "AppleBooks", "Libro.fm"), or else a place of the
    /// owner's own under the name as written.
    static func place(_ text: String) -> (kind: ExternalKind, name: String?) {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let word = plain(text)
        let also = ["googleplay": ExternalKind.googlePlay, "applebooks": .appleBooks, "ibooks": .appleBooks, "libro": .libroFm,
                    "overdrive": .libby, "scribd": .everand]
        if let kind = ExternalKind.allCases.first(where: { $0 != .other && plain($0.title) == word }) ?? also[word] {
            return (kind, nil)
        }
        return (.other, text)
    }

    /// How a row says a book is held: "bought", "purchased", "owned"; "borrowed", "loan",
    /// "library"; "included", "subscription"; "saved", "wishlist". Nil for anything else.
    static func holding(_ text: String) -> Holding? {
        let word = text.lowercased()
        func says(_ words: String...) -> Bool { words.contains { word.contains($0) } }
        if says("borrow", "loan", "library") { return .borrowed }
        if says("includ", "subscri", "plus", "unlimited") { return .included }
        if says("saved", "wish", "want") { return .saved }
        if says("bought", "purchas", "own") { return .purchased }
        return nil
    }

    /// "The Dispossessed (Hainish Cycle, #6)" as its title, its series and its number in
    /// it. Nil unless the title ends that way.
    static func seriesInTitle(_ title: String) -> (title: String, series: String?, number: String?)? {
        let pattern = #"^(.+?)\s*\(([^()]+?),?\s+#([0-9]+(?:\.[0-9]+)?)\)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)), match.numberOfRanges == 4,
              let name = Range(match.range(at: 1), in: title), let series = Range(match.range(at: 2), in: title),
              let number = Range(match.range(at: 3), in: title)
        else { return nil }
        return (String(title[name]), String(title[series]), String(title[number]))
    }

    /// Several people in one cell: parted by a semicolon, an ampersand or " and ", and by
    /// a comma when what is between the commas reads as whole names, not "Surname, Given".
    /// Two names of two words each with a comma between cannot be told from one written
    /// surname first: they are read as two people, unless the second ends in an initial.
    static func names(_ cell: String?) -> [String] {
        guard let cell else { return [] }
        var parts = [cell]
        for mark in [";", "&", " and "] { parts = parts.flatMap { $0.components(separatedBy: mark) } }
        parts = parts.flatMap { part -> [String] in
            let pieces = part.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            // "Le Guin, Ursula K." is one person: two pieces, the second ending in an initial.
            let endsInInitial = pieces.last?.split(separator: " ").last.map { $0.count <= 2 && $0.hasSuffix(".") } ?? false
            if pieces.count == 2, endsInInitial { return [part] }
            return pieces.count > 1 && pieces.allSatisfy { $0.contains(" ") } ? pieces : [part]
        }
        var seen = Set<String>()
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// A day as lists write it: 2024-03-09 (with or without a time after it), 03/09/2024
    /// the American way, 9 Mar 2024, March 9, 2024. Nil for anything else.
    static func date(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.isLenient = false
        // Each pattern is tried only on text of its own shape: the formatter reads a
        // good deal more than it is asked to.
        let day = String(text.prefix(10))
        let shapes: [(pattern: String, format: String, value: String)] = [
            (#"^\d{4}-\d{2}-\d{2}"#, "yyyy-MM-dd", day),
            (#"^\d{4}/\d{2}/\d{2}"#, "yyyy/MM/dd", day),
            (#"^\d{1,2}/\d{1,2}/\d{4}"#, "M/d/yyyy", String(text.prefix { $0 != " " })),
            (#"^\d{1,2} [A-Za-z]{3} \d{4}$"#, "d MMM yyyy", text),
            (#"^\d{1,2} [A-Za-z]{4,} \d{4}$"#, "d MMMM yyyy", text),
            (#"^[A-Za-z]{3} \d{1,2}, \d{4}$"#, "MMM d, yyyy", text),
            (#"^[A-Za-z]{4,} \d{1,2}, \d{4}$"#, "MMMM d, yyyy", text),
        ]
        for shape in shapes where text.range(of: shape.pattern, options: .regularExpression) != nil {
            formatter.dateFormat = shape.format
            if let date = formatter.date(from: shape.value) { return date }
        }
        return nil
    }

    /// The rows of comma-separated text: a field in double quotes may hold commas, line
    /// breaks and, doubled, quotes. Rows with nothing in them are left out.
    static func rows(of text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false
        var characters = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))[...]
        if characters.first == "\u{FEFF}" { characters = characters.dropFirst() }
        func endRow() {
            row.append(field)
            field = ""
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { rows.append(row) }
            row = []
        }
        var index = characters.startIndex
        while index < characters.endIndex {
            let character = characters[index]
            let next = index + 1 < characters.endIndex ? characters[index + 1] : nil
            if quoted {
                if character == "\"", next == "\"" {
                    field.append("\"")
                    index += 1
                } else if character == "\"" {
                    quoted = false
                } else {
                    field.append(character)
                }
            } else if character == "\"", field.isEmpty {
                quoted = true
            } else if character == "," {
                row.append(field)
                field = ""
            } else if character == "\n" {
                endRow()
            } else {
                field.append(character)
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

/// What bringing in a list of books held somewhere would do, or did.
public struct HeldListReport: Equatable, Sendable {
    /// Books the library did not have, added as held there, with no files.
    public var added: [String] = []
    /// Books the library had, now marked as held there too.
    public var marked: [String] = []
    /// Books already marked as held there: nothing to do.
    public var alreadyThere = 0

    public init() {}

    public var changesNothing: Bool { added.isEmpty && marked.isEmpty }
}

extension LibraryService {
    /// Brings a list of books held in one place into the library, or says what doing so
    /// would do (`apply` false: nothing is changed).
    ///
    /// A book the library surely has (the same title and first author) is marked as
    /// held there, keeping every detail it has; one it lacks is added with what the list
    /// says of it, with no files and no folder. Two rows for one book are one book. No
    /// file is opened or written. Done again with the same list, it changes nothing.
    ///
    /// Not an undoable operation: a book that was added is removed like any other.
    ///
    /// `kind`, `placeName` (for a place of the owner's own), `form` and `holding` are for
    /// the rows that do not say for themselves.
    public func bringInHeldList(
        _ items: [HeldListItem], on kind: ExternalKind, placeName: String? = nil, form: FileRole, holding: Holding?,
        apply: Bool, now: Date = Date()
    ) throws -> HeldListReport {
        var report = HeldListReport()
        var handled = Set<Int64>()
        // Kept up to date with every book this call stores or changes.
        let index = try matchIndex()
        for item in items {
            // The row's own word for what it is, where it has one; its ISBN is the place's
            // number for the edition, and the book's own only when the book is new here.
            let place = item.place ?? kind
            var copy = ExternalCopy(
                kind: place, form: item.form ?? form, itemId: item.isbn,
                placeName: place == .other ? (item.place == nil ? placeName : item.placeName) : nil,
                holding: item.holding ?? (item.place == nil || (item.place == kind && kind != .other) ? holding : nil),
                since: item.since, asOf: now)
            var metadata = BookMetadata(title: item.title, authors: item.authors)
            metadata.series = item.series
            metadata.seriesNumber = item.seriesNumber
            metadata.narrators = item.narrators
            metadata.year = item.year
            metadata.isbn = item.isbn
            if let match = existingMatch(for: metadata, in: index), let id = match.id {
                if match.externalCopies.contains(where: { $0.identity == copy.identity }) || handled.contains(id) {
                    report.alreadyThere += 1
                    continue
                }
                handled.insert(id)
                report.marked.append(match.title)
                guard apply else { continue }
                index.update(try store.modifyBook(id: id) { stored, _ in stored.externalCopies.append(copy) })
            } else {
                report.added.append(item.title)
                guard apply else { continue }
                copy.asOf = now
                var book = Book(metadata: metadata, folderPath: nil, needsAttention: false, dateAdded: now)
                book.externalCopies = [copy]
                let stored = try store.insert(book, files: [])
                index.update(stored)
                if let id = stored.id { handled.insert(id) }
            }
        }
        return report
    }
}
