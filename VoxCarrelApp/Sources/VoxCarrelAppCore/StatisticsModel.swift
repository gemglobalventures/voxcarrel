import Foundation
import Observation
import VoxCarrelCore

/// What the Statistics page is worked out from, read from the library in one go.
public struct StatisticsRead: Sendable {
    public var readings: [Reading] = []
    /// The books of the library that are not hidden, owned or not, by id.
    public var books: [Int64: Book] = [:]
    public var audioBookIds: Set<Int64> = []
    public var comicBookIds: Set<Int64> = []
    /// The names of the formats of each book's files.
    public var formats: [Int64: Set<String>] = [:]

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

    public static func question(count: Int, day: Date) -> String {
        "\(count) books are marked finished on \(dayText(day)). Were they all read that day?"
    }

    public static func marked(_ count: Int) -> String {
        "\(count) dates marked unknown."
    }

    public static func readIn(_ year: Int?) -> String {
        year.map { "Books read in \(String($0))" } ?? "Books read"
    }

    public static func dayText(_ day: Date) -> String {
        day.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "en_GB")))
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
    /// The years that have a reading with a known date, newest first.
    public private(set) var years: [Int] = []
    /// The year shown; nil for all time. Starts at the newest year with readings.
    public var year: Int? {
        didSet { if year != oldValue { work() } }
    }
    public private(set) var reading = ReadingFigures.make(
        year: nil, readings: [], books: [:], audioBookIds: [], comicBookIds: [])
    public private(set) var library = LibraryFigures.make(books: [], formats: [:])
    /// Days with many books marked finished, each offered once: a day dismissed or acted
    /// on is not offered again.
    public private(set) var crowded: [CrowdedDay] = []
    /// What the last Mark Their Dates Unknown did, for the page to say and Put Back to undo.
    public private(set) var marked: Marked?
    /// Whether the figures have been read yet.
    public private(set) var isLoaded = false

    public struct Marked: Equatable {
        public var readingIds: [Int64]
        public var dates: [Int64: Date]
    }

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var read = StatisticsRead()
    @ObservationIgnored private var yearChosen = false
    @ObservationIgnored private let calendar = Calendar.current

    static let doneKey = "statisticsCrowdedDaysDone"

    public init(model: AppModel) {
        self.model = model
    }

    public var canPutBack: Bool { marked != nil }

    /// Reads the library again and works the figures out.
    public func reload() async {
        guard let model, let worker = model.worker, let fresh = try? await worker.statisticsRead() else { return }
        read = fresh
        years = ReadingFigures.years(in: fresh.readings, calendar: calendar)
        if !yearChosen {
            yearChosen = true
            year = years.first
        } else if let year, !years.contains(year) {
            self.year = years.first
        }
        isLoaded = true
        work()
    }

    private func work() {
        reading = ReadingFigures.make(
            year: year, readings: read.readings, books: read.books, audioBookIds: read.audioBookIds,
            comicBookIds: read.comicBookIds, calendar: calendar)
        library = LibraryFigures.make(books: Array(read.books.values), formats: read.formats, calendar: calendar)
        let done = doneDays
        crowded = CrowdedDays.find(in: countedReadings, calendar: calendar)
            .filter { !done.contains($0.day.timeIntervalSince1970) }
    }

    /// The readings of books the library has, leaving out wished ones.
    private var countedReadings: [Reading] {
        read.readings.filter { reading in read.books[reading.bookId].map { $0.notOwned != .wished } ?? false }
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

    public func showFiveStars() {
        show(reading.highestRated.filter { read.books[$0]?.rating == 5 }, titled: "Five stars")
    }

    // MARK: Crowded days

    private var doneDays: Set<Double> {
        Set((model?.defaults.array(forKey: Self.doneKey) as? [Double]) ?? [])
    }

    private func settle(_ day: CrowdedDay) {
        guard let model else { return }
        var done = doneDays
        done.insert(day.day.timeIntervalSince1970)
        model.defaults.set(done.sorted(), forKey: Self.doneKey)
    }

    /// "They Were": the day is left as it is and not offered again.
    public func dismiss(_ day: CrowdedDay) {
        settle(day)
        work()
    }

    /// "Mark Their Dates Unknown": the readings of that day keep their place but lose the day.
    public func markUnknown(_ day: CrowdedDay) async {
        guard let model, let worker = model.worker else { return }
        var dates: [Int64: Date] = [:]
        for reading in read.readings where day.readingIds.contains(reading.id) {
            if let finished = reading.finished { dates[reading.id] = finished }
        }
        do {
            try await worker.setDateUnknown(true, forReadings: day.readingIds, restoring: [:])
        } catch {
            model.show(error)
            return
        }
        marked = Marked(readingIds: day.readingIds, dates: dates)
        settle(day)
        await reload()
    }

    /// Puts back what the last `markUnknown` changed, with the dates it kept.
    public func putBack() async {
        guard let model, let worker = model.worker, let marked else { return }
        do {
            try await worker.setDateUnknown(false, forReadings: marked.readingIds, restoring: marked.dates)
        } catch {
            model.show(error)
            return
        }
        self.marked = nil
        await reload()
    }
}

extension AppModel {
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
