import Foundation
import Observation
import VoxCarrelCore

/// One of the owner's own fields as a condition names it.
public struct ShelfField: Hashable, Sendable {
    public var id: Int64
    public var name: String
    /// Nil for a kind this version does not know, and for a field that is gone.
    public var kind: CustomFieldKind?
    /// For a field that is one of a list: the list.
    public var options: [String]
    /// True for a field a stored condition names that the library no longer has.
    public var isGone = false

    init(_ field: CustomField) {
        (id, name, kind, options) = (field.id ?? 0, field.name, field.kind, field.options)
    }

    /// A field a stored condition names that the library no longer has.
    init(gone id: Int64) {
        (self.id, name, kind, options, isGone) = (id, "Deleted field", nil, [], true)
    }
}

/// What a condition of a smart shelf is about. One kind may stand for two of the
/// engine's conditions: Length is "shorter than" or "longer than".
public enum ShelfConditionKind: Hashable, Identifiable, Sendable {
    case format, status, genre, genreGroup, author, narrator, series, tag, rating, length, pages, year, added, onAudible
    case inASeries
    /// Whether the book has a description.
    case description
    /// One of the owner's own fields.
    case custom(ShelfField)

    /// The kinds every library has, in the menu's order.
    public static let allCases: [ShelfConditionKind] = [
        .format, .status, .genre, .genreGroup, .author, .narrator, .series, .tag, .rating, .length, .pages, .year, .added,
        .onAudible, .inASeries, .description,
    ]

    public var id: String {
        if case .custom(let field) = self { return "field.\(field.id)" }
        return String(describing: self)
    }

    /// True for a kind that is one of the owner's own fields.
    public var isOwnField: Bool { field != nil }

    /// The field, for a kind that is one of the owner's own.
    var field: ShelfField? {
        if case .custom(let field) = self { field } else { nil }
    }

    /// What the menu of kinds calls it.
    public var title: String {
        switch self {
        case .format: "Format"
        case .status: "Status"
        case .genre: "Genre"
        case .genreGroup: "Genre group"
        case .author: "Author"
        case .narrator: "Narrator"
        case .series: "Series"
        case .tag: "Tag"
        case .rating: "Rating"
        case .length: "Length"
        case .pages: "Pages"
        case .year: "Year"
        case .added: "Added"
        case .onAudible: "On Audible"
        case .inASeries: "In a series"
        case .description: "Description"
        case .custom(let field): field.name
        }
    }

    /// Whether the kind's value is a name that is typed, or picked from the library's own.
    var isName: Bool {
        switch self {
        case .genre, .author, .narrator, .series, .tag: true
        default: false
        }
    }

    /// Whether a condition of this kind can be turned round: "genre is not Horror".
    var canNegate: Bool {
        switch self {
        case .format, .status, .genre, .genreGroup, .author, .narrator, .series, .tag: true
        default: false
        }
    }
}

/// One of the fixed values a condition can have.
public struct ShelfChoice: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
}

/// Whether a book must meet every condition or any one, as the sheet offers it.
public struct ShelfMatchChoice: Identifiable, Equatable, Sendable {
    public var matchesAll: Bool
    public var title: String

    public var id: Bool { matchesAll }
}

/// One condition as the editor's sheet shows it. Which controls it has, and their
/// words, follow from its kind; the sheet shows them and decides nothing.
public struct ShelfConditionRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public internal(set) var kind: ShelfConditionKind
    /// The id of the chosen one of `choices`; empty for a kind that has none.
    public internal(set) var choice: String
    /// The name, for a kind whose value is one.
    public internal(set) var text: String
    /// The stars, hours, year or days, for a kind that has a number.
    public internal(set) var number: Double
    /// The library's own names for the kind, to pick from; empty for other kinds.
    public internal(set) var suggestions: [String]
    /// True when the condition is turned round: "is not". Only for a kind that can be.
    public internal(set) var isNegated = false

    private enum Choice {
        static let atLeast = "atLeast"
        static let unrated = "unrated"
        static let shorter = "shorter"
        static let longer = "longer"
        static let fewer = "fewer"
        static let more = "more"
        static let from = "from"
        static let to = "to"
        static let yes = "yes"
        static let no = "no"
        static let contains = "contains"
        static let notContains = "notContains"
        static let isWord = "is"
        static let isNotWord = "isNot"
        static let has = "has"
        static let none = "none"
        static let atMost = "atMost"
        /// Before one of a field's fixed list: "is:Signed".
        static let isOne = "is:"
    }

    /// For a condition on a field the library no longer has, or one turned round that
    /// the row cannot show as it is ("rating is not 3 stars or more", one turned round
    /// twice): the condition as it was stored, which the row gives back unchanged until
    /// the row is changed.
    var kept: ShelfCondition?

    /// A new condition of this kind, with the value the kind begins with.
    init(id: Int, kind: ShelfConditionKind, suggestions: [String]) {
        self.id = id
        self.kind = kind
        self.suggestions = suggestions
        text = ""
        choice = ""
        number = 0
        switch kind {
        case .format: choice = ShelfFormat.audiobook.rawValue
        case .status: choice = ReadStatus.unread.rawValue
        case .genreGroup: choice = GenreGroup.allCases.first?.rawValue ?? ""
        case .genre, .author, .narrator, .series, .tag: break
        case .rating: (choice, number) = (Choice.atLeast, 4)
        case .length: (choice, number) = (Choice.shorter, 6)
        case .pages: (choice, number) = (Choice.fewer, 300)
        case .year: (choice, number) = (Choice.from, 2000)
        case .added: number = 30
        case .onAudible, .inASeries, .description: choice = Choice.yes
        case .custom(let field):
            switch field.kind {
            case .text, .longText, .names, .series: choice = Choice.contains
            case .choice: choice = field.options.first.map { Choice.isOne + $0 } ?? Choice.none
            case .number: (choice, number) = (Choice.atLeast, 1)
            case .rating: (choice, number) = (Choice.atLeast, 4)
            case .yesNo: choice = Choice.yes
            case .date: choice = Choice.from
            case nil: choice = field.isGone ? "" : Choice.has
            }
        }
    }

    /// A stored condition as a row.
    init(id: Int, condition: ShelfCondition, fields: [CustomField] = [], suggestions: (ShelfConditionKind) -> [String]) {
        func row(_ kind: ShelfConditionKind, choice: String? = nil, text: String? = nil, number: Double? = nil) -> Self {
            var row = ShelfConditionRow(id: id, kind: kind, suggestions: suggestions(kind))
            if let choice { row.choice = choice }
            if let text { row.text = text }
            if let number { row.number = number }
            return row
        }
        switch condition {
        case .format(let format): self = row(.format, choice: format.rawValue)
        case .status(let status): self = row(.status, choice: status.rawValue)
        case .genre(let name): self = row(.genre, text: name)
        case .genreGroup(let group): self = row(.genreGroup, choice: group.rawValue)
        case .author(let name): self = row(.author, text: name)
        case .narrator(let name): self = row(.narrator, text: name)
        case .series(let name): self = row(.series, text: name)
        case .tag(let name): self = row(.tag, text: name)
        case .ratingAtLeast(let stars): self = row(.rating, choice: Choice.atLeast, number: Double(stars))
        case .unrated: self = row(.rating, choice: Choice.unrated)
        case .shorterThan(let hours): self = row(.length, choice: Choice.shorter, number: hours)
        case .longerThan(let hours): self = row(.length, choice: Choice.longer, number: hours)
        case .fewerPagesThan(let pages): self = row(.pages, choice: Choice.fewer, number: Double(pages))
        case .morePagesThan(let pages): self = row(.pages, choice: Choice.more, number: Double(pages))
        case .yearFrom(let year): self = row(.year, choice: Choice.from, number: Double(year))
        case .yearTo(let year): self = row(.year, choice: Choice.to, number: Double(year))
        case .addedWithin(let days): self = row(.added, number: Double(days))
        case .onAudible(let wanted): self = row(.onAudible, choice: wanted ? Choice.yes : Choice.no)
        case .inASeries(let wanted): self = row(.inASeries, choice: wanted ? Choice.yes : Choice.no)
        case .hasDescription(let wanted): self = row(.description, choice: wanted ? Choice.yes : Choice.no)
        case .not(let inner):
            self = ShelfConditionRow(id: id, condition: inner, fields: fields, suggestions: suggestions)
            if case .custom(_, .contains) = inner, kept == nil, choice == Choice.contains {
                choice = Choice.notContains
            } else if kind.canNegate, !isNegated, kept == nil {
                isNegated = true
            } else {
                kept = condition
            }
        case .custom(let fieldId, let test):
            guard let field = fields.first(where: { $0.id == fieldId }) else {
                self = row(.custom(ShelfField(gone: fieldId)))
                kept = condition
                return
            }
            let kind = ShelfConditionKind.custom(ShelfField(field))
            switch test {
            case .hasValue(let wanted): self = row(kind, choice: wanted ? Choice.has : Choice.none)
            case .contains(let words): self = row(kind, choice: Choice.contains, text: words)
            case .isExactly(let option): self = row(kind, choice: Choice.isOne + option)
            case .atLeast(let least): self = row(kind, choice: Choice.atLeast, number: least)
            case .atMost(let most): self = row(kind, choice: Choice.atMost, number: most)
            case .starsAtLeast(let stars): self = row(kind, choice: Choice.atLeast, number: stars)
            case .saysYes(let wanted): self = row(kind, choice: wanted ? Choice.yes : Choice.no)
            case .dayFrom(let day): self = row(kind, choice: Choice.from, text: day)
            case .dayUpTo(let day): self = row(kind, choice: Choice.to, text: day)
            }
        }
    }

    // MARK: What the sheet shows

    /// The fixed values to choose between; empty for a kind that has none.
    public var choices: [ShelfChoice] {
        switch kind {
        case .format:
            [
                ShelfChoice(id: ShelfFormat.audiobook.rawValue, title: "Audiobook"),
                ShelfChoice(id: ShelfFormat.ebook.rawValue, title: "Ebook"),
                ShelfChoice(id: ShelfFormat.both.rawValue, title: "Audiobook and ebook"),
                ShelfChoice(id: ShelfFormat.comic.rawValue, title: "Comic"),
            ]
        case .status: ReadStatus.allCases.map { ShelfChoice(id: $0.rawValue, title: $0.title) }
        case .genreGroup: GenreGroup.allCases.map { ShelfChoice(id: $0.rawValue, title: $0.title) }
        case .rating: [ShelfChoice(id: Choice.atLeast, title: "Rated"), ShelfChoice(id: Choice.unrated, title: "Not rated")]
        case .length:
            [ShelfChoice(id: Choice.shorter, title: "Shorter than"), ShelfChoice(id: Choice.longer, title: "Longer than")]
        case .pages:
            [ShelfChoice(id: Choice.fewer, title: "Fewer than"), ShelfChoice(id: Choice.more, title: "More than")]
        case .year: [ShelfChoice(id: Choice.from, title: "From"), ShelfChoice(id: Choice.to, title: "Up to")]
        case .onAudible:
            [ShelfChoice(id: Choice.yes, title: "On Audible"), ShelfChoice(id: Choice.no, title: "Not on Audible")]
        case .inASeries:
            [ShelfChoice(id: Choice.yes, title: "In a series"), ShelfChoice(id: Choice.no, title: "Not in a series")]
        case .description:
            [ShelfChoice(id: Choice.yes, title: "Has a description"), ShelfChoice(id: Choice.no, title: "Has no description")]
        case .genre, .author, .narrator, .series, .tag, .added: []
        case .custom(let field): fieldChoices(field)
        }
    }

    /// What can be asked of one of the owner's own fields, by its kind.
    private func fieldChoices(_ field: ShelfField) -> [ShelfChoice] {
        switch field.kind {
        case .text, .longText, .names, .series:
            return [
                ShelfChoice(id: Choice.contains, title: "Contains"), ShelfChoice(id: Choice.notContains, title: "Does not contain"),
                ShelfChoice(id: Choice.has, title: "Has a value"),
                ShelfChoice(id: Choice.none, title: "Has no value"),
            ]
        case .choice:
            var options = field.options
            // One the stored condition names that the list has since lost is still shown.
            if choice.hasPrefix(Choice.isOne), !options.contains(String(choice.dropFirst(Choice.isOne.count))) {
                options.append(String(choice.dropFirst(Choice.isOne.count)))
            }
            return options.map { ShelfChoice(id: Choice.isOne + $0, title: $0) } + [ShelfChoice(id: Choice.none, title: "No value")]
        case .number: return [ShelfChoice(id: Choice.atLeast, title: "At least"), ShelfChoice(id: Choice.atMost, title: "At most")]
        case .rating: return [ShelfChoice(id: Choice.atLeast, title: "Rated"), ShelfChoice(id: Choice.none, title: "Not rated")]
        case .yesNo:
            return [
                ShelfChoice(id: Choice.yes, title: "Yes"), ShelfChoice(id: Choice.no, title: "No"),
                ShelfChoice(id: Choice.none, title: "Not said"),
            ]
        case .date: return [ShelfChoice(id: Choice.from, title: "From"), ShelfChoice(id: Choice.to, title: "Up to")]
        case nil:
            return field.isGone
                ? [] : [ShelfChoice(id: Choice.has, title: "Has a value"), ShelfChoice(id: Choice.none, title: "Has no value")]
        }
    }

    /// Whether the value is a name or some words to type, or a day.
    public var showsText: Bool {
        guard let field = kind.field else { return kind.isName }
        return field.kind == .date || choice == Choice.contains || choice == Choice.notContains
    }

    /// What the name box says while it is empty.
    public var textPrompt: String {
        kind.field?.kind == .date ? "2026-03-14" : kind.title
    }

    /// Whether the value has a number: not a rating of "Not rated".
    public var showsNumber: Bool {
        switch kind {
        case .rating: choice == Choice.atLeast
        case .length, .pages, .year, .added: true
        case .custom(let field): field.kind == .number || (field.kind == .rating && choice == Choice.atLeast)
        default: false
        }
    }

    /// The words before the number, when no choice stands there: "In the last".
    public var prefix: String {
        kind == .added ? "In the last" : ""
    }

    /// The words after the number: "stars or more", "hours", "days". Empty for a year.
    public var unit: String {
        switch kind {
        case .rating: number == 1 ? "star or more" : "stars or more"
        case .length: number == 1 ? "hour" : "hours"
        case .pages: number == 1 ? "page" : "pages"
        case .added: number == 1 ? "day" : "days"
        case .custom(let field) where field.kind == .rating: number == 1 ? "star or more" : "stars or more"
        default: ""
        }
    }

    /// The numbers the kind allows.
    public var numberRange: ClosedRange<Double> {
        switch kind {
        case .rating: 1...5
        case .length: 0.25...1000
        case .pages: 1...100_000
        case .year: 1...9999
        case .custom(let field): field.kind == .rating ? 0.5...5 : -1_000_000_000_000...1_000_000_000_000
        default: 1...36_500
        }
    }

    /// How far a step of the number's stepper goes.
    public var numberStep: Double {
        switch kind {
        case .length: 0.5
        case .pages: 50
        case .custom(let field) where field.kind == .rating: 0.5
        default: 1
        }
    }

    /// Whether the number is a whole one: every number but a length in hours.
    public var numberIsWhole: Bool { kind != .length && kind.field == nil }

    /// The number as the kind allows it: in range, and whole unless it is of hours.
    func allowed(_ value: Double) -> Double {
        guard value.isFinite else { return numberRange.lowerBound }
        let whole = numberIsWhole ? value.rounded() : value
        return min(max(whole, numberRange.lowerBound), numberRange.upperBound)
    }

    /// Whether the row offers "is" and "is not".
    public var canNegate: Bool { kind.canNegate }

    /// The two ways a condition that can be turned round reads: "is" and "is not".
    public var negationChoices: [ShelfChoice] {
        [ShelfChoice(id: Choice.isWord, title: "is"), ShelfChoice(id: Choice.isNotWord, title: "is not")]
    }

    /// The id of the one of `negationChoices` that is chosen.
    public var negationChoice: String { isNegated ? Choice.isNotWord : Choice.isWord }

    // MARK: What it asks of a book

    /// The condition the row stands for; nil while it is not complete: a name kind
    /// with no name.
    public var condition: ShelfCondition? {
        if let kept { return kept }
        guard let plain = plainCondition else { return nil }
        return isNegated && canNegate ? .not(plain) : plain
    }

    /// The condition before it is turned round.
    private var plainCondition: ShelfCondition? {
        let name = text.trimmedOrNil
        let whole = Int(allowed(number))
        switch kind {
        case .format: return ShelfFormat(rawValue: choice).map(ShelfCondition.format)
        case .status: return ReadStatus(rawValue: choice).map(ShelfCondition.status)
        case .genre: return name.map(ShelfCondition.genre)
        case .genreGroup: return GenreGroup(rawValue: choice).map(ShelfCondition.genreGroup)
        case .author: return name.map(ShelfCondition.author)
        case .narrator: return name.map(ShelfCondition.narrator)
        case .series: return name.map(ShelfCondition.series)
        case .tag: return name.map(ShelfCondition.tag)
        case .rating: return choice == Choice.unrated ? .unrated : .ratingAtLeast(whole)
        case .length:
            return choice == Choice.longer ? .longerThan(hours: allowed(number)) : .shorterThan(hours: allowed(number))
        case .pages: return choice == Choice.more ? .morePagesThan(whole) : .fewerPagesThan(whole)
        case .year: return choice == Choice.to ? .yearTo(whole) : .yearFrom(whole)
        case .added: return .addedWithin(days: whole)
        case .onAudible: return .onAudible(choice != Choice.no)
        case .inASeries: return .inASeries(choice != Choice.no)
        case .description: return .hasDescription(choice != Choice.no)
        case .custom(let field):
            if field.isGone { return kept }
            if choice == Choice.notContains {
                return text.trimmedOrNil.map { .not(.custom(field: field.id, test: .contains($0))) }
            }
            return fieldTest(field).map { .custom(field: field.id, test: $0) }
        }
    }

    /// What the row asks of one of the owner's own fields; nil while it is not complete:
    /// no words to look for, or a day that is not one.
    private func fieldTest(_ field: ShelfField) -> CustomTest? {
        if choice == Choice.has { return .hasValue(true) }
        if choice == Choice.none { return .hasValue(false) }
        switch field.kind {
        case .text, .longText, .names, .series: return text.trimmedOrNil.map(CustomTest.contains)
        case .choice:
            return choice.hasPrefix(Choice.isOne) ? .isExactly(String(choice.dropFirst(Choice.isOne.count))) : nil
        case .number: return choice == Choice.atMost ? .atMost(allowed(number)) : .atLeast(allowed(number))
        case .rating: return .starsAtLeast((allowed(number) * 2).rounded() / 2)
        case .yesNo: return .saysYes(choice != Choice.no)
        case .date:
            guard let day = text.trimmedOrNil, CustomValue.isDay(day) else { return nil }
            return choice == Choice.to ? .dayUpTo(day) : .dayFrom(day)
        case nil: return nil
        }
    }
}

/// The state of the sheet that makes or changes a smart shelf. It decides everything
/// the sheet shows; the shelf is stored by the model when it is saved, and not before.
@MainActor @Observable
public final class ShelfEditor {
    @ObservationIgnored private unowned let model: AppModel
    /// The stored shelf being changed; nil for a new one.
    @ObservationIgnored private let shelfId: Int64?
    @ObservationIgnored private var nextRowId = 1
    /// Changes with every count asked for: an older answer is not the one wanted.
    @ObservationIgnored private var countGeneration = 0

    init(model: AppModel, shelf: SmartShelf?) {
        self.model = model
        shelfId = shelf?.id
        title = shelf == nil ? "New Smart Shelf" : "Edit Smart Shelf"
        name = shelf?.name ?? ""
        matchesAll = shelf?.matchesAll ?? true
        for condition in shelf?.conditions ?? [] {
            conditions.append(
                ShelfConditionRow(
                    id: nextRowId, condition: condition, fields: model.customFields, suggestions: model.shelfSuggestions(for:)))
            nextRowId += 1
        }
        // A new shelf has no conditions and holds nothing: there is nothing to ask.
        if shelf == nil { matchCount = 0 } else { recount() }
    }

    public let title: String
    public var name: String
    /// True when a book must meet every condition; false when any one will do.
    public var matchesAll: Bool {
        didSet {
            if matchesAll != oldValue { recount() }
        }
    }

    public let matchChoices = [
        ShelfMatchChoice(matchesAll: true, title: "All of these"),
        ShelfMatchChoice(matchesAll: false, title: "Any of these"),
    ]

    /// The kinds a condition can be, in the menu's order: those every library has, then
    /// the owner's own fields.
    public var kinds: [ShelfConditionKind] {
        ShelfConditionKind.allCases + model.customFields.map { .custom(ShelfField($0)) }
    }

    /// The kinds a row's menu offers: all of them, and the row's own when it is of a
    /// field the library no longer has.
    public func kinds(for row: ShelfConditionRow) -> [ShelfConditionKind] {
        kinds.contains(row.kind) ? kinds : kinds + [row.kind]
    }

    public private(set) var conditions: [ShelfConditionRow] = []

    // MARK: Changing the conditions

    /// Adds a condition of this kind after the others, with the kind's first value.
    public func addCondition(_ kind: ShelfConditionKind) {
        conditions.append(ShelfConditionRow(id: nextRowId, kind: kind, suggestions: model.shelfSuggestions(for: kind)))
        nextRowId += 1
        recount()
    }

    public func removeCondition(_ id: Int) {
        conditions.removeAll { $0.id == id }
        recount()
    }

    /// Makes the condition one of another kind, in the same place, with that kind's
    /// first value.
    public func setKind(_ kind: ShelfConditionKind, for id: Int) {
        change(id) { row in
            guard row.kind != kind else { return }
            row = ShelfConditionRow(id: id, kind: kind, suggestions: model.shelfSuggestions(for: kind))
        }
    }

    /// Chooses one of the condition's fixed values, by its id. One it does not have
    /// changes nothing.
    public func setChoice(_ choice: String, for id: Int) {
        change(id) { row in
            if row.choices.contains(where: { $0.id == choice }) { row.choice = choice }
        }
    }

    public func setText(_ text: String, for id: Int) {
        change(id) { $0.text = text }
    }

    /// Sets the condition's number, brought within what its kind allows.
    public func setNumber(_ number: Double, for id: Int) {
        change(id) { $0.number = $0.allowed(number) }
    }

    /// Turns the condition round ("is not"), or back. A kind that cannot be turned round
    /// is left as it is.
    public func setNegated(_ negated: Bool, for id: Int) {
        change(id) { row in
            if row.canNegate { row.isNegated = negated }
        }
    }

    private func change(_ id: Int, _ body: (inout ShelfConditionRow) -> Void) {
        guard let index = conditions.firstIndex(where: { $0.id == id }) else { return }
        let before = conditions[index]
        // A changed row says what it now shows, not what was stored (a gone field's is kept).
        if !(conditions[index].kind.field?.isGone ?? false) { conditions[index].kept = nil }
        body(&conditions[index])
        if conditions[index].condition != before.condition { recount() }
    }

    // MARK: What it would hold

    /// The shelf as it would be stored now: the conditions that are complete.
    var shelf: SmartShelf {
        SmartShelf(id: shelfId, name: name, matchesAll: matchesAll, conditions: conditions.compactMap(\.condition))
    }

    /// How many books the shelf would hold now, as the library last answered; nil
    /// until it has answered once.
    private var matchCount: Int?

    /// "No books match", "1 book matches", "23 books match". While the library is
    /// working it out again, the last answer stays. Empty until it has answered once.
    public var matchText: String {
        switch matchCount {
        case nil: ""
        case 0: "No books match"
        case 1: "1 book matches"
        case let count?: "\(count) books match"
        }
    }

    /// Asks the library how many books the shelf would hold now.
    private func recount() {
        countGeneration += 1
        let generation = countGeneration
        let shelf = shelf
        model.spawn { [weak self, model] in
            let count = await model.shelfCount(shelf)
            guard let self, let count, generation == self.countGeneration else { return }
            self.matchCount = count
        }
    }

    // MARK: Saving

    /// True while the shelf is being stored.
    public var isBusy: Bool {
        model.busyLabel != nil
    }

    /// Whether the shelf can be stored: it has a name that is not blank, and at least
    /// one condition that is complete. A name another shelf has is allowed.
    public var canSave: Bool {
        !isBusy && name.trimmedOrNil != nil && conditions.contains { $0.condition != nil }
    }

    /// Stores the shelf, shows its books and closes the sheet.
    public func save() async {
        guard canSave else { return }
        await model.saveShelf(shelf, from: self)
    }

    /// Closes the sheet. Nothing is stored.
    public func cancel() {
        model.closeShelfEditor()
    }
}
