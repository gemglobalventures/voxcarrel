import CoreGraphics
import Foundation
import ImageIO
import Observation
import VoxCarrelCore

/// Every sentence of the library card's sheet.
public enum LibraryCardText {
    public static let menuTitle = "Make a Library Card…"
    public static let heading = "Library Card"
    public static let myLibrary = "My Library"
    public static let titlesLabel = "Titles"
    public static let nameLabel = "Name"
    public static let shuffleTitle = "Shuffle"
    public static let copyTitle = "Copy"
    public static let saveTitle = "Save…"
    public static let doneTitle = "Done"
    public static let savePanelMessage = "Saves the card as a picture. Nothing is sent anywhere."
    public static let notRead = "VoxCarrel could not read the library for the card. Try again in a moment."
    public static let nothingSent = "The picture is drawn on this Mac. Nothing is sent anywhere."

    /// "VoxCarrel Library Card 2026.png", "VoxCarrel Library Card 2026 Maya.png" for a
    /// person's card, or "VoxCarrel Library Card.png".
    public static func fileName(for kind: LibraryCardContent.Kind, name: String? = nil) -> String {
        switch kind {
        case .year(let year): "VoxCarrel Library Card \(year)\(name.map { " \($0)" } ?? "").png"
        case .library: "VoxCarrel Library Card.png"
        }
    }

    /// "2026 has 3 dated books, so the library card is shown first.": said when the card
    /// opened on the library because the newest year was thin.
    public static func thinYear(_ year: Int, books: Int) -> String {
        "\(year) has \(books) dated \(books == 1 ? "book" : "books"), so the library card is shown first."
    }

    /// "Only 3 books have a date in 2026. The library card may make a fuller picture.": said
    /// beside a thin year's card while it is shown.
    public static func thinYearShown(_ year: Int, books: Int) -> String {
        "Only \(books) \(books == 1 ? "book has" : "books have") a date in \(year). The library card may make a fuller picture."
    }
}

enum LibraryCardError: LocalizedError {
    case notDrawn

    var errorDescription: String? { "The card could not be drawn." }
}

/// A library card being made: which card, what is left out or changed on it, and the card
/// as it will be saved. It is made from the figures the Statistics page already has; it
/// reads nothing more of the library but the covers of the five books on it.
@MainActor @Observable
public final class LibraryCardSession {
    /// A book that can be put on the card in place of one of its covers.
    public struct Candidate: Equatable, Identifiable, Sendable {
        public var id: Int64
        public var title: String
        public var author: String
    }

    public var kind: LibraryCardContent.Kind {
        didSet {
            guard kind != oldValue else { return }
            // Covers chosen for one card are not those of another; what is left out stays left out.
            startedOnLibraryBecauseThin = nil
            candidates = candidateBooks()
            choices.covers = nil
        }
    }
    public var choices: LibraryCardContent.Choices {
        didSet { rebuild() }
    }
    public private(set) var content: LibraryCardContent
    /// The years that have a reading with a known date, newest first.
    public let years: [Int]
    /// Whose readings a year's card is of: the person picked on the Statistics page.
    public let who: ReadingsOf
    /// The name of the person a year's card is for; nil for the owner and for everyone.
    public let personName: String?
    /// Said beside the picker when the year shown is too thin to make much of a card, or
    /// when the card opened on the library because the newest year was.
    public var thinYearNote: String? {
        switch kind {
        case .year(let year):
            let figures = figures(forYear: year)
            return LibraryCardContent.yearIsThin(figures) ? LibraryCardText.thinYearShown(year, books: figures.books) : nil
        case .library:
            return startedOnLibraryBecauseThin
        }
    }
    /// Whether the picture has every cover it will have: copying or saving before then
    /// would give placeholders.
    public private(set) var coversReady = false
    /// The card as it will be saved.
    public private(set) var preview: CGImage?
    /// The books that can stand in for a cover on this card, by title.
    public private(set) var candidates: [Candidate] = []
    /// The covers the card is drawn with, once read.
    public private(set) var covers: [Int64: LibraryCardPicture.Cover] = [:]

    private var startedOnLibraryBecauseThin: String?
    @ObservationIgnored private var shareFolder: URL?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let source: StatisticsRead
    @ObservationIgnored private let libraryFigures: LibraryFigures
    @ObservationIgnored private let calendar = Calendar.current
    @ObservationIgnored private var yearFigures: [Int: ReadingFigures] = [:]
    @ObservationIgnored private var seed: UInt64 = 0
    /// Books whose cover has been looked for, found or not.
    @ObservationIgnored private var looked: Set<Int64> = []

    /// - Parameter start: The card to open on; nil for the newest year, or the library
    ///   card when that year is thin or there is none.
    init(model: AppModel, start: LibraryCardContent.Kind? = nil) {
        let stats = model.statistics
        self.model = model
        source = stats.source
        libraryFigures = stats.library
        years = stats.years
        who = stats.who
        if case .patron(let id) = stats.who {
            personName = stats.patrons.first { $0.id == id }?.name
        } else {
            personName = nil
        }
        kind = .library
        choices = .init()
        content = LibraryCardContent.library(figures: stats.library, books: [:])
        if let start {
            kind = start
        } else if let newest = years.first {
            let figures = figures(forYear: newest)
            if LibraryCardContent.yearIsThin(figures) {
                startedOnLibraryBecauseThin = LibraryCardText.thinYear(newest, books: figures.books)
            } else {
                kind = .year(newest)
            }
        }
        candidates = candidateBooks()
        rebuild()
    }

    private func figures(forYear year: Int) -> ReadingFigures {
        if let known = yearFigures[year] { return known }
        let made = ReadingFigures.make(
            year: year, readings: source.readings, books: source.books, audioBookIds: source.audioBookIds,
            comicBookIds: source.comicBookIds, of: who, calendar: calendar)
        yearFigures[year] = made
        return made
    }

    private func rebuild() {
        switch kind {
        case .year(let year):
            content = .year(
                year, figures: figures(forYear: year), readings: source.readings, books: source.books,
                of: who, name: personName, choices: choices, calendar: calendar)
        case .library:
            content = .library(figures: libraryFigures, books: source.books, choices: choices, shuffle: seed)
        }
        coversReady = content.coverBookIds.allSatisfy(looked.contains)
        redraw()
    }

    private func redraw() {
        preview = LibraryCardPicture.image(content, covers: covers)
    }

    /// The books the card can be given a cover from: the year's, or the library's.
    private func candidateBooks() -> [Candidate] {
        var ids: Set<Int64>
        switch kind {
        case .year(let year):
            ids = Set(
                ReadingFigures.counted(source.readings, books: source.books, of: who, calendar: calendar).compactMap { reading in
                    guard let finished = reading.finished, calendar.component(.year, from: finished) == year
                    else { return nil }
                    return reading.bookId
                })
        case .library:
            ids = Set(source.books.keys)
        }
        // Each title is lower-cased once, not at every comparison: a library may have thousands.
        return ids.compactMap { id in
            source.books[id].map { (key: $0.title.localizedLowercase, Candidate(id: id, title: $0.title, author: $0.authors.first ?? "")) }
        }
        .sorted { ($0.key, $0.1.id) < ($1.key, $1.1.id) }
        .map(\.1)
    }

    // MARK: Changing the card

    /// Puts this book on the card in the place of the cover at `index`. A book already
    /// on the card changes places with it. An index past the last cover adds one, up to five.
    public func swapCover(at index: Int, to bookId: Int64) {
        var ids = choices.covers ?? content.coverBookIds
        guard index >= 0 else { return }
        if index < ids.count {
            if let at = ids.firstIndex(of: bookId) { ids.swapAt(at, index) } else { ids[index] = bookId }
        } else if !ids.contains(bookId), ids.count < LibraryCardContent.coverCount {
            ids.append(bookId)
        } else {
            return
        }
        choices.covers = ids
    }

    /// Five other covers for the library card.
    public func shuffle() {
        guard kind == .library else { return }
        seed &+= 1
        choices.covers = nil
    }

    /// The box lines that can be ticked on this card: those on it and those left off, in the card's order.
    public var boxKeys: [String] {
        let order: [String]
        switch kind {
        case .year: order = ["BOOKS", "HOURS", "PAGES", "FIVE STARS"]
        case .library: order = ["BOOKS", "SERIES", "AUTHORS", "HOURS", "UNREAD"]
        }
        let present = Set(content.box.map(\.label)).union(choices.hidden)
        return order.filter(present.contains)
    }

    /// Whether this box line (or "titles") is left on the card.
    public func shows(_ key: String) -> Bool { !choices.hidden.contains(key) }

    public func set(_ key: String, shown: Bool) {
        if shown { choices.hidden.remove(key) } else { choices.hidden.insert(key) }
    }

    // MARK: Covers

    /// Reads the covers of the books on the card from the library and draws the card
    /// again with them. Books without a cover are drawn with the cover made for them.
    public func loadCovers() async {
        let wanted = content.coverBookIds.filter { !looked.contains($0) }
        guard !wanted.isEmpty else { coversReady = true; return }
        guard let worker = model?.worker else {
            looked.formUnion(wanted)
            coversReady = content.coverBookIds.allSatisfy(looked.contains)
            return
        }
        let found = await worker.coverData(for: wanted)
        for id in wanted {
            looked.insert(id)
            let book = source.books[id]
            covers[id] = LibraryCardPicture.Cover(
                image: found[id].flatMap(Self.decode), title: book?.title ?? "", authors: book?.authors ?? [])
        }
        coversReady = content.coverBookIds.allSatisfy(looked.contains)
        redraw()
    }

    /// A picture shrunk to what the card needs.
    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Out

    /// The person's name is in it while it is on the card.
    public var suggestedFileName: String {
        LibraryCardText.fileName(for: kind, name: shows(LibraryCardContent.nameKey) ? personName : nil)
    }

    /// The card as PNG data, as saved, copied and shared.
    public func png() -> Data? {
        LibraryCardPicture.png(content, covers: covers)
    }

    /// The card as a file in a folder of its own, for the share picker; the folder goes
    /// when the sheet closes.
    public func shareFile(named name: String) -> URL? {
        guard let data = png() else { return nil }
        do {
            let folder = try shareFolder ?? {
                let made = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
                return made
            }()
            shareFolder = folder
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Writes the card to a file as a PNG; says so in the window when it cannot.
    public func save(to url: URL) {
        do {
            guard let data = png() else { throw LibraryCardError.notDrawn }
            try data.write(to: url, options: .atomic)
        } catch {
            model?.show(error)
        }
    }

    /// Closes the sheet.
    public func close() {
        if let shareFolder { try? FileManager.default.removeItem(at: shareFolder) }
        shareFolder = nil
        guard let model, model.libraryCard === self else { return }
        model.libraryCard = nil
    }
}

extension AppModel {
    /// Whether a library card can be made now.
    public var canMakeLibraryCard: Bool {
        isLibraryOpen && busyLabel == nil && review == nil && libraryCard == nil && hasMaterialForLibraryCard
    }

    /// Whether there is anything to put on a card: a book.
    var hasMaterialForLibraryCard: Bool {
        (sidebar.counts[.allBooks] ?? 0) > 0
    }

    /// Opens the sheet that makes a library card, on the figures of the Statistics page.
    /// - Parameter kind: The card to open on; nil for the newest full year, else the
    ///   library card.
    public func beginLibraryCard(showing kind: LibraryCardContent.Kind? = nil) async {
        guard canMakeLibraryCard else { return }
        // The figures are read afresh: an import or an edit since the page was last shown counts.
        guard await statistics.reload() else {
            alert = LibraryCardText.notRead
            return
        }
        guard canMakeLibraryCard else { return }
        let session = LibraryCardSession(model: self, start: kind)
        libraryCard = session
        await session.loadCovers()
    }
}
