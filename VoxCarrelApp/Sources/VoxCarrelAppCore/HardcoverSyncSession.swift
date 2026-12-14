import Foundation
import Observation
import VoxCarrelCore

/// Which books are kept in step with Hardcover.
public enum HardcoverScope: String, CaseIterable, Identifiable, Sendable {
    /// Only the books the owner has ticked.
    case ticked
    /// Every book that is not hidden.
    case allButHidden
    /// Every book, the hidden ones too.
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ticked: "Only books I tick"
        case .allButHidden: "All but hidden books"
        case .all: "All books"
        }
    }
}

/// Every sentence said about keeping books in step with Hardcover.
public enum HardcoverSyncText {
    public static let menuTitle = "Keep in Step with Hardcover…"
    public static let trackTitle = "Keep in Step with Hardcover"
    public static let heading = "Keep in Step with Hardcover"
    public static let scopeTitle = "Books kept in step"
    public static let allNote = "Hidden books are sent to Hardcover too."
    public static let privateTitle = "Add books to Hardcover as private"
    public static let reading = "Reading your Hardcover library and working out what would change…"
    public static let nothing = "Everything is in step. Nothing would change here or on Hardcover."
    public static let noneInScope = "No book is set to be kept in step. Tick books with Book > Keep in Step with Hardcover, or change which books are kept in step in Settings > Accounts."
    public static let note = "Nothing is changed until you press Apply. Changes on Hardcover are made in your account there; changes here are made in this library's details, and no file is touched."
    public static let applyTitle = "Apply"
    public static let cancelTitle = "Cancel"
    public static let closeTitle = "Close"
    public static let applying = "Making the changes…"
    public static let notFound = "Not found on Hardcover by its ISBN or Audible ID. It is left as it is."
    public static let findTitle = "Find on Hardcover…"
    public static let findAllTitle = "Find All on Hardcover"

    /// "25 Nov 2026", for a day as Hardcover writes it ("2026-11-25") or as this library has it.
    static func said(day: String) -> String {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd"
        guard let date = parse.date(from: day) else { return day }
        let show = DateFormatter()
        show.dateStyle = .medium
        show.timeStyle = .none
        return show.string(from: date)
    }

    public static func datesLine(started: String?, finished: String?, was: String?) -> String {
        var line = "On Hardcover: the read is dated "
        switch (started, finished) {
        case (let began?, let ended?): line += began == ended ? said(day: ended) : "\(said(day: began)) to \(said(day: ended))"
        case (let began?, nil): line += "from \(said(day: began))"
        case (nil, let ended?): line += said(day: ended)
        case (nil, nil): line += "as it is"
        }
        return line + (was.map { " (it says \(said(day: $0)))" } ?? "") + ", as this library has it."
    }
    public static let searching = "Asking Hardcover…"
    public static let noneFound = "Hardcover's search found nothing for this title and author."
    public static let choose = "Which of these is it?"
    public static let noneOfThese = "None of These"

    /// A book Hardcover's search gave, by its name: "The Tide Table · Ann Author".
    public static func name(_ found: HardcoverFound) -> String {
        found.authors.isEmpty ? found.title : "\(found.title) · \(found.authors.joined(separator: ", "))"
    }

    /// The same as a choice, with what tells like-named books apart:
    /// "The Tide Table · Ann Author · 2010 · 70 readers · 4 editions".
    public static func choice(_ found: HardcoverFound) -> String {
        var parts = [name(found)]
        if let year = found.year { parts.append(String(year)) }
        if let readers = found.readers { parts.append(readers == 1 ? "1 reader" : "\(readers.formatted()) readers") }
        if let editions = found.editions, editions > 0 { parts.append(editions == 1 ? "1 edition" : "\(editions.formatted()) editions") }
        return parts.joined(separator: " · ")
    }

    public static func chosen(_ found: HardcoverFound) -> String { "On Hardcover it is “\(name(found))”." }

    /// The order choices are shown in: a book of exactly this title before one whose
    /// title only holds it, and among those the one more of Hardcover's readers have.
    public static func ordered(_ found: [HardcoverFound], forTitle title: String) -> [HardcoverFound] {
        func plain(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let wanted = plain(title)
        return found.enumerated().sorted { a, b in
            let (exactA, exactB) = (plain(a.element.title) == wanted, plain(b.element.title) == wanted)
            if exactA != exactB { return exactA }
            let (readersA, readersB) = (a.element.readers ?? -1, b.element.readers ?? -1)
            if readersA != readersB { return readersA > readersB }
            return a.offset < b.offset
        }.map(\.element)
    }
    public static let tooMany = "More books would need looking up on Hardcover than is done at once. The rest wait for the next time."

    static func name(_ status: ReadStatus) -> String {
        switch status {
        case .unread: "Unread"
        case .inProgress: "In Progress"
        case .finished: "Finished"
        case .didNotFinish: "Did Not Finish"
        }
    }

    static func stars(_ count: Int) -> String { count == 1 ? "1 star" : "\(count) stars" }

    /// What one change would do, as a sentence.
    public static func line(for change: HardcoverPlan.Change) -> String {
        switch change {
        case .add(let status, let rating):
            "On Hardcover: add it as \(HardcoverText.status(status))" + (rating.map { ", rated \(HardcoverText.rating($0))" } ?? "") + "."
        case .statusThere(let from, let to):
            "On Hardcover: \(from.map(HardcoverText.status) ?? "no status") becomes \(HardcoverText.status(to))."
        case .ratingThere(let from, let to):
            "On Hardcover: the rating becomes \(HardcoverText.rating(to))" + (from.map { " (it was \(HardcoverText.rating($0)))" } ?? "") + "."
        case .statusHere(let from, let to):
            "Here: \(name(from)) becomes \(name(to))."
        case .ratingHere(let from, let to):
            "Here: the rating becomes \(stars(to))" + (from > 0 ? " (it was \(stars(from)))" : "") + "."
        case .ratingsDiffer(let here, let there):
            "The rating is \(stars(here)) here and \(HardcoverText.rating(there)) on Hardcover. Neither is changed."
        }
    }

    public static func progressLine(seconds: Int, of whole: Int) -> String {
        "On Hardcover: listened to \(HardcoverText.clock(seconds)) of \(HardcoverText.clock(whole)), as Audible has it."
    }

    public static func summary(books: Int, inStep: Int) -> String {
        let changing = books == 1 ? "1 book would change" : "\(books.formatted()) books would change"
        return inStep > 0 ? "\(changing); \(inStep.formatted()) already in step." : "\(changing)."
    }

    public static func outcome(done: Int, failed: [String]) -> String {
        var line = done == 1 ? "1 book was put in step with Hardcover." : "\(done.formatted()) books were put in step with Hardcover."
        if !failed.isEmpty { line += " \(failed.count) could not be: " + failed.prefix(3).joined(separator: "; ") + "." }
        return line
    }
}

/// The state of the sheet that keeps books in step with Hardcover: what would change
/// is worked out and shown, book by book, and nothing is changed until the owner says so.
@MainActor @Observable
public final class HardcoverSyncSession {
    public enum Phase: Equatable, Sendable { case reading, review, applying, failed }

    /// One book and what would change for it.
    public struct Entry: Identifiable, Equatable, Sendable {
        public var id: Int64
        public var title: String
        public var lines: [String]
        /// Whether its changes are to be made; a book that cannot be changed is never included.
        public var isIncluded: Bool
        public var canInclude: Bool
        /// Whether Hardcover can be asked for this book by its name: it was not found by a number.
        public var canSearch = false
        public var isSearching = false
        /// What Hardcover's search gave, for the owner to choose among; nil before it is asked.
        public var candidates: [HardcoverFound]?
        var changes: [HardcoverPlan.Change] = []
        var there: HardcoverOwnedBook?
        var found: HardcoverFound?
        var tie: HardcoverTie
        var here: HardcoverPlan.Here
        /// Seconds listened, to be said on Hardcover, with the read they are said of.
        var progress: (read: Int, seconds: Int)?
        /// The days this library has, to be said of a read on Hardcover that was dated by the day it was added.
        var dates: (read: Int, started: Date?, finished: Date?)?
        /// How far Audible says the book has been listened to, 0 to 100, where it says.
        var percent: Double?
        /// Who wrote it, how long its audio is, and when it was begun and finished here.
        var authors: [String] = []
        var seconds: Double?
        var started: Date?
        var finished: Date?

        public static func == (a: Entry, b: Entry) -> Bool {
            a.id == b.id && a.lines == b.lines && a.isIncluded == b.isIncluded && a.canInclude == b.canInclude
                && a.canSearch == b.canSearch && a.isSearching == b.isSearching && a.candidates == b.candidates
        }
    }

    public let heading = HardcoverSyncText.heading
    public private(set) var phase = Phase.reading
    public private(set) var entries: [Entry] = []
    /// Said in place of the list: nothing in scope, nothing to change, or why Hardcover could not be read.
    public private(set) var message: String?
    public private(set) var summary: String?
    /// Said under the list when not everything could be looked at.
    public private(set) var footnote: String?

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private let worker: LibraryWorker
    @ObservationIgnored private var session: HardcoverSession?
    /// The most books looked up in Hardcover's catalogue in one go: each is a question or two, and they are counted.
    static let mostLookups = 25

    init(model: AppModel, worker: LibraryWorker) {
        self.model = model
        self.worker = worker
    }

    public var canApply: Bool { phase == .review && entries.contains { $0.isIncluded } }

    public func setIncluded(_ included: Bool, for id: Int64) {
        guard phase == .review, let index = entries.firstIndex(where: { $0.id == id }), entries[index].canInclude else { return }
        entries[index].isIncluded = included
    }

    /// Asks Hardcover's own search for a book that was not found by a number: by its
    /// title and its first author. What comes back is for the owner to choose among.
    public func search(for id: Int64) async {
        guard phase == .review, let session, let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].canSearch, !entries[index].isSearching
        else { return }
        entries[index].isSearching = true
        let words = ([entries[index].title] + entries[index].authors.prefix(1)).joined(separator: " ")
        let found = try? await HardcoverChanges.search(words, session: session, transport: model.audibleTransport)
        guard model.hardcoverSync === self, let at = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[at].isSearching = false
        entries[at].candidates = HardcoverSyncText.ordered(found ?? [], forTitle: entries[at].title)
        entries[at].lines = [found == nil ? HardcoverText.problem(HardcoverError.notReachable) : (found!.isEmpty ? HardcoverSyncText.noneFound : HardcoverSyncText.choose)]
    }

    /// The books that were not found by a number and have not been looked for by name yet.
    public var unsearched: [Int64] {
        phase == .review ? entries.filter { $0.canSearch && !$0.canInclude && $0.candidates == nil && !$0.isSearching }.map(\.id) : []
    }

    /// Looks for each of them by name, one after another, no more at a time than are looked up by number.
    public func searchAll() async {
        for id in unsearched.prefix(Self.mostLookups) {
            guard model.hardcoverSync === self, phase == .review else { return }
            await search(for: id)
        }
    }

    /// The owner says which book it is, or that it is none of them.
    public func choose(_ bookId: Int?, for id: Int64) {
        guard phase == .review, let index = entries.firstIndex(where: { $0.id == id }), entries[index].canSearch else { return }
        guard let bookId, let found = entries[index].candidates?.first(where: { $0.bookId == bookId }) else {
            entries[index].candidates = nil
            entries[index].found = nil
            entries[index].changes = []
            entries[index].lines = [HardcoverSyncText.notFound]
            entries[index].isIncluded = false
            entries[index].canInclude = false
            return
        }
        entries[index].found = found
        entries[index].candidates = nil
        entries[index].changes = HardcoverPlan.changes(here: entries[index].here, there: nil, before: nil)
        entries[index].lines = [HardcoverSyncText.chosen(found)] + entries[index].changes.map(HardcoverSyncText.line)
        entries[index].isIncluded = true
        entries[index].canInclude = true
        summary = HardcoverSyncText.summary(books: entries.filter(\.canInclude).count, inStep: inStep)
    }

    @ObservationIgnored private var inStep = 0

    /// Reads both sides and works out what would change. Nothing is changed.
    public func start() async {
        guard model.hardcoverSync === self else { return }
        let transport = model.audibleTransport
        let scope = model.hardcoverScope
        do {
            let session = try await model.hardcoverSessionForUse()
            self.session = session
            let account = try await HardcoverLibraryReader.account(session: session, transport: transport)
            let theirs = try await HardcoverLibraryReader.books(of: account.id, session: session, transport: transport)
            let (books, ties) = try await worker.withService { service in
                (try service.store.books(), try service.store.hardcoverTies())
            }
            let wanted = books.filter { book in
                guard let id = book.id else { return false }
                switch scope {
                case .ticked: return ties[id]?.tracked == true
                case .allButHidden: return !book.isHidden
                case .all: return true
                }
            }
            guard !wanted.isEmpty else {
                message = HardcoverSyncText.noneInScope
                phase = .review
                return
            }
            // Which book there is which book here: the entry kept from before, else by what they share.
            let byEntry = Dictionary(theirs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let matched = HardcoverMatching.match(
                local: books.compactMap { book in
                    book.id.map { HardcoverLocalBook(id: $0, title: book.title, authors: book.authors, isbn: book.isbn, asin: book.asin) }
                }, hardcover: theirs).matches
            // How far Audible says each of its books has been listened to, where an account is linked.
            // Its whole library is asked for only where that could be said on Hardcover: a book
            // here with an Audible ID that is being listened to there on a recording of known
            // length, or is begun here and not there yet. Otherwise the sheet opens without waiting on Audible.
            var listened: [String: Double] = [:]
            let couldSay = wanted.contains { book in
                guard let id = book.id, book.asin?.isEmpty == false else { return false }
                let there = (ties[id]?.userBookId).flatMap { byEntry[$0] } ?? matched[id]
                if let there {
                    return there.read?.edition?.isAudiobook == true && (there.read?.edition?.audioSeconds ?? 0) > 0
                }
                return book.readStatus == .inProgress
            }
            if couldSay, let audible = model.audibleAccount {
                for owned in (try? await AudibleLibraryReader.books(of: audible, transport: transport)) ?? [] {
                    if let percent = owned.percentComplete { listened[owned.asin.uppercased()] = percent }
                }
            }
            var made: [Entry] = []
            var inStep = 0
            var lookups = 0
            var waiting = false
            for book in wanted.sorted(by: { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) {
                guard let id = book.id else { continue }
                let tie = ties[id] ?? HardcoverTie(bookId: id)
                let here = HardcoverPlan.Here(status: book.readStatus, rating: book.rating)
                var entry = Entry(id: id, title: book.title, lines: [], isIncluded: true, canInclude: true, tie: tie, here: here)
                entry.authors = book.authors
                entry.seconds = book.durationSeconds
                entry.started = book.dateStarted
                entry.finished = book.dateFinished
                entry.percent = book.asin.flatMap { listened[$0.uppercased()] }
                entry.there = tie.userBookId.flatMap { byEntry[$0] } ?? matched[id]
                if entry.there == nil {
                    guard book.isbn?.isEmpty == false || book.asin?.isEmpty == false else {
                        entry.lines = [HardcoverSyncText.notFound]
                        entry.isIncluded = false
                        entry.canInclude = false
                        entry.canSearch = true
                        made.append(entry)
                        continue
                    }
                    guard lookups < Self.mostLookups else {
                        waiting = true
                        continue
                    }
                    lookups += 1
                    entry.found = try await HardcoverChanges.find(isbn: book.isbn, asin: book.asin, session: session, transport: transport).first
                    guard entry.found != nil else {
                        entry.lines = [HardcoverSyncText.notFound]
                        entry.isIncluded = false
                        entry.canInclude = false
                        entry.canSearch = true
                        made.append(entry)
                        continue
                    }
                }
                entry.changes = HardcoverPlan.changes(here: here, there: entry.there, before: tie.before)
                entry.lines = entry.changes.map(HardcoverSyncText.line)
                // What Audible says was listened to, said on Hardcover against the audiobook being read there,
                // and only forwards: never less than Hardcover already has.
                if let read = entry.there?.read, let whole = read.edition?.audioSeconds, whole > 0, read.edition?.isAudiobook == true,
                   let percent = book.asin.flatMap({ listened[$0.uppercased()] }), percent > 0, percent < 100
                {
                    let seconds = Int(percent / 100 * Double(whole))
                    if seconds > (read.seconds ?? 0) + 60 {
                        entry.progress = (read.id, seconds)
                        entry.lines.append(HardcoverSyncText.progressLine(seconds: seconds, of: whole))
                    }
                }
                // A read that Hardcover dated by the day this app added the book, where this library
                // has other days for it: offered to be put right. Only such a read, never one the
                // owner dated there themselves.
                if let latest = entry.there?.latest, let synced = tie.syncedAt, entry.changes.isEmpty, here.status != .unread {
                    let stamped = HardcoverChanges.day(synced)
                    let began = book.dateStarted.map { HardcoverChanges.day($0) }
                    let ended = here.status == .finished ? book.dateFinished.map { HardcoverChanges.day($0) } : nil
                    let wrongEnd = ended != nil && latest.finished == stamped && latest.finished != ended
                    let noStart = began != nil && latest.started == nil
                    if wrongEnd || noStart {
                        entry.dates = (latest.id, book.dateStarted, here.status == .finished ? book.dateFinished : nil)
                        entry.lines.append(HardcoverSyncText.datesLine(started: began, finished: ended, was: wrongEnd ? latest.finished : nil))
                    }
                }
                // A rating that differs on both sides is said, and is nothing to apply.
                let acts = entry.changes.contains { if case .ratingsDiffer = $0 { false } else { true } } || entry.progress != nil
                    || entry.dates != nil
                if entry.lines.isEmpty {
                    inStep += 1
                    continue
                }
                if !acts {
                    entry.isIncluded = false
                    entry.canInclude = false
                }
                made.append(entry)
            }
            guard model.hardcoverSync === self else { return }
            entries = made
            self.inStep = inStep
            let changing = made.filter(\.canInclude).count
            if made.isEmpty { message = HardcoverSyncText.nothing }
            summary = made.isEmpty ? nil : HardcoverSyncText.summary(books: changing, inStep: inStep)
            footnote = waiting ? HardcoverSyncText.tooMany : nil
            phase = .review
        } catch {
            guard model.hardcoverSync === self else { return }
            message = HardcoverText.problem(error)
            phase = .failed
        }
    }

    /// Makes the changes of the books that are included, one book at a time. A book
    /// whose change Hardcover refuses is left as it was, said, and the rest go on.
    public func apply(now: Date = Date()) async {
        guard canApply, model.hardcoverSync === self, let session else { return }
        phase = .applying
        let transport = model.audibleTransport
        let privacy = model.hardcoverAddsPrivately ? 3 : nil
        var done = 0
        var failed: [String] = []
        for entry in entries where entry.isIncluded {
            do {
                var tie = entry.tie
                var here = entry.here
                var thereStatus = entry.there?.status
                var thereRating = entry.there?.rating
                tie.hardcoverBookId = entry.there?.bookId ?? entry.found?.bookId ?? tie.hardcoverBookId
                tie.userBookId = entry.there?.id ?? tie.userBookId
                tie.editionId = entry.there?.edition?.id ?? entry.found?.editionId ?? tie.editionId
                // A book the owner has chosen by name is one they want kept in step.
                if entry.found != nil { tie.tracked = true }
                for change in entry.changes {
                    switch change {
                    case .add(let status, let rating):
                        guard let found = entry.found else { continue }
                        // A book found by its name has no edition yet: for an audiobook, the
                        // recording nearest in length is taken, so that listening counts as listening.
                        var edition = found.editionId
                        if edition == nil, let seconds = entry.seconds, seconds > 0 {
                            edition = try? await HardcoverChanges.audiobookEdition(
                                of: found.bookId, near: seconds, session: session, transport: transport)
                        }
                        let added = try await HardcoverChanges.add(
                            bookId: found.bookId, editionId: edition, status: status, rating: rating, privacy: privacy,
                            session: session, transport: transport)
                        tie.userBookId = added
                        tie.editionId = edition
                        thereStatus = status
                        thereRating = rating
                        // What the entry now is, read back: the edition Hardcover has it on where none
                        // was asked for, and its read. If this fails the book is added all the same.
                        let began = status == .wantToRead ? nil : entry.started
                        let ended = status == .read ? entry.finished : nil
                        let now = try? await HardcoverChanges.added(entry: added, session: session, transport: transport)
                        tie.editionId = now?.edition ?? edition
                        if let read = now?.read {
                            // Hardcover dates a read from the day it is told of it: it is given the days this library has.
                            if began != nil || ended != nil {
                                try? await HardcoverChanges.dates(read: read, started: began, finished: ended, session: session, transport: transport)
                            }
                            // And how far Audible has it, where the book is being listened to on a recording of known length.
                            if status == .reading, let whole = now?.audioSeconds, whole > 0, let percent = entry.percent, percent > 0, percent < 100 {
                                try? await HardcoverChanges.progress(
                                    read: read, seconds: Int(percent / 100 * Double(whole)), session: session, transport: transport)
                            }
                        }
                    case .statusThere(_, let to):
                        guard let entryId = tie.userBookId else { continue }
                        try await HardcoverChanges.update(entry: entryId, status: to, session: session, transport: transport)
                        thereStatus = to
                    case .ratingThere(_, let to):
                        guard let entryId = tie.userBookId else { continue }
                        try await HardcoverChanges.update(entry: entryId, rating: to, session: session, transport: transport)
                        thereRating = to
                    case .statusHere(_, let to):
                        try await worker.setReadStatus(to, for: [entry.id])
                        here.status = to
                    case .ratingHere(_, let to):
                        let id = entry.id
                        try await worker.withService { service in
                            guard var book = try service.store.book(id: id) else { return }
                            book.rating = to
                            try service.store.update(book)
                        }
                        here.rating = to
                    case .ratingsDiffer:
                        break
                    }
                }
                if let progress = entry.progress {
                    try await HardcoverChanges.progress(read: progress.read, seconds: progress.seconds, session: session, transport: transport)
                }
                if let dates = entry.dates {
                    try await HardcoverChanges.dates(
                        read: dates.read, started: dates.started, finished: dates.finished, session: session, transport: transport)
                }
                // How the two stand now is what the next time is measured against.
                tie.before = HardcoverPlan.Before(here: here.status, hereRating: here.rating, there: thereStatus, thereRating: thereRating)
                tie.syncedAt = now
                let kept = tie
                try await worker.withService { try $0.store.saveHardcoverTie(kept) }
                done += 1
            } catch {
                failed.append("\(entry.title) (\(HardcoverText.problem(error)))")
            }
        }
        guard model.hardcoverSync === self else { return }
        model.hardcoverSync = nil
        model.alert = HardcoverSyncText.outcome(done: done, failed: failed)
        await model.reloadAfterHardcover()
    }

    public func close() {
        guard model.hardcoverSync === self, phase != .applying else { return }
        model.hardcoverSync = nil
    }
}

extension AppModel {
    /// Which books are kept in step with Hardcover: only those ticked, until the owner says otherwise.
    public var hardcoverScope: HardcoverScope {
        get {
            _ = hardcoverAppIdChanged
            return defaults.string(forKey: "hardcoverScope").flatMap(HardcoverScope.init(rawValue:)) ?? .ticked
        }
        set {
            defaults.set(newValue.rawValue, forKey: "hardcoverScope")
            hardcoverAppIdChanged += 1
        }
    }

    /// Whether a book added to Hardcover is added for the owner's eyes alone. On, until the owner says otherwise.
    public var hardcoverAddsPrivately: Bool {
        get {
            _ = hardcoverAppIdChanged
            return defaults.object(forKey: "hardcoverAddsPrivately") as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: "hardcoverAddsPrivately")
            hardcoverAppIdChanged += 1
        }
    }

    /// Whether the sheet can be opened: an account is connected, a library is open and nothing else is going on.
    public var canSyncHardcover: Bool {
        isHardcoverConnected && isLibraryOpen && busyLabel == nil && storedPrompt == nil && windowSheet(progressDue: false) == nil
    }

    /// Opens the sheet and works out what would change. Nothing is changed by opening it.
    public func beginHardcoverSync() {
        guard canSyncHardcover, let worker else { return }
        let session = HardcoverSyncSession(model: self, worker: worker)
        hardcoverSync = session
        Task { await session.start() }
    }

    /// Whether these books can be ticked or unticked: there is a library, and they are books of it.
    public func canTrackOnHardcover(_ ids: Set<Int64>) -> Bool {
        isLibraryOpen && !ids.isEmpty && !holdsMissing(ids)
    }

    /// Whether every one of these books is ticked to be kept in step.
    public func isTrackedOnHardcover(_ ids: Set<Int64>) -> Bool {
        !ids.isEmpty && ids.allSatisfy { hardcoverTracked.contains($0) }
    }

    /// Ticks or unticks books. Nothing is sent to Hardcover by this.
    public func setTrackedOnHardcover(_ tracked: Bool, for ids: Set<Int64>) async {
        guard canTrackOnHardcover(ids), let worker else { return }
        let list = Array(ids)
        do {
            try await worker.withService { try $0.store.setHardcoverTracked(tracked, bookIds: list) }
            if tracked { hardcoverTracked.formUnion(ids) } else { hardcoverTracked.subtract(ids) }
        } catch {
            alert = "The books could not be marked. Nothing was changed."
        }
    }

    /// Reads which books are ticked, as the library is opened.
    func readHardcoverTracked() async {
        guard let worker else { return }
        let ties = (try? await worker.withService { try $0.store.hardcoverTies() }) ?? [:]
        hardcoverTracked = Set(ties.filter(\.value.tracked).keys)
    }

    /// After changes were made: the books are read again, and what Hardcover has of them.
    func reloadAfterHardcover() async {
        await perform("Updating…") { _ in }
        await readHardcover()
    }
}
