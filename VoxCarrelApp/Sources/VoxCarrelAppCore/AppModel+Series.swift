import Foundation
import VoxCarrelCore

// Series completeness (plan 9, Task 4). SV1–SV14.
//
// For the series the sidebar shows, Audible's own list of that series is fetched when the
// owner asks (Check Series) and kept in the catalogue. The books of the list that the
// library lacks are shown among the series' books as rows of their own (`BookRow.missing`),
// with negative ids: they are no books of the library, so no book command applies to them
// and the library is never asked about them. Nothing is sent to Audible except by Check
// Series, and nothing at all while Audible is off as a lookup source. A check never
// changes the owner's own numbers.

extension AppModel {
    // MARK: SV1 The header

    /// The series the sidebar shows, by its name exactly as the sidebar has it; nil
    /// when it shows anything else.
    var selectedSeriesName: String? {
        if case .browse(.series, let name) = sidebarSelection { return name }
        return nil
    }

    /// Whether nothing is running, asked or shown that a change to the series' list
    /// would get in the way of.
    private var isQuietForSeries: Bool {
        isQuietForLookup && seriesChoice == nil && review == nil && result == nil && libraryCheck == nil
    }

    /// SV1: what is said above the books about Audible's list of the series; not nil
    /// exactly while one series under Browse ▸ Series is what the sidebar shows.
    public var seriesHeader: SeriesHeader? {
        guard let name = selectedSeriesName else { return nil }
        // The rows are still those of what was shown before.
        guard let shown = shownSeries, shown.name == name else {
            return SeriesRows.loadingHeader(showsHidden: showsHiddenMissing)
        }
        let audibleIsOn = lookupSources.contains(.audible)
        var header = SeriesRows.header(
            shown.completeness, canCheck: isQuietForSeries && (audibleIsOn || asksWikidataForSeries),
            canChange: isQuietForSeries,
            // SV10
            hasEdits: !editedBookIds.isDisjoint(with: shown.bookIds), showsHidden: showsHiddenMissing)
        // FL12: using Audible's numbers is a save, which the library refuses for now.
        if layoutChangeIsUnresolved { header.canUseAudibleNumbers = false }
        // With one source that may be asked, Check Series asks it: there is no choice to
        // offer, unless the list is another source's, which may no longer be asked.
        let allowed = seriesSourcesAllowed
        let current = shown.completeness?.link.source
        if isQuietForSeries, allowed.count > 1 || (current != nil && !allowed.isEmpty && allowed != [current]) {
            header.sourceChoices = allowed.map { SeriesSourceChoice(id: $0, isCurrent: $0 == current) }
        }
        return header
    }

    /// SV3: the series to choose between, all of one source; not nil while the owner is
    /// being asked.
    public var seriesChoices: [SeriesChoice]? {
        seriesChoice?.candidates.map(SeriesRows.choice)
    }

    /// What is said above the choices: whose series they are.
    public var seriesChoiceExplanation: String {
        guard let source = seriesChoice?.candidates.first?.source, source != .audible else {
            return "Audible lists these books in more than one series. Choose the one to compare your books with."
        }
        return "\(source.title) has more than one series this could be. Choose the one to compare your books with."
    }

    // MARK: SV2–SV4 Checking

    static let checkingSeriesLabel = "Checking the series…"

    /// The sources that may be asked for a series' list, in the order they are asked:
    /// Audible while it is on as a lookup source, Hardcover while the owner's account
    /// is linked, Wikidata while its switch is on.
    var seriesSourcesAllowed: [SeriesSource] {
        var allowed: [SeriesSource] = []
        if lookupSources.contains(.audible) { allowed.append(.audible) }
        if isHardcoverConnected { allowed.append(.hardcover) }
        if asksWikidataForSeries { allowed.append(.wikidata) }
        return allowed
    }

    /// The source itself, to ask.
    private func seriesSource(_ source: SeriesSource, with worker: LibraryWorker) -> any SeriesListSource {
        switch source {
        case .audible: AudibleSeriesSource(worker: worker)
        case .wikidata: WikidataSeriesSource(worker: worker)
        case .hardcover:
            LinkedHardcoverSeriesSource(transport: audibleTransport) { [weak self] in
                guard let self else { throw HardcoverError.signedOut }
                return try await self.hardcoverSessionForUse()
            }
        }
    }

    /// SV2: asks for a list of the series shown, of each source that may be asked, in
    /// order, until one has it. Audible is asked which series the books are in: up to
    /// five of them, one after another, until the answers agree. A source that does
    /// not answer, or has no list of the series, is passed over and the next is asked;
    /// the header then says whose list it is and why (`SeriesHeader.fallbackNote`).
    ///
    /// A series that has a list is checked again against that list's own source and no
    /// other, unless the list was itself a second choice: then every source is asked
    /// from the first, so that the series returns to it once it answers again.
    ///
    /// SV3: when a source has one series it could be, that list is stored at once
    /// (SV4); when several, `seriesChoices` offers them, and nothing more is asked
    /// until one is chosen.
    ///
    /// An operation: `busyLabel` says "Checking the series…", and nothing happens while
    /// another runs. Does nothing unless `seriesHeader.canCheck`. A source that is off
    /// is sent nothing. When no source gives a list `alert` names each that was asked,
    /// and what is stored stays as it was.
    public func checkSeries() async {
        guard seriesHeader?.canCheck == true else { return }
        await checkSeries(chosenByHand: nil)
    }

    /// Asks one source, and no other, for its list of the series shown, and keeps it in
    /// place of any the series had. The list is then the owner's choice: it is kept
    /// whatever of the library's books it holds, and checked again against this source.
    /// When the source has no list, what is stored stays as it was. Does nothing unless
    /// the source is one of `seriesHeader.sourceChoices`.
    public func checkSeries(on source: SeriesSource) async {
        guard seriesHeader?.sourceChoices.contains(where: { $0.id == source }) == true else { return }
        await checkSeries(chosenByHand: source)
    }

    private func checkSeries(chosenByHand: SeriesSource?) async {
        guard let name = selectedSeriesName else { return }
        let stored = shownSeries?.name == name ? shownSeries?.completeness?.link : nil
        guard let worker = await begin(Self.checkingSeriesLabel) else { return }
        do {
            let plan = SeriesCheck.plan(stored: stored, allowed: seriesSourcesAllowed, chosenByHand: chosenByHand)
            let sources = plan.sources.map { seriesSource($0, with: worker) }
            guard !sources.isEmpty else {
                // The list's own source may not be asked just now, and no other is asked in its place.
                alert = Self.sourceIsOff(stored?.source ?? chosenByHand)
                await finish()
                return
            }
            let books = try await worker.seriesCheckBooks(named: name)
            let library = try await worker.librarySeriesBooks(named: name)
            let query = SeriesRows.query(named: name, asking: SeriesRows.booksToAsk(books), of: books)
            let outcome = try await SeriesCheck.run(sources, query: query, origin: plan.origin) { list in
                SeriesCheck.holds(list, anyOf: library)
            }
            switch outcome {
            case .keep(let list, let origin, let fellFrom):
                try await keep(list, forSeries: name, origin: origin, fellFrom: fellFrom, with: worker)
            case .choose(let candidates, let passed):
                // SV3: nothing has changed, so there is nothing to read again.
                seriesChoice = PendingSeriesChoice(name: name, candidates: candidates, passed: passed, origin: plan.origin)
                busyLabel = nil
                return
            case .nothing(let passed):
                alert = SeriesCheck.alert(passed: passed, hadList: stored != nil)
            }
        } catch is CancellationError {
            // Stopped: nothing was kept, and there is nothing to say.
        } catch {
            show(error)
        }
        await finish()
    }

    /// What is said when a series' list is of a source that may not be asked.
    static func sourceIsOff(_ source: SeriesSource?) -> String {
        switch source {
        case .wikidata: "This list is Wikidata's. Turn on Wikidata under Series in Settings to check it again."
        case .hardcover: "This list is Hardcover's. Link Hardcover in Settings to check it again."
        case .audible, nil: noAudibleReason
        }
    }

    /// SV3, SV4: the owner's answer to `seriesChoices`: stores the list of the series
    /// with this id, fetching it when it was not read with the choices, for the library
    /// series that was being checked. An id that was not offered does nothing.
    ///
    /// When the source of the series offered may no longer be asked (turned off, or
    /// unlinked, since they were offered), nothing is stored and the alert says why.
    public func chooseSeries(_ id: String) async {
        guard let asked = seriesChoice, let candidate = asked.candidates.first(where: { $0.choiceId == id }) else { return }
        guard seriesSourcesAllowed.contains(candidate.source) else {
            seriesChoice = nil
            alert = Self.sourceIsOff(candidate.source)
            return
        }
        let hadList = shownSeries?.name == asked.name && shownSeries?.completeness != nil
        guard let worker = await begin(Self.checkingSeriesLabel) else { return }
        seriesChoice = nil
        do {
            let list: SeriesList?
            do {
                list = try await seriesSource(candidate.source, with: worker).list(candidate)
            } catch is CancellationError {
                list = nil
            } catch {
                list = nil
                let pass = SeriesPass(source: candidate.source, reason: SeriesCheck.reason(for: error))
                alert = SeriesCheck.alert(passed: [pass], hadList: hadList)
            }
            if let list {
                let kept = SeriesCheck.kept(after: asked.passed, planned: asked.origin)
                try await keep(list, forSeries: asked.name, origin: kept.origin, fellFrom: kept.fellFrom, with: worker)
            }
        } catch {
            show(error)
        }
        await finish()
    }

    /// SV3: closes the choice. Nothing was fetched, and nothing is changed.
    public func cancelSeriesChoice() {
        seriesChoice = nil
    }

    /// SV4: stores the list for the library series `name`, in place of any it had.
    /// Part of an operation that is already running.
    private func keep(
        _ list: SeriesList, forSeries name: String, origin: SeriesLinkOrigin, fellFrom: SeriesPass?,
        with worker: LibraryWorker
    ) async throws {
        // Dated by the model's clock, which a test moves by hand.
        try await worker.saveSeriesList(list, forSeries: name, now: inboxNow(), origin: origin, fellFrom: fellFrom)
        // The stored entries have new ids: a missing row that was selected is let go,
        // so that nothing stays selected under an id that may now be another entry's.
        selection = selection.filter { $0 > 0 }
    }

    // MARK: SV10 Audible's numbers

    /// SV10: gives the books of the series that Audible numbers differently Audible's
    /// numbers: an ordinary save of those books, which writes their tags, is reversed
    /// by Undo, and shows the usual result sheet for a book that could not be saved.
    /// Does nothing unless `seriesHeader.canUseAudibleNumbers`.
    public func useAudibleNumbers() async {
        guard seriesHeader?.canUseAudibleNumbers == true, let name = selectedSeriesName,
              let worker = await begin("Saving…")
        else { return }
        do {
            let edits = try await worker.editsUsingAudibleNumbers(forSeries: name)
            if !edits.isEmpty {
                if edits.count > 1 { busyLabel = "Saving \(edits.count) books…" }
                _ = await write(edits, with: worker)
            }
        } catch {
            show(error)
        }
        await finish()
    }

    // MARK: SV12 Unlinking

    /// SV12: forgets Audible's list of the series shown. The missing rows go, and the
    /// header is as it was before the series was checked. Does nothing unless
    /// `seriesHeader.canUnlink`.
    public func unlinkSeries() async {
        guard seriesHeader?.canUnlink == true, let name = selectedSeriesName else { return }
        await perform("Updating…") { worker in
            try await worker.unlinkSeries(named: name)
        }
    }

    // MARK: SV8 One missing book

    /// The one missing row that is selected, with the series it is missing from; nil
    /// when anything else is selected.
    private var selectedMissing: (entry: MissingEntry, link: SeriesLink)? {
        guard selection.count == 1, let id = selection.first, case .missing(let entry) = inspecting,
              let link = missingLink(forRow: id)
        else { return nil }
        return (entry, link)
    }

    /// The series a missing row is missing from: the series shown, or, for a line of
    /// Up Next, the series that line is the next book of.
    private func missingLink(forRow id: Int64) -> SeriesLink? {
        shownSeries?.completeness?.link ?? shownMissingLinks[id]
    }

    /// The missing row these ids are, with the series it is missing from; nil unless
    /// they are exactly one row that is shown now and stands for a book the library
    /// does not have.
    private func shownMissing(_ ids: Set<Int64>) -> (entry: MissingEntry, link: SeriesLink)? {
        guard ids.count == 1, let id = ids.first, let entry = rows.first(where: { $0.id == id })?.missing,
              let link = missingLink(forRow: id)
        else { return nil }
        return (entry, link)
    }

    /// SV8: the one selected missing book in the words the inspector shows; nil when
    /// anything else is selected. While it is not nil the three actions are for it:
    /// `showMissingOnAudible` at any time, the other two while its `canChange` is true.
    public var missingBook: MissingBookInfo? {
        guard let (entry, link) = selectedMissing else { return nil }
        return SeriesRows.info(for: entry, link: link, canChange: isQuietForSeries)
    }

    /// SV8: what a context menu opened on these rows offers in place of the book
    /// commands; nil when none of them is a row for a book the library does not have,
    /// and the book commands are the ones to show.
    ///
    /// The actions are for the one missing row the menu was opened on, whether or not
    /// it is selected (`addMissingAsAudibleBook(for:)` and the others that take the
    /// rows): all are off unless these are exactly one missing row that is shown.
    public func missingActions(for ids: Set<Int64>) -> MissingActions? {
        guard holdsMissing(ids) else { return nil }
        guard let (entry, link) = shownMissing(ids) else {
            return MissingActions(canAdd: false, canShow: false, canSetHidden: false, hideTitle: "Hide", isHidden: false)
        }
        let info = SeriesRows.info(for: entry, link: link, canChange: isQuietForSeries)
        return MissingActions(
            canAdd: info.canChange && info.canAdd, canShow: true, showTitle: info.showTitle,
            canSetHidden: info.canChange, hideTitle: info.hideTitle, isHidden: info.isHidden)
    }

    /// SV8: adds the one selected missing book to the library as a book that is on
    /// Audible and has no files here, as Add Audible Book adds one: with the entry's
    /// title, authors, narrators and Audible ID, in the store the list came from, under
    /// the owner's own name for the series with Audible's number. The book is then
    /// selected. Nothing is asked of Audible, and no cover is fetched.
    ///
    /// SV9: the entry is then one the library has, and the header's count rises.
    /// When the library has the book already, that book is marked as also on Audible
    /// and `alert` says so.
    public func addMissingAsAudibleBook() async {
        guard let (entry, link) = selectedMissing else { return }
        await addAsAudibleBook(entry, link: link)
    }

    /// The same for the row a context menu was opened on, selected or not. Does
    /// nothing unless `ids` is exactly one missing row that is shown.
    public func addMissingAsAudibleBook(for ids: Set<Int64>) async {
        guard let (entry, link) = shownMissing(ids) else { return }
        await addAsAudibleBook(entry, link: link)
    }

    private func addAsAudibleBook(_ entry: MissingEntry, link: SeriesLink) async {
        guard link.source == .audible, let store = link.store, isQuietForSeries, let worker = await begin("Adding book…")
        else { return }
        let metadata = SeriesRows.metadata(for: entry.entry, link: link)
        let copy = ExternalCopy(kind: .audible, form: .audio, store: store.rawValue, itemId: metadata.asin)
        var outcome: ExternalBookOutcome?
        do {
            outcome = try await worker.addExternalBook(metadata: metadata, cover: nil, copy: copy)
        } catch {
            show(error)
        }
        await reloadAll()
        if let outcome { await showAdded(outcome, with: worker) }
        busyLabel = nil
    }

    /// SV8: opens the one selected missing book's page in the store the list came
    /// from, in the browser.
    public func showMissingOnAudible() {
        guard let (entry, link) = selectedMissing else { return }
        showOnAudible(entry, link: link)
    }

    /// The same for the row a context menu was opened on, selected or not. Does
    /// nothing unless `ids` is exactly one missing row that is shown.
    public func showMissingOnAudible(for ids: Set<Int64>) {
        guard let (entry, link) = shownMissing(ids) else { return }
        showOnAudible(entry, link: link)
    }

    private func showOnAudible(_ entry: MissingEntry, link: SeriesLink) {
        let book = entry.entry.preferred
        if link.source == .wikidata {
            // The book's own page there: its id is Wikidata's.
            if WikidataSeriesProvider.isId(book.id), let page = URL(string: "https://www.wikidata.org/wiki/" + book.id) {
                opener.openWeb(page)
            }
            return
        }
        if link.source == .hardcover {
            // The book's own page there: its id is Hardcover's name for the book in an address.
            if let page = SeriesRows.hardcoverPage(forBook: book.id) { opener.openWeb(page) }
            return
        }
        // Only an Audible list has a store to show the book in.
        guard let store = link.store else { return }
        opener.openWeb(
            store.webAddress(
                asin: book.id, title: book.title, author: book.authors.lazy.compactMap(\.trimmedOrNil).first ?? ""))
    }

    /// SV8: hides the one selected missing book, or shows it again: a hidden entry is
    /// not counted and has no row, unless hidden entries are shown.
    public func setSelectedMissingHidden(_ hidden: Bool) async {
        guard let (entry, _) = selectedMissing else { return }
        await setHidden(hidden, entry)
    }

    /// The same for the row a context menu was opened on, selected or not. Does
    /// nothing unless `ids` is exactly one missing row that is shown.
    public func setMissingHidden(_ hidden: Bool, for ids: Set<Int64>) async {
        guard let (entry, _) = shownMissing(ids) else { return }
        await setHidden(hidden, entry)
    }

    private func setHidden(_ hidden: Bool, _ entry: MissingEntry) async {
        guard entry.isHidden != hidden, isQuietForSeries else { return }
        await perform("Updating…") { worker in
            try await worker.setMissingEntry(id: entry.id, hidden: hidden)
        }
    }
}
