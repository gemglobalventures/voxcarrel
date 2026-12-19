import Foundation
import Observation
import VoxCarrelCore

/// What the Statistics page is worked out from, read from the library in one go.
public struct StatisticsRead: Sendable {
    public var readings: [Reading] = []
    /// The owner's sittings with books, those of hidden books too: `books` says which count.
    public var sessions: [ReadingSession] = []
    /// The books of the library that are not hidden, by id.
    public var books: [Int64: Book] = [:]
    /// The books the sidebar lists as audiobooks, as ebooks and as comics: by their files
    /// and their copies, so that a figure is the list it opens.
    public var audioBookIds: Set<Int64> = []
    public var ebookBookIds: Set<Int64> = []
    public var comicBookIds: Set<Int64> = []
    /// The names of the formats of each book's files.
    public var formats: [Int64: Set<String>] = [:]
    /// The size on disk of each book's files, in bytes; a file not found counts nothing.
    public var bytes: [Int64: Int64] = [:]
    /// The people of the library who are not removed, the owner first.
    public var patrons: [Patron] = []
    /// The goal of the owner and of each person, where one is set.
    public var goals: [ReadingsOf: ReadingGoal] = [:]
    /// When each mark of the owner and of each person was made.
    public var markDates: [ReadingsOf: [Date?]] = [:]

    public init() {}
}

/// The books a figure of the Statistics page opened, and what to call them.
public struct StatisticsPick: Equatable, Sendable {
    public var title: String
    public var bookIds: [Int64]

    public init(title: String, bookIds: [Int64]) {
        self.title = title
        self.bookIds = bookIds
    }
}

/// The words of the Statistics page.
public enum StatisticsText {
    public static let title = "Statistics"
    public static let allTime = "All Time"
    public static let nothingRead =
        "Nothing read yet. Mark a book finished, or bring in your history with File ▸ Import From ▸ Reading History."
    public static let theyWere = "They Were"
    public static let markUnknown = "Mark Their Dates Unknown"
    public static let putBack = "Put Back"
    /// Heads the figures of what the library holds.
    public static let yourLibrary = "Your Library"
    /// The last choice of the person picker: the readings of all.
    public static let everyone = "Everyone"

    /// "Nothing read by Maya yet."
    public static func nothingReadBy(_ name: String) -> String {
        "Nothing read by \(name) yet."
    }

    /// "Nothing read in 2026.", or for all time "Nothing read in this time."
    public static func nothingReadIn(_ year: Int?) -> String {
        "Nothing read in \(year.map(String.init) ?? "this time")."
    }

    /// The library's size on disk as Finder writes a file's: "1.2 TB".
    public static func diskSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "and 12 with no date", under the all-time figures.
    public static func withNoDate(_ count: Int) -> String {
        "and \(count) with no date"
    }

    public static func question(count: Int, day: Date) -> String {
        "\(count) books are marked finished on \(dayText(day)). Were they all read that day?"
    }

    public static func marked(_ count: Int) -> String {
        "\(count) dates marked unknown."
    }

    public static func readIn(_ year: Int?) -> String {
        year.map { "Books read in \(String($0))" } ?? "Books read"
    }

    public static func listenedTo(_ year: Int?) -> String {
        year.map { "Listened to in \(String($0))" } ?? "Listened to"
    }

    public static func readOnThePage(_ year: Int?) -> String {
        year.map { "Read on the page in \(String($0))" } ?? "Read on the page"
    }

    /// A day as the Mac's language and region write it: "2 December 2026", "December 2, 2026".
    public static func dayText(_ day: Date, locale: Locale = .current) -> String {
        day.formatted(.dateTime.day().month(.wide).year().locale(locale))
    }

    /// "from 12 of 40 books", under a figure that rests on only some of the readings.
    public static func fromBooks(_ some: Int, of all: Int) -> String {
        "from \(some) of \(all) books"
    }
}

/// The figures of the Statistics page: what has been read in a year or in all time, and
/// what the library holds, worked out from one read of the library.
@MainActor @Observable
public final class StatisticsModel {
    /// The people of the library who are not removed, the owner first.
    public private(set) var patrons: [Patron] = []
    /// Whose readings the reading figures, the years and the crowded days are of. What the
    /// library holds does not depend on it.
    public var who: ReadingsOf = .owner {
        didSet {
            guard who != oldValue else { return }
            let shown = year
            workYears(restoringPicked: true)
            // A year that moved has worked the reading figures out already.
            if year == shown { workReading() }
        }
    }
    /// Whether the library has someone besides the owner, so that the page offers a choice of person.
    public var showsPeople: Bool { patrons.count > 1 }
    /// The years that have a reading with a known date, newest first.
    public private(set) var years: [Int] = []
    /// The year shown; nil for all time. Starts at the newest year with readings.
    public var year: Int? {
        didSet {
            if !movingYear { pickedYear = year }
            if year != oldValue { workReading() }
        }
    }
    public private(set) var reading = ReadingFigures.make(
        year: nil, readings: [], books: [:], audioBookIds: [], comicBookIds: [])
    public private(set) var library = LibraryFigures.make(
        books: [], formats: [:], audioBookIds: [], ebookBookIds: [], comicBookIds: [])
    /// Days with many books marked finished, each offered once: a day dismissed or acted
    /// on is not offered again.
    public private(set) var crowded: [CrowdedDay] = []
    /// What the last Mark Their Dates Unknown did, for the page to say and Put Back to undo.
    public private(set) var marked: Marked?
    /// Whether the figures have been read yet.
    public private(set) var isLoaded = false
    /// The badges of the person picked; none for everyone together.
    public private(set) var badges: [Badge: EarnedBadge] = [:]
    /// How far the person picked is towards the badges they have not got, in the year
    /// shown (this year for all years).
    public private(set) var progress: [Badge: BadgeProgress] = [:]
    /// The goal of the person picked, if they have one.
    public private(set) var goal: ReadingGoal?
    /// The hours the owner sat with books in the year shown; nil when there are none, and
    /// for another person or everyone: the sessions are the owner's.
    public private(set) var timeSpent: TimeSpent?
    /// What Quill says about the year shown.
    public private(set) var fact = ""
    /// The books the person picked has finished this year, which the goal counts.
    public private(set) var booksThisYear = 0
    /// Whether the person picked has badges and a goal: not everyone together.
    public var showsBadges: Bool { who != .everyone }

    public struct Marked: Equatable {
        public var readingIds: [Int64]
        public var dates: [Int64: Date]
        /// The year the page showed before: Put Back goes back to it.
        public var year: Int?
        /// Whose readings they are: Put Back is offered while their figures are shown.
        public var who: ReadingsOf
    }

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var read = StatisticsRead()
    @ObservationIgnored private var yearChosen = false
    @ObservationIgnored private let calendar = Calendar.current

    /// Where the days dealt with are remembered: one list for each library.
    private var doneKey: String? {
        model?.worker.map { "statisticsCrowdedDaysDone.\($0.libraryRoot.path)" }
    }

    /// A day as year-month-day text, so that it does not depend on a time of day. Another
    /// person's day is kept apart from the owner's: "p12/2026-3-3".
    private func dayKey(_ day: Date, of who: ReadingsOf) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        let text = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        if case .patron(let id) = who { return "p\(id)/\(text)" }
        return text
    }

    public init(model: AppModel) {
        self.model = model
    }

    /// What the last Mark Their Dates Unknown did, while the figures of the person it was
    /// done for are shown.
    private var shownMarked: Marked? {
        marked?.who == who ? marked : nil
    }

    public var canPutBack: Bool { shownMarked != nil }

    /// "68 dates marked unknown.", for as long as there is something to put back and the
    /// figures of the person it was done for are shown.
    public var markedMessage: String? {
        shownMarked.map { StatisticsText.marked($0.readingIds.count) }
    }

    /// What the page says when the person picked has read nothing: only the owner is told
    /// to bring in a history, and another person is named.
    public var nothingReadText: String {
        switch who {
        case .owner: return StatisticsText.nothingRead
        case .everyone: return StatisticsText.nothingReadIn(year)
        case .patron:
            guard let name = patrons.first(where: { !$0.isOwner && $0.readingsOf == who })?.name else {
                return StatisticsText.nothingReadIn(year)
            }
            return StatisticsText.nothingReadBy(name)
        }
    }

    /// Forgets everything of the library that was shown: for when another is opened.
    func reset() {
        marked = nil
        yearChosen = false
        read = StatisticsRead()
        isLoaded = false
        patrons = []
        who = .owner
        years = []
        year = nil
        work()
    }

    /// Where the library is read from; the worker's own read unless a test gives another.
    @ObservationIgnored var reader: (@Sendable () async throws -> StatisticsRead)?

    /// Reads the library again and works the figures out. False when it could not be read.
    @discardableResult
    public func reload() async -> Bool {
        guard let model else { return false }
        let fresh: StatisticsRead
        do {
            if let reader {
                fresh = try await reader()
            } else if let worker = model.worker {
                fresh = try await worker.statisticsRead()
            } else {
                return false
            }
        } catch {
            return false
        }
        read = fresh
        patrons = fresh.patrons
        forgetMarkedSinceDated()
        // A person no longer in the library gives way to the owner.
        if case .patron(let id) = who, !patrons.contains(where: { $0.id == id }) {
            who = .owner
        }
        if !yearChosen {
            years = yearsOffered
            yearChosen = true
            year = years.first
        } else {
            workYears()
        }
        isLoaded = true
        work()
        return true
    }

    /// A reading marked unknown that has a date again (changed by hand, or taken from an
    /// import) is not put back, so it is no longer counted as marked; with none left there
    /// is nothing to put back. A reading the read does not hold is kept: Core puts back
    /// only a line that is still unknown.
    private func forgetMarkedSinceDated() {
        guard var marked else { return }
        let dated = Set(read.readings.filter { $0.finished != nil }.map(\.id))
        marked.readingIds.removeAll { dated.contains($0) }
        self.marked = marked.readingIds.isEmpty ? nil : marked
    }

    /// The year last picked, kept while the year shown has moved away from it.
    @ObservationIgnored private var pickedYear: Int?
    @ObservationIgnored private var movingYear = false

    /// The sessions that count for the person picked: the owner's, of books not hidden.
    private var countedSessions: [ReadingSession] {
        who == .owner ? read.sessions.filter { read.books[$0.bookId] != nil } : []
    }

    /// The years with a reading of the person picked, or a session, newest first.
    private var yearsOffered: [Int] {
        Set(ReadingFigures.years(in: countedReadings, calendar: calendar))
            .union(TimeSpent.years(in: countedSessions, calendar: calendar)).sorted(by: >)
    }

    /// The years of the readings of the person picked; the year shown moves to the newest of
    /// them when they have none in it. On a change of person, the year last picked comes
    /// back when the person has readings in it.
    private func workYears(restoringPicked: Bool = false) {
        years = yearsOffered
        var wanted = year
        if restoringPicked, let pickedYear, years.contains(pickedYear) { wanted = pickedYear }
        if let shown = wanted, !years.contains(shown) { wanted = years.first }
        guard wanted != year else { return }
        movingYear = true
        year = wanted
        movingYear = false
    }

    /// Works everything out again from the read: for when the read is new.
    private func work() {
        library = LibraryFigures.make(
            books: Array(read.books.values), formats: read.formats, bytes: read.bytes, audioBookIds: read.audioBookIds,
            ebookBookIds: read.ebookBookIds, comicBookIds: read.comicBookIds, calendar: calendar)
        workReading()
    }

    /// Works out what was read in the year shown: for when only the year has changed, since
    /// what the library holds does not depend on it.
    private func workReading() {
        reading = ReadingFigures.make(
            year: year, readings: read.readings, books: read.books, audioBookIds: read.audioBookIds,
            comicBookIds: read.comicBookIds, of: who, calendar: calendar)
        let spent = TimeSpent.make(year: year, sessions: countedSessions, calendar: calendar)
        timeSpent = spent.sessions > 0 ? spent : nil
        workBadges()
        // A day is crowded for one person: under Everyone none is offered.
        guard who != .everyone else {
            crowded = []
            return
        }
        let done = doneDays
        crowded = CrowdedDays.find(in: countedReadings, calendar: calendar)
            .filter { !done.contains(dayKey($0.day, of: who)) }
    }

    /// Works out Quill's fact, the badges and the goal of the person picked, for the year shown.
    private func workBadges() {
        fact = QuillFacts.year(seconds: reading.hours.total * 3600, pages: reading.pages.total, year: year)
        guard showsBadges else {
            badges = [:]
            progress = [:]
            goal = nil
            return
        }
        goal = read.goals[who]
        let thisYear = calendar.component(.year, from: .now)
        booksThisYear = countedReadings.filter { $0.finished.map { calendar.component(.year, from: $0) } == thisYear }.count
        let marks = read.markDates[who] ?? []
        badges = Badges.earned(
            readings: read.readings, books: read.books, audioBookIds: read.audioBookIds, markDates: marks, goal: goal,
            of: who, calendar: calendar)
        progress = Badges.progress(
            readings: read.readings, books: read.books, audioBookIds: read.audioBookIds, markDates: marks, goal: goal,
            of: who, year: year ?? calendar.component(.year, from: .now), calendar: calendar)
    }

    /// A book's title, for the book that earned a badge.
    public func title(of bookId: Int64) -> String? { read.books[bookId]?.title }

    /// What Quill says on the Badges page: how many so far, and what the goal still needs.
    public var badgesSummary: String {
        BadgeText.summary(earned: badges.count, booksToGoal: goal.map { max(0, $0.books - booksThisYear) })
    }

    /// Sets the goal of the person picked to so many books a year; nil takes it away. A
    /// goal already set keeps the year it was first set, so Goal Met counts from then.
    public func setGoal(books: Int?) async {
        guard showsBadges, let worker = model?.worker else { return }
        let since = goal?.since ?? calendar.component(.year, from: .now)
        let new = books.flatMap { $0 > 0 ? ReadingGoal(books: $0, since: since) : nil }
        let who = who
        try? await worker.setReadingGoal(new, for: who)
        read.goals[who] = new
        workBadges()
        await model?.reloadAll()
    }

    /// What the figures were worked out from, for the library card to be made from the
    /// same read.
    var source: StatisticsRead { read }

    /// The readings of the person picked that count (`ReadingFigures.counted`).
    private var countedReadings: [Reading] {
        ReadingFigures.counted(read.readings, books: read.books, of: who, calendar: calendar)
    }

    // MARK: Opening books

    /// Opens those books in the book list.
    public func show(_ counted: Counted) {
        show(counted.bookIds, titled: counted.name)
    }

    public func show(_ bookIds: [Int64], titled title: String) {
        guard let model, !bookIds.isEmpty else { return }
        model.showStatisticsBooks(StatisticsPick(title: title, bookIds: bookIds))
    }

    /// One book, by its own title.
    public func show(book id: Int64) {
        show([id], titled: read.books[id]?.title ?? "Book")
    }

    /// The title of a book the figures name; empty for one the library no longer has.
    public func title(ofBook id: Int64) -> String {
        read.books[id]?.title ?? ""
    }

    /// The books the reading figures are of.
    public func showReadings() {
        let byId = Dictionary(uniqueKeysWithValues: read.readings.map { ($0.id, $0.bookId) })
        var seen: Set<Int64> = []
        let ids = reading.readingIds.compactMap { byId[$0] }.filter { seen.insert($0).inserted }
        show(ids, titled: StatisticsText.readIn(year))
    }

    /// The books behind the hours: the readings counted as listening.
    public func showListened() {
        show(reading.hoursBookIds, titled: StatisticsText.listenedTo(year))
    }

    /// The books behind the pages: the readings counted as pages.
    public func showReadOnThePage() {
        show(reading.pagesBookIds, titled: StatisticsText.readOnThePage(year))
    }

    /// Opens one of the sidebar's own lists, for a figure of the library that is that list.
    public func showList(_ item: SidebarItem) {
        model?.sidebarSelection = item
    }

    public func showFiveStars() {
        show(reading.highestRated.filter { read.books[$0]?.rating == 5 }, titled: "Five stars")
    }

    // MARK: Crowded days

    private var doneDays: Set<String> {
        guard let key = doneKey else { return [] }
        return Set(model?.defaults.stringArray(forKey: key) ?? [])
    }

    private func settle(_ day: CrowdedDay, of who: ReadingsOf) {
        guard let model, let key = doneKey else { return }
        var done = doneDays
        done.insert(dayKey(day.day, of: who))
        model.defaults.set(done.sorted(), forKey: key)
    }

    /// "They Were": the day is left as it is and not offered again.
    public func dismiss(_ day: CrowdedDay) {
        settle(day, of: who)
        work()
    }

    /// "Mark Their Dates Unknown": the readings of that day keep their place but lose the day.
    public func markUnknown(_ day: CrowdedDay) async {
        guard let model, let worker = model.worker else { return }
        var dates: [Int64: Date] = [:]
        for reading in read.readings where day.readingIds.contains(reading.id) {
            if let finished = reading.finished { dates[reading.id] = finished }
        }
        // The person and year shown now: another may be picked while the dates are marked.
        let shown = year, who = who
        do {
            try await worker.setDateUnknown(true, forReadings: day.readingIds, restoring: [:])
        } catch {
            model.show(error)
            return
        }
        marked = Marked(readingIds: day.readingIds, dates: dates, year: shown, who: who)
        settle(day, of: who)
        await reloadWithLibrary()
    }

    /// Puts back what the last `markUnknown` changed, with the dates it kept.
    public func putBack() async {
        guard let model, let worker = model.worker, let marked = shownMarked else { return }
        do {
            try await worker.setDateUnknown(false, forReadings: marked.readingIds, restoring: marked.dates)
        } catch {
            model.show(error)
            return
        }
        self.marked = nil
        await reloadWithLibrary()
        // Back to the year that was shown before the dates were marked, when it has readings again.
        if marked.year.map(years.contains) ?? true { year = marked.year }
    }

    /// Reads the library again for its lists and for this page: once, when the page is shown.
    private func reloadWithLibrary() async {
        guard let model else { return }
        await model.reloadAll()
        if !model.showsStatistics { await reload() }
    }
}

extension AppModel {
    /// Whether the Statistics page, or a list of books one of its figures opened, is shown:
    /// then `reloadAll` reads its figures again too.
    var showsStatistics: Bool {
        sidebarSelection == .statistics || sidebarSelection == .statisticsBooks || sidebarSelection == .badges
    }

    /// Shows the books of one figure of the Statistics page in the book list, with a way
    /// back to the page.
    func showStatisticsBooks(_ pick: StatisticsPick) {
        statisticsPick = pick
        if sidebarSelection == .statisticsBooks {
            browseChanged()
        } else {
            sidebarSelection = .statisticsBooks
        }
    }
}
