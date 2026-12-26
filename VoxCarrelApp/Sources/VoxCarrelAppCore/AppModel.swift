import AppKit
import DemoContent
import Foundation
import Observation
import os
import VoxCarrelCore

public enum ViewMode: String, Sendable {
    case grid, list
}

/// What the inspector is showing.
public enum Inspecting: Equatable {
    case nothing
    case one(BookDetail, BookDraft)
    case many(BulkDraft)
    /// One row is selected that stands for a book the library does not have: a book of
    /// Audible's list of the series shown. There is nothing of it to edit.
    case missing(MissingEntry)

    /// Whether what is shown has edits that are not saved.
    var hasUnsavedChanges: Bool {
        switch self {
        case .nothing, .missing: false
        case .one(_, let draft): draft.isDirty
        case .many(let draft): draft.isDirty
        }
    }
}

/// A question the window must put to the user before the model goes on.
public enum PendingPrompt: Equatable {
    /// Save, Discard or Cancel: answered with `AppModel.resolveUnsaved`.
    case unsavedChanges
    /// Answered with `AppModel.confirmRemove`, or dismissed by setting `prompt` to nil.
    /// `outsideFiles`: where those of the books' files are that are not in the library folder.
    /// `withoutFiles`: how many of the books have no files (they are owned elsewhere):
    /// there is nothing of theirs to send to the Trash.
    case removeBooks(ids: [Int64], titles: [String], outsideFiles: [String] = [], withoutFiles: Int = 0)
    /// Answered with `AppModel.confirmChooseLibrary`, or dismissed by setting `prompt` to nil.
    case chooseFolderWithFiles(URL, count: Int, bookFiles: Int)
    /// FL13: whether to stop trying to put right a change of folder layout that was
    /// interrupted. Answered with `AppModel.confirmStopLayoutRecovery`, or dismissed by
    /// setting `prompt` to nil.
    case stopLayoutRecovery
    /// The same for a merge of books that was interrupted and cannot be put right.
    case stopMergeRecovery
    /// The same for a mend of audio files that was interrupted and cannot be put right.
    case stopMendRecovery
    /// The same for an order of parts that was interrupted and cannot be put right.
    case stopPartsOrderRecovery
    /// Whether to delete a smart shelf. Answered with `AppModel.confirmDeleteShelf`, or
    /// dismissed by setting `prompt` to nil.
    case deleteShelf(id: Int64, name: String)
    /// Whether to unlink the Audible account. Answered with
    /// `AppModel.confirmUnlinkAudible`, or dismissed by setting `prompt` to nil.
    case unlinkAudible(deviceName: String?)
    /// Whether to repair length headers in files that were left where they are, outside
    /// the library: the one change made to such a file, so it is asked first. `files`:
    /// how many files would be rewritten where they are. Answered with
    /// `AppModel.confirmRepairOutside`, or dismissed by setting `prompt` to nil.
    case repairOutside(ids: [Int64], files: Int)
    /// Whether to re-encode the files of a book that differ in format, which Undo cannot take
    /// back. Answered with `AppModel.confirmReencode`, or dismissed by setting `prompt` to nil.
    /// `left` says which of them would be left as they are, and why; nil when none would.
    case reencode(bookId: Int64, isOneFile: Bool, left: String?)
}

public enum UnsavedChoice: Sendable {
    case save, discard, cancel
}

/// Everything the window shows and does. Views read it and call its methods; they decide
/// nothing themselves.
///
/// The library engine runs on a `LibraryWorker`, off the main thread. Anything that
/// changes the library is an `async` method that sets `busyLabel` while it runs; while it
/// is set, every such method returns at once without doing anything. Setting
/// `sidebarSelection` or `searchText`, and selecting, take effect a moment later, when
/// the worker has answered.
@MainActor @Observable
public final class AppModel {
    @ObservationIgnored let location: LibraryLocation
    @ObservationIgnored let opener: FileOpener
    /// The acknowledgements this copy of the app carries; nil when it carries none. A test gives its own.
    @ObservationIgnored public var acknowledgementsFile: URL? = Acknowledgements.file()
    /// Where Import Highlights looks for a Kindle on USB that shows no disk; a made-up one in tests.
    @ObservationIgnored public var usbKindles: any USBKindleReading = USBKindleReader()
    @ObservationIgnored let defaults: UserDefaults
    /// What has been added to the app by a package that adds features; empty when the
    /// app was started by itself.
    @ObservationIgnored public let extensions: AppExtensions
    /// The folders that may not be made a library. Another set is given by tests.
    @ObservationIgnored var places = ProtectedPlaces.system
    /// How a removed book's file is sent to the Trash; nil for the system's Trash. Read
    /// when a library is opened. Tests give a folder of their own.
    @ObservationIgnored var trashItem: (@Sendable (URL) throws -> Void)?
    /// Nil until a library is open.
    @ObservationIgnored var worker: LibraryWorker? {
        didSet {
            isLibraryOpen = worker != nil
            if oldValue?.libraryRoot != worker?.libraryRoot || (oldValue == nil) != (worker == nil) {
                for told in extensions.onLibraryRootChange { told(worker?.libraryRoot) }
            }
        }
    }

    /// - Parameters:
    ///   - lookupService: Makes what books are looked up with, from the lookup
    ///     sources that are on and the Audible stores to search; nil for the real sources
    ///     over the network. Tests give fakes.
    ///   - watcher: Says when something changes in a watch folder. Tests give one they
    ///     fire by hand.
    ///   - ticker: Runs the inbox's later checks. Tests give one that never waits.
    ///   - inboxNow: The time, as the inbox checks are told it. Tests move it by hand.
    ///   - phoneLink: Serves a book to the phone by a link. Tests give one that listens to nothing.
    ///   - sleepGuard: Keeps the Mac awake while a book is on its way. Tests give one that only counts.
    ///   - audibleKeys: Where the keys of the linked Audible account are kept: the
    ///     Mac's Keychain. Tests give one that only remembers.
    ///   - audibleTransport: How Amazon and Audible are reached for the account, and
    ///     Readwise for highlights. Tests give one that answers by itself.
    ///   - readwiseTokens: Where the owner's Readwise token is kept: the Mac's Keychain.
    ///     Tests give one that only remembers.
    ///   - ownerCheck: Asks the person at the Mac to prove they are its owner, before
    ///     hidden books are shown: Touch ID or the Mac's password. Tests give one that
    ///     answers by itself.
    ///   - ebookConverter: Makes an EPUB of an ebook in another format: calibre's own
    ///     converter, when calibre is installed. Tests give one that runs no program.
    ///   - kindleSender: Hands a book to Amazon's Send to Kindle app, or to the mail
    ///     program. Tests give one that opens nothing.
    ///   - extensions: What has been added to the app; nothing, unless the app was
    ///     started by a package that adds features.
    public init(
        location: LibraryLocation, opener: FileOpener, defaults: UserDefaults = .standard,
        lookupService: ((LookupConfiguration) -> LookupService)? = nil,
        watcher: FolderWatching = FSEventsFolderWatcher(), ticker: Ticking = TimerTicker(),
        inboxNow: @escaping @MainActor () -> Date = { Date() },
        phoneLink: PhoneLinking = PhoneLinkServer(), sleepGuard: SleepGuarding = SystemSleepGuard(),
        audibleKeys: any AudibleKeyStore = AudibleKeyStores.standard(),
        audibleTransport: any AudibleTransport = AudibleNetwork(),
        readwiseTokens: any ReadwiseTokenStore = ReadwiseTokenStores.standard(),
        metronTokens: any ReadwiseTokenStore = MetronTokenStores.standard(),
        ownerCheck: any OwnerCheck = SystemOwnerCheck(),
        ebookConverter: any EbookConverter = CalibreConverter(),
        kindleSender: any KindleSender = SystemKindleSender(),
        extensions: AppExtensions = AppExtensions()
    ) {
        self.location = location
        self.opener = opener
        self.defaults = defaults
        self.extensions = extensions
        self.watcher = watcher
        self.ticker = ticker
        self.inboxNow = inboxNow
        self.phoneLink = phoneLink
        self.sleepGuard = sleepGuard
        self.audibleKeys = audibleKeys
        self.audibleTransport = audibleTransport
        audibleAccount = audibleKeys.load()
        self.readwiseTokens = readwiseTokens
        self.metronTokens = metronTokens
        self.ownerCheck = ownerCheck
        self.ebookConverter = ebookConverter
        self.kindleSender = kindleSender
        // Only an address that would be accepted now is taken from the preferences.
        let kindleAddress = defaults.string(forKey: KindleKeys.address).flatMap(KindleText.address) ?? ""
        storedKindleAddress = kindleAddress
        kindleAddressText = kindleAddress
        hasReadwiseToken = readwiseTokens.load() != nil
        hasMetronToken = metronTokens.load() != nil
        makeLookupService = lookupService ?? { LookupService.standard($0) }
        storedAudibleStore = defaults.string(forKey: Keys.audibleStore).flatMap(AudibleStore.init)
            ?? AudibleStore.forRegion(Locale.current.region?.identifier)
        // A8c: the Library of Congress is off until the user turns it on.
        storedLookupSources = (defaults.array(forKey: Keys.lookupSources) as? [String])
            .map { Set($0.compactMap(LookupSource.init)) } ?? Self.defaultLookupSources
        storedAsksWikidata = (defaults.object(forKey: Keys.seriesAsksWikidata) as? Bool) ?? Self.asksWikidataByDefault
        storedSearchFindsHighlights = (defaults.object(forKey: Keys.searchFindsHighlights) as? Bool) ?? false
        storedOtherStores = (defaults.array(forKey: Keys.audibleStores) as? [String])
            .map { Set($0.compactMap(AudibleStore.init)) } ?? Self.defaultOtherStores
        status = location.status()
        storedViewMode = defaults.string(forKey: Keys.viewMode).flatMap(ViewMode.init) ?? .grid
        var kept = BookSort(
            key: defaults.string(forKey: Keys.sortKey).flatMap(BookSortKey.init) ?? .title,
            ascending: defaults.object(forKey: Keys.sortAscending) as? Bool ?? true)
        kept.fieldKey = defaults.string(forKey: Keys.sortField)
        storedSort = kept
        storedCopyOnImport = defaults.object(forKey: Keys.copyOnImport) as? Bool ?? false
        storedOpensReadyToEdit = defaults.bool(forKey: Self.opensReadyToEditKey)
        // GS10
        storedGroupsBySeries = defaults.object(forKey: Keys.groupsBySeries) as? Bool ?? false
        storedSendSquareCover = defaults.object(forKey: SendKeys.squareCover) as? Bool ?? true
        // G34
        isTidyClosed = defaults.bool(forKey: Self.tidyClosedKey)
        closedSidebarSections = Set(defaults.stringArray(forKey: Self.sectionsClosedKey) ?? [])
        sidebarOff = Set(defaults.stringArray(forKey: Self.sidebarOffKey) ?? [])
        sidebarOn = Set(defaults.stringArray(forKey: Self.sidebarOnKey) ?? [])
        closedGenreGroups = Set(
            (defaults.array(forKey: GenreKeys.closedGroups) as? [String] ?? []).compactMap(GenreGroup.init))
        // EX4: the model exists now, and each extension is told so, once.
        for start in extensions.onStart { start(self) }
    }

    private enum Keys {
        static let viewMode = "viewMode"
        static let sortKey = "sortKey"
        static let sortAscending = "sortAscending"
        static let sortField = "sortField"
        static let copyOnImport = "copyOnImport"
        static let audibleStore = "audibleStore"
        static let lookupSources = "lookupSources"
        static let seriesAsksWikidata = "seriesAsksWikidata"
        static let audibleStores = "audibleStores"
        static let groupsBySeries = "groupsBySeries"
        static let searchFindsHighlights = "searchFindsHighlights"
    }

    // MARK: Library

    public private(set) var status: LibraryStatus
    /// The library folder is there but would not open: why, as a sentence.
    public private(set) var openFailure: String?
    /// True once the library has been opened; false again while another is being opened.
    public private(set) var isLibraryOpen = false

    /// Opens the stored library and runs the launch check.
    public func start() async {
        guard busyLabel == nil else { return }
        await openLibrary()
        // PH26: on its own, once the library has been asked for. Nothing waits for it.
        startSendCleanup()
        // Which books are ticked for Hardcover is the catalogue's own. Hardcover itself is not asked
        // here: it is read when the owner asks.
        await readHardcoverTracked()
    }

    /// As `start()` the first time it is called, and nothing after that: for the window,
    /// which may be closed and opened again while the app runs.
    public func startIfNeeded() async {
        guard !hasStarted else { return }
        hasStarted = true
        await start()
    }

    @ObservationIgnored private var hasStarted = false

    /// Looks for the stored library again, and opens it if it is there now.
    public func retryLibrary() async {
        guard busyLabel == nil else { return }
        await openLibrary()
    }

    /// Whether a library folder can be chosen now: nothing is running and no question
    /// is waiting for an answer.
    public var canChooseLibrary: Bool {
        // MG7: nor while Merge Books is open.
        busyLabel == nil && storedPrompt == nil && layoutPreview == nil && mergeSession == nil
    }

    /// Makes `folder` the library. A folder that already holds other files is not taken
    /// without asking: `prompt` becomes `.chooseFolderWithFiles`.
    ///
    /// While something is running or a question is waiting, the folder is not taken and
    /// `alert` says why: it was picked in a panel, so doing nothing would look like a fault.
    public func chooseLibrary(_ folder: URL) async {
        guard busyLabel == nil else {
            alert = "VoxCarrel is busy. Choose the library folder again when it has finished."
            return
        }
        guard storedPrompt == nil else {
            alert = "Answer the question in the VoxCarrel window first, then choose the library folder again."
            return
        }
        // FL8
        guard layoutPreview == nil else {
            alert = "Finish or cancel the change of folder layout first, then choose the library folder again."
            return
        }
        // MG7
        guard mergeSession == nil else {
            alert = "Finish or cancel the merge first, then choose the library folder again."
            return
        }
        // A4
        if hasUnsavedChanges {
            ask(about: .library(folder))
            return
        }
        switch LibraryLocation.inspect(folder, places: places) {
        case .existingLibrary, .empty:
            await adopt(folder)
        case .hasOtherFiles(let count, let bookFiles):
            raise(.chooseFolderWithFiles(folder, count: count, bookFiles: bookFiles))
        case .notUsable(let why):
            alert = why
        }
    }

    /// The answer "use it anyway" to `.chooseFolderWithFiles`, for the folder that was asked about.
    public func confirmChooseLibrary(_ folder: URL) async {
        guard busyLabel == nil, case .chooseFolderWithFiles(let asked, _, _) = storedPrompt, asked == folder
        else { return }
        storedPrompt = nil
        if case .notUsable(let why) = LibraryLocation.inspect(folder, places: places) {
            alert = why
            return
        }
        await adopt(folder)
    }

    /// Shows `folder` as the library until the app is quit or a library is chosen,
    /// without remembering it. As A3: nothing of the library shown before is left showing.
    func showForNow(_ folder: URL) async {
        location.showForNow(folder)
        storedSearchText = ""
        storedSidebarSelection = .allBooks
        result = nil
        await openLibrary()
    }

    /// A3: nothing of the library shown before is left showing.
    func adopt(_ folder: URL) async {
        location.url = folder
        storedSearchText = ""
        storedSidebarSelection = .allBooks
        result = nil
        await openLibrary()
        // Said once, as the folder is chosen: Settings goes on saying it.
        if openFailure == nil, alert == nil, let place = syncedPlaceOf(folder) { alert = place.warning }
    }

    /// The synced place a folder lies in (`SyncedPlace.of`). A test seam.
    @ObservationIgnored var syncedPlaceOf: (URL) -> SyncedPlace? = { SyncedPlace.of($0) }

    /// What Settings says under the library folder while it lies in a synced place;
    /// nil for a folder in none, for no folder, and for the demo library.
    public var librarySyncNote: String? {
        guard case .available(let folder) = status, !isShowingDemoLibrary else { return nil }
        return syncedPlaceOf(folder)?.note
    }

    /// True while the library is open and the folder its books are in cannot be
    /// reached: the drive is not connected. It is looked through as it was left, and
    /// nothing that touches the files can be done.
    public internal(set) var libraryIsAway = false
    /// Whether the open library's catalogue is kept on this Mac, apart from its books.
    public internal(set) var catalogueIsOnMac = false
    /// How many books have changes that were made while the drive was away and are
    /// still to be written into their files.
    public internal(set) var heldEditCount = 0

    /// The backups of the library that is open, newest first; empty for the demo
    /// library and until they have been read.
    public internal(set) var backups: [BackupLine] = []
    /// Where every library's backups are kept under.
    @ObservationIgnored let backupsFolder: URL = AppModel.backupsFolderByDefault

    /// A1
    func openLibrary() async {
        // A26: files the app was asked to open meanwhile are imported, or refused, now.
        defer {
            hasTriedLibrary = true
            importHeldFiles()
            openHeldBookLink()
        }
        // PH26: a send was of a book of the library shown before.
        endSend()
        // MG7: a merge was of books of the library shown before.
        mergeSession = nil
        // The same for a mend that was being asked about.
        mendChapters = nil
        partsToOrder = nil
        // The genres, and anything open about them, were those of the library shown before.
        closeGenreSheets()
        // The Statistics page was of the library shown before.
        statisticsPick = nil
        statistics.reset()
        libraryCard?.close()
        libraryCard = nil
        worker = nil
        libraryIsAway = false
        catalogueIsOnMac = false
        heldEditCount = 0
        backups = []
        libraryWasChecked = false
        // WF10: the inbox was the inbox of the library shown before.
        closeInbox()
        openFailure = nil
        sidebar = SidebarData(counts: [:], browse: [:], collections: [])
        patrons = []
        patronNames = [:]
        rows = []
        rowsLoaded = false
        shownSeries = nil
        shownMissingLinks = [:]
        seriesChoice = nil
        // A shelf being made or changed was a shelf of the library shown before.
        shelfEditor = nil
        // What was to be brought in from Audible was for the library shown before, as
        // are the covers still on their way. The link itself is the Mac's, and stays.
        closeAudibleImport()
        closeAudiobookshelfImport()
        closeKindleImport()
        // What was read was matched to the books of the library shown before: brought in
        // here it would land on whichever books have the same ids.
        if readwiseBooks != nil { cancelReadwiseConnect() }
        readwiseBooks?.reading?.cancel()
        readwiseBooks = nil
        readingHistory = nil
        audibleCovers?.cancel()
        // The same for highlights: those to bring in, and the sheet of a book's own.
        closeHighlightsImport()
        highlights = nil
        passport = nil
        closeQuickLook()
        palette = nil
        // EX3: an extension's sheet was about the library shown before.
        closeExtensionSheet()
        highlightCounts = [:]
        // What Hardcover had was matched to the books of the library shown before.
        hardcoverByBook = [:]
        hardcoverLastRead = nil
        // Hidden books are out of sight again in every library that is opened.
        showsHiddenBooks = false
        if storedSidebarSelection == .hidden { storedSidebarSelection = .allBooks }
        selection = []
        anchor = nil
        inspecting = .nothing
        undoLabel = nil
        libraryCheck = nil
        missingFileTitles = []
        missingStrandedFolders = []
        // FL9: the layout, its draft and its preview were those of the library shown before.
        layoutPreview = nil
        layoutChangeIsUnresolved = false
        mergeRecoveryIsUnresolved = false
        mendRecoveryIsUnresolved = false
        partsOrderRecoveryIsUnresolved = false
        libraryPattern = .standard
        layoutPatternRead = false
        layoutStoredIsUnreadable = false
        layoutSample = nil
        showLibraryLayout()
        review = nil
        reviewIsOfUntracked = false
        // A5: a lookup was for a book or an import of the library shown before.
        closeLookup()
        strandedNames = [:]
        sentDraft = nil
        // A25: a request to quit that was waiting for an answer is called off.
        if case .quit = pending { answerQuit(false) }
        closeReply = nil
        pending = nil
        // A24: a question or a message about the library shown before is not about this one.
        storedPrompt = nil
        alert = nil
        result = nil
        // Anything still on its way from the library shown before is not wanted.
        rowsGeneration += 1
        inspectorGeneration += 1
        shown = (storedSidebarSelection, storedSearchText)
        seriesReturn = nil
        returnSelection = nil
        // GS13: the open groups were those of the library shown before.
        openGroups = []
        groupsSeen = nil
        refreshItems()

        status = location.status()
        guard case .available(let folder) = status else { return }

        nextOutsideLook = nil
        outsideLookWanted = false
        outsidePlacesSeen = nil
        busyLabel = "Opening library…"
        // Ended once, by hand: by the time the check below is over, the owner may have
        // begun something of their own, and that is not this method's to end.
        var isOpening = true
        defer { if isOpening { busyLabel = nil } }
        do {
            // Opening reads the disk and may create or migrate the catalogue: not on the main thread.
            let trashItem = trashItem
            let lookup = makeLookupService(lookupConfiguration)
            let askFile = askFile
            worker = try await Task.detached {
                try LibraryWorker(libraryRoot: folder, trashItem: trashItem, lookup: lookup, askFile: askFile)
            }.value
            await worker?.setSearchesHighlights(storedSearchFindsHighlights)
        } catch {
            openFailure =
                "The library in \"\(folder.lastPathComponent)\" could not be opened. \(UserMessage.text(for: error))"
            return
        }
        await reloadAll()
        restoreHardcoverReading()
        // The day's backup of the catalogue, before anything is asked of the library.
        await backUpIfDue()

        guard let worker else { return }
        catalogueIsOnMac = await worker.catalogueIsOnMac()
        libraryIsAway = !(await worker.booksAreReachable())
        if libraryIsAway {
            // The books' drive is not connected. Nothing is checked against the disk:
            // every file would seem to be missing. The library is looked through as it
            // was left, and opened afresh when the drive comes back.
            isOpening = false
            busyLabel = nil
            libraryWasChecked = true
            waitForBooksToReturn(with: worker)
            return
        }
        // The list first: a large library takes a few seconds to check against the
        // disk, and its books are there to be looked at meanwhile. What the owner
        // begins before the check is over waits its turn behind it, as the library
        // does one thing at a time. Not when a change of folders, a merge, a mend
        // or an order of parts was cut short: then the check puts the library right before anything is offered.
        let layoutCutShort = await worker.hasInterruptedLayoutChange()
        let mergeCutShort = await worker.hasInterruptedMerge()
        let mendCutShort = await worker.hasInterruptedMend()
        let orderCutShort = await worker.hasInterruptedPartsOrder()
        let mustPutRightFirst = layoutCutShort || mergeCutShort || mendCutShort || orderCutShort
        if !mustPutRightFirst {
            isOpening = false
            busyLabel = nil
            isCheckingLibrary = true
            // A link that started the app shows its book now, as the owner may look
            // through the books now, and not only once the check is over.
            openHeldBookLink()
        }
        await runLibraryCheck(with: worker)
        isCheckingLibrary = false
        // Another library was opened while this one was being checked: the rest is not for it.
        guard self.worker === worker else { return }
        watchOutsidePlaces(with: worker)
        watchForBooksLeaving(with: worker)
        // The drive is here: what was changed while it was away is written into the files.
        await catchUpHeldEdits(with: worker)
        guard self.worker === worker else { return }
        // WF10: the launch check is over.
        await openInbox()
        fillInContentPrints(with: worker)
        libraryWasChecked = true
        countWordsBehind()
    }

    /// Works out, a few files at a time and behind everything else, the content print
    /// of library files that have none: books that came in before prints were kept. It
    /// changes nothing the owner sees, and stops when another library is opened.
    private func fillInContentPrints(with worker: LibraryWorker) {
        Task { [weak self] in
            while true {
                guard let self, self.worker === worker else { return }
                guard let done = try? await worker.fillInContentPrints(), done > 0 else { return }
                await Task.yield()
            }
        }
    }

    /// Counts, a few books at a time and behind everything else, the words of ebooks
    /// that have not been counted: those just brought in, and those from before words
    /// were counted. One pass at a time; it stops when another library is opened. The
    /// book being looked at is read again when its count comes in.
    func countWordsBehind() {
        guard countsWordsBehind, let worker, !isCountingWords else { return }
        isCountingWords = true
        Task { [weak self] in
            defer { self?.isCountingWords = false }
            while true {
                guard let self, self.worker === worker else { return }
                guard let done = try? await worker.countWords(), done > 0 else { return }
                // The book being looked at shows its count as soon as it has one.
                if case .one(let detail, _) = self.inspecting, detail.row.book.wordCount == nil,
                   !self.hasUnsavedChanges {
                    await self.refreshInspector(keepEdits: true)
                }
                await Task.yield()
            }
        }
    }

    /// True while `countWordsBehind` has a pass under way.
    var isCountingWords = false
    /// Whether words are counted behind the list at all. Tests that look at the
    /// catalogue from outside turn it off, so that nothing is written behind their backs.
    var countsWordsBehind = AppModel.countsWordsBehindByDefault
    /// What `countsWordsBehind` starts as for a new model.
    nonisolated(unsafe) static var countsWordsBehindByDefault = true
    /// True once the library that is open has been through its launch check.
    var libraryWasChecked = false

    // MARK: Browsing

    /// True while the library that was just opened is being checked against the disk
    /// behind its list (`openLibrary`): the status bar says so.
    public internal(set) var isCheckingLibrary = false

    /// The books a figure of the Statistics page opened, while `.statisticsBooks` is shown;
    /// nil whenever anything else is.
    public internal(set) var statisticsPick: StatisticsPick?

    /// The Statistics page's figures. Made when first asked for.
    @ObservationIgnored public private(set) lazy var statistics = StatisticsModel(model: self)

    public internal(set) var sidebar = SidebarData(counts: [:], browse: [:], collections: [])
    /// The people of the open library who are not removed, the owner first.
    public internal(set) var patrons: [Patron] = []
    /// Every person the library has had, removed ones too: for a name beside an old reading.
    public internal(set) var patronNames: [Int64: String] = [:]

    /// Setting it reloads `rows`.
    public var sidebarSelection: SidebarItem {
        get { storedSidebarSelection }
        set {
            guard newValue != storedSidebarSelection else { return }
            // The Hidden list is there to be chosen only while hidden books are shown.
            if newValue == .hidden, !showsHiddenBooks { return }
            // The books of a figure are shown only while there are some to show.
            let newValue = newValue == .statisticsBooks && statisticsPick == nil ? .statistics : newValue
            guard newValue != storedSidebarSelection else { return }
            storedSidebarSelection = newValue
            // GS19: chosen by the owner, not by going back from a series.
            if !isGoingBack { forgetSeriesReturn() }
            // GH-b: nor is it where a change to the genres left it.
            genreUndo?.selection = nil
            browseChanged()
        }
    }

    /// Setting it reloads `rows`.
    public var searchText: String {
        get { storedSearchText }
        set {
            guard newValue != storedSearchText else { return }
            storedSearchText = newValue
            browseChanged()
        }
    }

    /// Remembered.
    public var viewMode: ViewMode {
        get { storedViewMode }
        set {
            guard newValue != storedViewMode else { return }
            storedViewMode = newValue
            defaults.set(newValue.rawValue, forKey: Keys.viewMode)
            // Editions are one row in the list and covers of their own in the grid.
            refreshItems()
        }
    }

    /// Remembered. Setting it re-orders `rows` at once.
    public var sort: BookSort {
        get { storedSort }
        set {
            storedSort = newValue
            defaults.set(newValue.key.rawValue, forKey: Keys.sortKey)
            defaults.set(newValue.ascending, forKey: Keys.sortAscending)
            defaults.set(newValue.fieldKey, forKey: Keys.sortField)
            rows = newValue.sorted(rows, showing: shown.0)
        }
    }

    /// GS10: whether the books of a series are shown as one group. Remembered; off to
    /// begin with. Setting it changes `items` at once.
    public var groupsBySeries: Bool {
        get { storedGroupsBySeries }
        set {
            guard newValue != storedGroupsBySeries else { return }
            storedGroupsBySeries = newValue
            defaults.set(newValue, forKey: Keys.groupsBySeries)
            refreshItems()
        }
    }

    /// Whether an import copies files and leaves the originals. Remembered.
    public var copyOnImport: Bool {
        get { storedCopyOnImport }
        set {
            storedCopyOnImport = newValue
            defaults.set(newValue, forKey: Keys.copyOnImport)
        }
    }

    /// Already sorted.
    public private(set) var rows: [BookRow] = [] {
        didSet {
            if !RowsChange.isSmall(from: oldValue.map(\.id), to: rows.map(\.id)) { rowsVersion += 1 }
            refreshItems()
        }
    }
    /// Changes whenever `rows` becomes a very different list (`RowsChange`): the list
    /// view makes its table again then, in place of having it work out what moved.
    public private(set) var rowsVersion = 0
    /// False until the open library's books have been read once: `rows` is empty before
    /// then because nothing is known yet, not because there are no books.
    private(set) var rowsLoaded = false
    public internal(set) var selection: Set<Int64> = [] {
        didSet {
            // GS13a: no selected book is left out of sight in a closed group.
            if selection != oldValue { openPartlySelectedGroups() }
        }
    }

    // MARK: Grouping by series

    private var storedGroupsBySeries: Bool
    /// GS11: `rows` as the list and the grid draw them: each a book, or, while
    /// `isGrouping`, a series with its books. Follows `rows`, `sort`, `groupsBySeries`
    /// and what the rows are the books of.
    public private(set) var items: [LibraryItem] = []
    /// GS11: whether the items are grouped: `groupsBySeries` is on, and the rows are
    /// not the books of a single series, nor the Inbox's, nor the results of a search.
    public private(set) var isGrouping = false
    /// Changes whenever `rowsVersion` does, and whenever the items become grouped or
    /// stop being: when the list view should make its table again.
    public private(set) var itemsVersion = 0
    /// One more each time the items are other items or in another order, so that the
    /// grid can show them going to their new places.
    public private(set) var itemsMove = ItemsMove()
    /// The list `items` were last worked out for.
    @ObservationIgnored private var itemsList: SidebarItem?
    @ObservationIgnored private var itemsRowsVersion = 0
    @ObservationIgnored private var itemsBySeries = false
    /// GS13: the names of the groups that are open. None at first; not remembered.
    /// A name stays while the list is not grouped, and in a list that has no such
    /// group: it goes when the list its group was seen in no longer has the group.
    public internal(set) var openGroups: Set<String> = []
    /// GS13: the list that was grouped last, and the names of its groups then.
    @ObservationIgnored private var groupsSeen: (item: SidebarItem, names: Set<String>)?
    /// GS19: where Back goes from the series that was opened from a group; nil when
    /// no series was, or the owner has chosen in the sidebar since.
    var seriesReturn: SeriesReturn?
    /// GS19: the series whose group is to be selected when the list that was gone
    /// back to has been read; nil when none is waiting.
    @ObservationIgnored var returnSelection: SeriesReturn?
    /// GS19, GS20: one more each time the model has gone back from a series and
    /// selected its books: when the grid should scroll to `itemScrollTarget`. (The
    /// list is made again then, and scrolls for that.)
    public internal(set) var seriesReturnCount = 0
    /// GS19: true while `goBackFromSeries` sets the sidebar selection.
    @ObservationIgnored var isGoingBack = false
    /// GS16: the group the last click that set the anchor was on, with the book that
    /// stands for it as `anchor`: the group is where a shift-click starts from for as
    /// long as that book is still the anchor.
    @ObservationIgnored var groupAnchor: (name: String, book: Int64)?

    /// GS11: works `items` out again. GS13: forgets the open groups that this list had
    /// when it was grouped last and has no longer; while the list is not grouped (a
    /// search, a single series, the Inbox, the setting off) the open groups are left as
    /// they are, so that they are open still when it is grouped again. GS13a: opens any
    /// closed group that now holds some selected books, not all.
    private func refreshItems() {
        let allowed = Self.allowsGrouping(shown.item, search: shown.search)
        let bySeries = storedGroupsBySeries && allowed
        // Editions of one work are one row of the list and one stack of the grid,
        // whatever the setting.
        let byEditions = allowed && SeriesGrouping.hasEditions(among: rows)
        let grouping = bySeries || byEditions
        if grouping != isGrouping || bySeries != itemsBySeries || itemsRowsVersion != rowsVersion {
            itemsVersion += 1
            itemsRowsVersion = rowsVersion
        }
        itemsBySeries = bySeries
        if grouping != isGrouping { isGrouping = grouping }
        let before = items.map(\.id)
        items = SeriesGrouping.items(from: rows, sort: storedSort, grouped: bySeries, editions: byEditions)
        if items.map(\.id) != before {
            itemsMove = ItemsMove(count: itemsMove.count + 1, staysInList: itemsList == shown.item)
        }
        itemsList = shown.item
        if grouping {
            let names = Set(groups.map(\.name))
            if let seen = groupsSeen, seen.item == shown.item {
                let gone = seen.names.subtracting(names)
                if !openGroups.isDisjoint(with: gone) { openGroups.subtract(gone) }
            }
            groupsSeen = (shown.item, names)
        }
        openPartlySelectedGroups()
    }

    /// The book the list should scroll to when it has been made again (`rowsVersion`):
    /// the first of the selected books that is shown; nil when none is.
    public var scrollTarget: Int64? {
        rows.first { selection.contains($0.id) }?.id
    }

    /// A click in the grid.
    public func click(_ id: Int64, modifiers: SelectionLogic.Modifiers) {
        let clicked = SelectionLogic.click(
            id, modifiers: modifiers, order: rows.map(\.id), selection: selection, anchor: anchor)
        requestSelection(clicked.selection, anchor: clicked.anchor)
    }

    /// Selects exactly these books (those of them that are shown): for the list view and the keyboard.
    ///
    /// SV7: every row at once is Select All in the list, which is the table's own and
    /// arrives here: as `selectAll`, it selects the library's books and not the rows
    /// that stand for books the library does not have.
    public func select(_ ids: Set<Int64>) {
        var shownIds = ids.intersection(rows.map(\.id))
        if shownIds.count == rows.count, holdsMissing(shownIds) {
            let books = shownIds.filter { $0 > 0 }
            if !books.isEmpty { shownIds = books }
        }
        var newAnchor = anchor.flatMap { shownIds.contains($0) ? $0 : nil }
        if shownIds.count == 1 { newAnchor = shownIds.first }
        requestSelection(shownIds, anchor: newAnchor)
    }

    /// Selects every book that is shown. SV7: not the rows that stand for books the
    /// library does not have: there is nothing that can be done to them all at once.
    public func selectAll() {
        requestSelection(Set(rows.filter { !$0.isMissing }.map(\.id)), anchor: anchor)
    }

    /// An arrow key in the grid, which shows the rows in `columns` columns: selects only
    /// the book the arrow leads to (`SelectionLogic.move`). Returns that book when it is
    /// now the selection, for the grid to scroll to; nil when there are no books, or the
    /// move is waiting for an answer about unsaved changes.
    @discardableResult
    public func moveSelection(_ direction: SelectionLogic.Direction, columns: Int) -> Int64? {
        guard
            let id = SelectionLogic.move(
                direction, columns: columns, order: rows.map(\.id), selection: selection, anchor: anchor)
        else { return nil }
        requestSelection([id], anchor: id)
        return selection == [id] ? id : nil
    }

    /// The books a context menu opened on this book is for: the selection when the book
    /// is part of it, otherwise the book alone.
    public func contextTarget(for id: Int64) -> Set<Int64> {
        selection.contains(id) ? selection : [id]
    }

    /// A context menu is being opened on this book: a book that is not selected becomes
    /// the selection, so that what the menu acts on is what is seen to be selected.
    /// While there are unsaved changes the selection is left alone, and no question is
    /// asked; the menu still acts on `contextTarget(for:)`.
    public func contextClick(_ id: Int64) {
        guard !selection.contains(id), !hasUnsavedChanges, rows.contains(where: { $0.id == id }) else { return }
        applySelection([id], anchor: id)
    }

    private var storedSidebarSelection = SidebarItem.allBooks
    private var storedSearchText = ""
    private var storedViewMode: ViewMode
    private var storedSort: BookSort
    private var storedCopyOnImport: Bool
    /// Where a shift-click's range starts.
    @ObservationIgnored var anchor: Int64?
    /// What `rows` holds the books of. Differs from the stored values while a reload is
    /// on its way, or is waiting for an answer about unsaved changes.
    @ObservationIgnored var shown: (item: SidebarItem, search: String) = (.allBooks, "")
    @ObservationIgnored private var rowsGeneration = 0
    @ObservationIgnored var inspectorGeneration = 0

    func browseChanged() {
        latestReload = spawn { await self.reloadRows() }
    }

    /// The rows for the sidebar selection and search text as they are now. A5, A8.
    private func reloadRows() async {
        let item = storedSidebarSelection
        let search = storedSearchText
        guard let worker else {
            shown = (item, search)
            refreshItems()
            return
        }
        rowsGeneration += 1
        let generation = rowsGeneration
        do {
            // WF24: the inbox has no book rows, and the library is not asked for any.
            if item == .statisticsBooks { await worker.setStatisticsBookIds(statisticsPick?.bookIds ?? []) }
            let read = item.showsNoBookRows
                ? ShownBooks(rows: [], series: nil) : try await worker.shownBooks(for: item, search: search)
            await beforeApplyingRows?(search)
            // A5: a newer reload has started (or finished) since; its answer is the one wanted.
            guard generation == rowsGeneration else { return }
            let fetched = withMissingRows(read, search: search)
            let ids = Set(fetched.map(\.id))
            // A8: showing these rows would take a book with unsaved edits out of the selection.
            if hasUnsavedChanges, !selection.isSubset(of: ids) {
                ask(about: .browse)
                return
            }
            shownSeries = read.series
            shownMissingLinks = read.missingLinks
            if !item.showsNoBookRows { highlightCounts = read.highlightCounts }
            // Before the rows: the items are worked out from the rows and what they are of.
            shown = (item, search)
            if item != .statisticsBooks { statisticsPick = nil }
            rows = storedSort.sorted(fetched, showing: item)
            rowsLoaded = true
            // GS19
            selectReturnedSeries()
            if !selection.isSubset(of: ids) {
                setSelection(selection.intersection(ids), anchor: anchor)
                await refreshInspector()
            }
        } catch {
            show(error)
        }
    }

    /// A place where books are kept outside the library has gone or come back: the
    /// rows are read again for their marks, and the book in the inspector for its
    /// files. Edits being made are kept.
    func outsidePlacesChanged() async {
        await reloadRows()
        await refreshInspector()
        lookAtFilesBehind(outsideNow: true)
    }

    /// Asks the disk about the library's files behind everything else, and shows what it
    /// says: the size of the library, and which books kept outside it cannot be reached.
    ///
    /// Not while the library waits: 850 files on a network drive held the first list back
    /// for eight seconds. A file is asked its size once. Those outside the library are
    /// looked for again after a change, but not within `outsideLookSpacing` of the last
    /// time, unless `outsideNow`: their place has gone or come back.
    func lookAtFilesBehind(outsideNow: Bool = false) {
        guard let worker else { return }
        if outsideNow { outsideLookWanted = true }
        // One at a time: what is asked for meanwhile is done when this one is over. Of one
        // library: a drive that never answers does not keep the next one waiting.
        guard lookingWorker !== worker else { return looksAtFilesAgain = true }
        lookingWorker = worker
        spawn { [self] in
            repeat {
                looksAtFilesAgain = false
                await lookAtFiles(with: worker)
            } while lookingWorker === worker && self.worker === worker && looksAtFilesAgain
            if lookingWorker === worker { lookingWorker = nil }
        }
    }

    private func lookAtFiles(with worker: LibraryWorker) async {
        let began = Date()
        let outsideAgain = outsideLookWanted || (nextOutsideLook.map { began >= $0 } ?? true)
        // What the places are like as the files are looked for: `watchOutsidePlaces` has
        // them looked for again when that changes.
        if outsideAgain {
            // Let go of as the look begins: a place that goes during it is looked for again.
            outsideLookWanted = false
            let places = try? await worker.outsidePlacesReached()
            guard self.worker === worker else { return }
            outsidePlacesSeen = places
        }
        guard let files = try? await worker.filesToLookAt(outsideAgain: outsideAgain), !files.isEmpty,
              let looks = await answers(about: files, with: worker) else { return }
        await show(looks, with: worker)
        // A drive slow to wake says nothing at first: those files are asked about once more.
        let silent = Set(looks.filter { $0.size == nil }.map(\.id))
        if !silent.isEmpty {
            try? await Task.sleep(for: lookAgainAfter)
            if let again = await answers(about: files.filter { silent.contains($0.id) }, with: worker) {
                await show(again, with: worker)
            }
        }
        // A look that took long is not soon repeated: never more than a tenth of the time.
        if outsideAgain, self.worker === worker {
            let took = Date().timeIntervalSince(began)
            nextOutsideLook = Date().addingTimeInterval(outsideLookSpacing == 0 ? 0 : max(outsideLookSpacing, took * 9))
        }
    }

    /// What the disk says of these files; nil when another library was opened meanwhile.
    private func answers(
        about files: [LibraryWorker.FileToLookAt], with worker: LibraryWorker
    ) async -> [LibraryWorker.FileLook]? {
        var looks: [LibraryWorker.FileLook] = []
        // A few at a time, so that it stops soon after another library is opened.
        for start in stride(from: 0, to: files.count, by: 50) {
            guard self.worker === worker else { return nil }
            let some = files[start..<min(start + 50, files.count)]
            looks += await Task.detached(priority: .utility) {
                some.map { LibraryWorker.FileLook(id: $0.id, path: $0.path, size: worker.askFile($0.url)) }
            }.value
        }
        return looks
    }

    private func show(_ looks: [LibraryWorker.FileLook], with worker: LibraryWorker) async {
        guard let found = try? await worker.note(looks), self.worker === worker else { return }
        if sidebar.diskBytes != found.bytes { sidebar.diskBytes = found.bytes }
        let marked = rows.map { row in
            var row = row
            row.isOutOfReach = row.book.keptOutside && found.outOfReach.contains(row.id)
            return row
        }
        if marked != rows { rows = marked }
        // Statistics has its sizes from here.
        if showsStatistics { await statistics.reload() }
    }

    /// Reads everything again after the library may have changed: sidebar, undo label,
    /// rows, and the inspector with fresh file ids. A11.
    ///
    /// A13: unsaved edits are carried over to the books as they are now, unless
    /// `keepEdits` is false. A book with unsaved edits that is no longer among the rows
    /// stays selected, and so stays in the inspector, until the edits are saved or
    /// discarded.
    func reloadAll(keepEdits: Bool = true) async {
        guard let worker else { return }
        rowsGeneration += 1
        let generation = rowsGeneration
        do {
            // A check that is shown only where acted on is asked for while something
            // offers to act on it, and not otherwise: said afresh each time, since what
            // is offered can change while the library is open.
            await worker.setTidyChecksActedOn(tidyChecksActedOn)
            sidebar = try await worker.sidebar()
            let everyone = try await worker.patrons(includingRemoved: true)
            patrons = everyone.filter { !$0.isRemoved }
            patronNames = Dictionary(everyone.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            heldEditCount = (try? await worker.heldEditCount()) ?? 0
            undoLabel = try await worker.undoLabel()
            // GH-b: what Undo would reverse is no longer the change to the genres.
            if undoLabel != genreUndo?.label { genreUndo = nil }
            // FL9: the layout setting follows the library's pattern whenever that has
            // changed; a draft is otherwise left as it was typed.
            let pattern = try await worker.folderPattern()
            layoutStoredIsUnreadable = try await worker.storedFolderPatternIsUnreadable()
            layoutSample = try await worker.layoutSample()
            if !layoutPatternRead || pattern.text != libraryPattern.text {
                libraryPattern = pattern
                layoutPatternRead = true
                showLibraryLayout()
            }
            if generation == rowsGeneration {
                // GH-b: the selection goes with a genre that was renamed or merged.
                if let moved = genreSelection(following: sidebar) { storedSidebarSelection = moved }
                // A browse value or a collection that no longer exists has no books to show.
                if !sidebar.contains(storedSidebarSelection) { storedSidebarSelection = .allBooks }
                // WF13
                if storedSidebarSelection == .inbox, !showsInbox { storedSidebarSelection = .allBooks }
                if storedSidebarSelection == .hidden, !showsHiddenBooks { storedSidebarSelection = .allBooks }
                if storedSidebarSelection == .statisticsBooks, statisticsPick == nil { storedSidebarSelection = .statistics }
                let item = storedSidebarSelection
                let search = storedSearchText
                // WF24
                if item == .statisticsBooks { await worker.setStatisticsBookIds(statisticsPick?.bookIds ?? []) }
                let read = item.showsNoBookRows
                    ? ShownBooks(rows: [], series: nil) : try await worker.shownBooks(for: item, search: search)
                if generation == rowsGeneration {
                    // SV13: the series' list is read again with its books, from the catalogue.
                    let fetched = withMissingRows(read, search: search)
                    shownSeries = read.series
                    shownMissingLinks = read.missingLinks
                    if !item.showsNoBookRows { highlightCounts = read.highlightCounts }
                    shown = (item, search)
                    if item != .statisticsBooks { statisticsPick = nil }
                    rows = storedSort.sorted(fetched, showing: item)
                    rowsLoaded = true
                    if !(keepEdits && hasUnsavedChanges) {
                        selection.formIntersection(fetched.map(\.id))
                    }
                    // GS19
                    selectReturnedSeries(orWait: true)
                }
            }
        } catch {
            show(error)
        }
        await refreshInspector(keepEdits: keepEdits)
        // The Statistics page, while it is shown, follows the library: an import, an undo
        // or a change of a reading counts at once.
        if showsStatistics { await statistics.reload() }
        await checkBadges()
        // Books that have just come in are counted too, once the library has been checked.
        if libraryWasChecked { countWordsBehind() }
        lookAtFilesBehind()
    }

    // MARK: Convert to EPUB

    /// What an EPUB is made of a book's ebook with.
    @ObservationIgnored let ebookConverter: any EbookConverter

    // MARK: Send to Kindle

    enum KindleKeys {
        static let address = "kindleAddress"
    }

    /// What a book is handed to, to be sent to the Kindle.
    @ObservationIgnored let kindleSender: any KindleSender

    // MARK: Demo library

    /// Where the library of a calibre trial is made: the app's own folder. A test seam.
    @ObservationIgnored var calibreTrialRoot = CatalogueHome.standardFolder.deletingLastPathComponent()
    /// Where demo libraries are made. A test seam.
    @ObservationIgnored var demoRoot = FileManager.default.temporaryDirectory
    /// How a demo library is made in an empty place. A test seam.
    @ObservationIgnored var demoMaker: @Sendable (URL) throws -> Void = { try DemoContent.makeLibrary(at: $0) }
    /// Fetches the pack of real books for the demo and gives the file, or nil when it
    /// could not be had. A test seam.
    @ObservationIgnored var samplePack: @Sendable () async -> URL? = { await SamplePackFetch.fetch() }

    // MARK: Export Diagnostics

    /// Where a diagnostics report gets what it says of the app and the Mac. Tests give
    /// one that asks the system nothing.
    @ObservationIgnored public var diagnosticsSource: any DiagnosticsSource = SystemDiagnosticsSource()
    /// Report a Problem; not nil shows its sheet.
    public internal(set) var problemReport: ProblemReportDraft?
    /// Writes a message with a file in the mail program: address, subject, body, file.
    /// False when no mail program can. A test seam.
    @ObservationIgnored var problemMail: @MainActor (String, String, String, URL) -> Bool = {
        AppModel.composeProblemMail(to: $0, subject: $1, body: $2, attaching: $3)
    }
    /// The Kindle's address as it is kept; empty when none is.
    var storedKindleAddress: String
    /// What the field in Settings holds, kept or not.
    var kindleAddressText: String
    /// The sizes over which a book is not sent. Tests give smaller ones.
    @ObservationIgnored var kindleLimits = KindleLimits.none

    // MARK: Hidden books

    @ObservationIgnored let ownerCheck: any OwnerCheck
    /// Whether hidden books are being shown: the Hidden list is in the sidebar. Kept
    /// nowhere: off at every launch, and whenever another library is opened.
    public internal(set) var showsHiddenBooks = false
    /// True while the owner is being asked to prove who they are.
    var isCheckingOwner = false

    /// Empties the list until the library has been read again, as before the first
    /// reading: for when what was listed must be out of sight at once.
    func forgetShownRows() {
        rowsGeneration += 1
        rows = []
        rowsLoaded = false
        shownSeries = nil
        shownMissingLinks = [:]
    }

    // MARK: Missing books of a series

    /// The series the rows are the books of, with what the catalogue holds of Audible's
    /// list of it; nil while the rows are of anything else.
    var shownSeries: ShownSeries?
    /// For the rows of Up Next that stand for books the library does not have: the
    /// series each is missing from, by the row's id. Empty while anything else is shown.
    var shownMissingLinks: [Int64: SeriesLink] = [:]
    /// SV3: the Audible series the owner is being asked to choose between; nil when
    /// they are not being asked.
    var seriesChoice: PendingSeriesChoice?
    private var storedShowsHiddenMissing = false

    /// SV5: whether the entries of Audible's list that the owner has hidden are shown
    /// among the missing ones. Not remembered. Setting it changes `rows` at once.
    public var showsHiddenMissing: Bool {
        get { storedShowsHiddenMissing }
        set {
            guard newValue != storedShowsHiddenMissing else { return }
            storedShowsHiddenMissing = newValue
            // Up Next never has a hidden book, and its missing rows are not a series' own.
            guard shown.item != .upNext, shown.item != .missingFromSeries else { return }
            let books = ShownBooks(rows: rows.filter { !$0.isMissing }, series: shownSeries)
            let all = withMissingRows(books, search: shown.search)
            rows = storedSort.sorted(all, showing: shown.item)
            // A hidden row that is no longer shown is no longer selected. Nothing else
            // is let go: a book with unsaved edits stays selected though it is not shown.
            let shownIds = Set(all.map(\.id))
            let ids = selection.filter { $0 > 0 || shownIds.contains($0) }
            if ids != selection { applySelection(ids, anchor: nil) }
        }
    }

    /// SV5, SV6: the library's books, and after them a row for each book of Audible's
    /// list of the series that the library does not have. Only for a series, and never
    /// among the results of a search.
    ///
    /// Each book of the series says on its row how it stands with the list
    /// (`BookRow.seriesNote`), in a search too.
    private func withMissingRows(_ read: ShownBooks, search: String) -> [BookRow] {
        let books = SeriesRows.annotated(read.rows, with: read.series?.completeness)
        guard search.trimmed.isEmpty else { return books }
        return books + SeriesRows.rows(of: read.series?.completeness, showingHidden: storedShowsHiddenMissing)
    }

    /// SV7, SV14: whether any of these is the id of a row that stands for a book the
    /// library does not have. Such an id is no book's: no book command applies to it,
    /// and the library is never asked about it.
    func holdsMissing(_ ids: Set<Int64>) -> Bool {
        ids.contains { $0 <= 0 }
    }

    /// SV8: what is inspected when a missing row is among the selected: the one
    /// missing row when it is all there is, otherwise nothing.
    private func inspectingMissing(_ ids: Set<Int64>) -> Inspecting {
        guard ids.count == 1, let id = ids.first, let entry = rows.first(where: { $0.id == id })?.missing
        else { return .nothing }
        return .missing(entry)
    }

    // MARK: Selecting

    /// What was asked for while there were unsaved changes, kept until the user answers.
    enum PendingChange {
        case selection(Set<Int64>, anchor: Int64?)
        /// The sidebar selection and search text are already stored; `shown` has the old ones.
        case browse
        case library(URL)
        /// A25: the app was asked to quit; `quitReply` is waiting for the answer.
        case quit
        /// The window was asked to close; `closeReply` is waiting to close it.
        case closeWindow
    }

    @ObservationIgnored var pending: PendingChange?

    /// A8
    func requestSelection(_ ids: Set<Int64>, anchor: Int64?) {
        guard ids != selection else {
            self.anchor = anchor
            return
        }
        if hasUnsavedChanges {
            ask(about: .selection(ids, anchor: anchor))
        } else {
            applySelection(ids, anchor: anchor)
        }
    }

    /// A24: puts a question to the user, unless one is waiting already: there is only
    /// ever one. Returns whether it was put.
    @discardableResult
    func raise(_ question: PendingPrompt) -> Bool {
        guard storedPrompt == nil else { return false }
        storedPrompt = question
        return true
    }

    /// Asks about unsaved changes before doing `change`.
    ///
    /// A24: while a question is waiting, no other is asked and `change` is forgotten;
    /// a change of sidebar selection or search text is taken back, so that what is
    /// stored is what the rows show. The one exception is a newer change of sidebar or
    /// search while the unsaved-changes question about an older one is up: the stored
    /// values are the newer ones already, and the answer applies those.
    private func ask(about change: PendingChange) {
        if raise(.unsavedChanges) {
            pending = change
            return
        }
        guard case .browse = change else { return }
        if storedPrompt == .unsavedChanges, case .browse = pending { return }
        storedSidebarSelection = shown.item
        storedSearchText = shown.search
        returnSelection = nil
    }

    /// Selects, shows what is already known about the selection, and fetches the rest.
    func applySelection(_ ids: Set<Int64>, anchor: Int64?) {
        setSelection(ids, anchor: anchor)
        latestInspectorRefresh = spawn { await self.refreshInspector() }
    }

    /// A9, as far as it can be done without asking the library: a single book is shown
    /// from its row, without files, until `refreshInspector` has its details.
    private func setSelection(_ ids: Set<Int64>, anchor: Int64?) {
        selection = ids
        self.anchor = anchor
        // SV8
        if holdsMissing(ids) {
            inspecting = inspectingMissing(ids)
            return
        }
        if ids.count == 1, let id = ids.first {
            if case .one(let detail, _) = inspecting, detail.row.id == id { return }
            if let row = rows.first(where: { $0.id == id }) {
                let detail = BookDetail(row: row, files: [], chapterCount: 0, collectionIds: [])
                inspecting = .one(detail, BookDraft(book: row.book))
            } else {
                inspecting = .nothing
            }
        } else if ids.isEmpty {
            inspecting = .nothing
        } else {
            inspecting = .many(BulkDraft(books: rows.filter { ids.contains($0.id) }.map(\.book)))
        }
    }

    /// Forgets what was asked for, and puts the sidebar selection and search text back
    /// to what the rows show.
    func cancelPending() {
        if case .browse = pending {
            storedSidebarSelection = shown.item == .statisticsBooks && statisticsPick == nil ? .statistics : shown.item
            storedSearchText = shown.search
            returnSelection = nil
        }
        if case .quit = pending { answerQuit(false) }
        closeReply = nil
        pending = nil
    }

    /// Does what was asked for, now that there are no unsaved changes in the way.
    func applyPending(_ change: PendingChange?) async {
        switch change {
        case .selection(let ids, let anchor):
            applySelection(ids.intersection(rows.map(\.id)), anchor: anchor)
            await latestInspectorRefresh?.value
        case .browse:
            await reloadRows()
        case .library(let folder):
            await chooseLibrary(folder)
        case .quit:
            answerQuit(true)
        case .closeWindow:
            let close = closeReply
            closeReply = nil
            close?()
        case nil:
            break
        }
    }

    // MARK: Activity

    /// Not nil while an operation runs: what to show beside the progress indicator.
    public internal(set) var busyLabel: String? {
        didSet {
            // A26
            if busyLabel == nil {
                importHeldFiles()
                // WF12: a check of the inbox that was put off while the operation ran.
                resumeInboxCheck()
            }
        }
    }
    /// A plain sentence, dismissed by the view.
    public var alert: String?

    /// Badges just earned, said once in a strip at the top of the window; nil when there
    /// are none to say.
    public internal(set) var newBadges: NewBadges?
    /// How many of the nine badges the owner has, for the sidebar.
    public internal(set) var earnedBadgeCount = 0
    /// Shown as a sheet when not clean.
    public var result: ResultSummary?

    /// The question waiting for an answer. Setting it to nil dismisses the question; for
    /// `.unsavedChanges` that is the same as answering Cancel.
    public var prompt: PendingPrompt? {
        get { storedPrompt }
        set {
            if storedPrompt == .unsavedChanges, newValue != .unsavedChanges { cancelPending() }
            storedPrompt = newValue
        }
    }

    /// The operation Undo would reverse, e.g. "Import 3 books"; nil when there is none.
    public private(set) var undoLabel: String?
    /// Not nil when the launch check found something to tell.
    public internal(set) var libraryCheck: ReconcileReport?
    /// Whether the check now shown was asked for by the owner, not made at launch.
    var libraryCheckWasAsked = false

    /// A18: reverses the last import or edit. When the files cannot be put back nothing
    /// is changed, `alert` says why, and Undo can be tried again.
    public func undo() async {
        // FL12
        guard filesCanChange else { return }
        // GH-b: when it is a change to the genres that is undone, the selection goes back with it.
        var undone: GenreUndo?
        if let last = genreUndo, last.label == undoLabel, busyLabel == nil {
            genreFollow = GenreFollow(renames: last.renames, selection: last.selection)
            undone = last
        }
        await perform("Undoing…") { worker in
            let report = try await worker.undoLast()
            if !report.leftMended.isEmpty { self.alert = UserMessage.leftMended(report) }
            if let part = report.marksLeft { self.alert = UserMessage.marksLeft(part) }
            // GH27: what is not saved yet goes back with the list, before it is read again.
            if let undone { self.returnUnsavedGenres(undone) }
        }
        genreFollow = nil
        // WF20: an import from the Inbox that is undone leaves its books waiting again,
        // and a copy that is undone changes nothing in the watch folder for the watcher to see.
        if showsInbox { requestInboxCheck() }
    }

    public func dismissLibraryCheck() {
        libraryCheck = nil
    }

    /// The titles of the books the launch check found files missing from, in
    /// alphabetical order.
    var missingFileTitles: [String] = []
    /// Of the folders the launch check named as left out of place, those that were not
    /// on the disk where it said when it ran.
    var missingStrandedFolders: Set<URL> = []
    /// For the launch check's half-moved files, the name each very likely had.
    var strandedNames: [URL: String] = [:]

    /// Q11: closes the launch check and shows the books that need attention, with no
    /// search in the way.
    public func showNeedsAttention() {
        libraryCheck = nil
        searchText = ""
        sidebarSelection = .needsAttention
    }

    var storedPrompt: PendingPrompt?

    // MARK: Folder layout

    /// The pattern the open library files its books by, as last read from it.
    var libraryPattern = FolderPattern.standard
    /// What the pattern field of the settings holds.
    var layoutDraft = FolderPattern.standard.text
    /// Whether Custom was chosen, or has to be because no preset is the draft.
    var layoutCustomChosen = false
    /// The book of the library that a layout is shown with when none is selected.
    var layoutSample: LayoutSample?
    /// Whether the open library has a pattern stored that could not be read, so that
    /// `libraryPattern` is the standard one standing in for it.
    var layoutStoredIsUnreadable = false
    /// False until the open library's pattern has been read once.
    @ObservationIgnored var layoutPatternRead = false
    /// FL5: what the change of layout being previewed would do; not nil shows the sheet.
    public internal(set) var layoutPreview: LayoutPreview?
    /// FL12: true while a change of folder layout that was interrupted has not been put
    /// right: nothing that moves or rewrites files can be done. The same while a merge
    /// of books that was interrupted has not been (`mergeRecoveryIsUnresolved`).
    public internal(set) var layoutChangeIsUnresolved = false
    /// True while what is unresolved is a merge of books that was interrupted.
    public internal(set) var mergeRecoveryIsUnresolved = false
    /// True while what is unresolved is a mend of audio files that was interrupted.
    public internal(set) var mendRecoveryIsUnresolved = false
    /// True while what is unresolved is an order of parts that was interrupted.
    public internal(set) var partsOrderRecoveryIsUnresolved = false

    /// True while there is a question or a message for the user: the window that shows
    /// them must be brought in front of whatever else is open (Settings, say), and
    /// opened again if it was closed.
    ///
    /// The same while a change of folder layout is being worked out or previewed: it is
    /// asked for in Settings, and shown by the library window.
    public var wantsToBeSeen: Bool {
        storedPrompt != nil || alert != nil || layoutPreview != nil || busyLabel == LayoutText.planningLabel
            // Linking is asked for in Settings, and its sheet is the library window's.
            || audibleLink != nil
    }

    // MARK: Quitting

    /// What to tell the system when the app is asked to quit.
    public enum QuitAnswer: Sendable {
        /// Quit at once.
        case now
        /// A question has been put to the user; `reply` will be called with the answer.
        case later
        /// Do not quit.
        case cancel
    }

    /// A25: the app has been asked to quit.
    ///
    /// With unsaved changes the unsaved-changes question is asked, and `reply` is
    /// called once with whether to quit: true after Save (if the save went through) or
    /// Discard, false after Cancel. The app does not quit while an operation is running
    /// (it may be moving files), nor over another question that is waiting.
    public func requestQuit(reply: @escaping @MainActor (Bool) -> Void) -> QuitAnswer {
        guard busyLabel == nil else {
            alert = "VoxCarrel is still working. Quit when it has finished."
            return .cancel
        }
        if let why = extensions.whyQuitWaits {
            alert = why
            return .cancel
        }
        guard hasUnsavedChanges else {
            // PH26
            endSend()
            removeSharePackagesHeld()
            return .now
        }
        guard storedPrompt == nil else { return .cancel }
        quitReply = reply
        ask(about: .quit)
        return .later
    }

    @ObservationIgnored private var quitReply: (@MainActor (Bool) -> Void)?

    /// The library window is asked to close. True when it may close now: there is
    /// nothing unsaved. Otherwise it stays, the unsaved-changes question is put, and
    /// `close` is called once after Save (if the save went through) or Discard; after
    /// Cancel it is never called. While another question is waiting the window stays
    /// and nothing more is asked.
    public func requestCloseWindow(close: @escaping @MainActor () -> Void) -> Bool {
        guard hasUnsavedChanges else { return true }
        guard storedPrompt == nil else { return false }
        closeReply = close
        ask(about: .closeWindow)
        return false
    }

    @ObservationIgnored private var closeReply: (@MainActor () -> Void)?

    /// Whether an import is running, and which: see `confirmImport`.
    @ObservationIgnored var isImporting = false
    /// The covers of the import that is running; nil when none is.
    public internal(set) var importShow: ImportShow?
    /// The books the last import brought in, for the grid to point out.
    public internal(set) var landed = LandedBooks()
    @ObservationIgnored var importRun = 0

    private func answerQuit(_ quit: Bool) {
        let reply = quitReply
        quitReply = nil
        // PH26
        if quit {
            endSend()
            removeSharePackagesHeld()
        }
        reply?(quit)
    }


    func show(_ error: Error) {
        alert = UserMessage.text(for: error)
    }

    /// Starts an operation: nil when one is already running or no library is open (A16).
    ///
    /// FL8: nor while a change of folder layout is being previewed, unless the
    /// operation is that change (`overLayoutPreview`).
    ///
    /// PH28: nor while Send to Phone is open, unless the operation is one of its own.
    /// MG7: the same for Merge Books.
    func begin(_ label: String, overLayoutPreview: Bool = false) async -> LibraryWorker? {
        guard busyLabel == nil, let worker, layoutPreview == nil || overLayoutPreview,
              sendSession == nil || sendIsActing, mergeSession == nil || mergeIsActing
        else { return nil }
        busyLabel = label
        await beforeOperation?()
        return worker
    }

    /// Ends an operation: everything is read again (A11), whether or not it succeeded (A17).
    func finish(keepEdits: Bool = true) async {
        await reloadAll(keepEdits: keepEdits)
        busyLabel = nil
    }

    /// Runs `work` as one operation. An error it throws is shown as a sentence.
    func perform(_ label: String, _ work: (LibraryWorker) async throws -> Void) async {
        guard let worker = await begin(label) else { return }
        do {
            try await work(worker)
        } catch {
            show(error)
        }
        await finish()
    }

    // MARK: Import

    /// A list of books held somewhere, read from a file and waiting for a yes; not nil
    /// shows the question. Nothing has changed while it waits.
    public internal(set) var heldListOffer: HeldListOffer?

    /// Whether the sheet for adding a book held elsewhere, by hand, is open.
    public internal(set) var isAddingHeldBook = false

    /// A list file chosen and waiting to be told where its books are held; not nil shows the question.
    public internal(set) var heldListFile: URL?

    /// The import being reviewed; not nil shows the sheet. Changed through
    /// `updateReview`, closed by `confirmImport` or `cancelImport`.
    public internal(set) var review: ImportReview? {
        didSet {
            // An import to review takes the window: a lookup for the inspected book, or
            // for an Audible book to add, closes, with nothing applied or added, so that
            // the import's books can be looked up.
            if oldValue == nil, review != nil {
                switch lookup?.target {
                case .book, .newAudibleBook: closeLookup()
                case .importEntry, nil: break
                }
            }
            closeLookupIfItsTargetHasGone()
        }
    }
    /// Whether the review began as a copy, to tell a choice the user made from the setting it began with.
    @ObservationIgnored var reviewBeganCopying = false
    /// Whether the review is of the files the launch check found loose in the library folder.
    @ObservationIgnored var reviewIsOfUntracked = false
    /// A26: true once the library has been looked for, whether or not it opened.
    @ObservationIgnored var hasTriedLibrary = false
    /// A26: files the app was asked to open that are waiting for the library to open, or
    /// for an operation to end.
    @ObservationIgnored var heldFiles: [URL] = []
    /// A book link the app was asked to open before the library had been looked for; it
    /// is opened once it has.
    @ObservationIgnored var heldBookLink: URL?

    // MARK: Inbox

    @ObservationIgnored let watcher: FolderWatching
    @ObservationIgnored let ticker: Ticking
    /// The time an inbox check is told it is.
    @ObservationIgnored var inboxNow: @MainActor () -> Date
    /// The books waiting in the watch folders, as the last good check found them.
    var inboxArrivals: [InboxArrival] = []
    /// The watch folders, oldest first.
    var watchFolders: [WatchFolder] = []
    /// Whether each watch folder could be looked into at the last check, by its id.
    var watchFolderAvailability: [Int64: FolderAvailability] = [:]
    /// WF23: said on the Inbox when the last check failed; nil after a good one.
    public internal(set) var inboxProblem: String?
    /// The arrivals selected in the Inbox, by id. Ids that are no longer arrivals are
    /// dropped at each check.
    public var inboxSelection: Set<String> = []
    /// WF11: true from when a check is started until no further one is wanted.
    @ObservationIgnored var inboxCheckRunning = false
    /// WF11, WF12: a check was asked for while one ran or an operation held the library.
    @ObservationIgnored var inboxCheckWanted = false
    /// The regular check, and the one a settle interval after unsettled files were
    /// seen, are each waiting with the ticker.
    @ObservationIgnored var inboxTickScheduled = false
    @ObservationIgnored var inboxRecheckScheduled = false
    /// WF11: a check for the watcher's reports is waiting with the ticker for the gap
    /// after the last one to be over.
    @ObservationIgnored var inboxWatcherCheckScheduled = false
    /// WF11: when the last check the watcher started was begun; nil when there has been none.
    @ObservationIgnored var lastWatcherCheck: Date?
    /// The folders the watcher was last started on; nil when it is stopped.
    @ObservationIgnored var watchedPaths: [String]?
    /// How many checks of the inbox have been made. For tests.
    @ObservationIgnored var inboxCheckCount = 0

    // MARK: Inspector

    /// What the inspector shows. Follows `selection`.
    public internal(set) var inspecting: Inspecting = .nothing {
        didSet {
            closeLookupIfItsTargetHasGone()
            // Another book is shown as a page again.
            if let editingBook {
                guard case .one(let detail, _) = inspecting, detail.row.id == editingBook else {
                    self.editingBook = nil
                    return
                }
            }
        }
    }
    /// The book whose form was asked for from its page; nil while pages are shown.
    var editingBook: Int64?
    private var storedOpensReadyToEdit: Bool
    /// Whether a book opens as the form that edits it, as it did before it had a page.
    public var opensBooksReadyToEdit: Bool {
        get { storedOpensReadyToEdit }
        set {
            storedOpensReadyToEdit = newValue
            defaults.set(newValue, forKey: Self.opensReadyToEditKey)
        }
    }
    /// While a save runs: the draft as it was when it was sent, to tell what has been
    /// typed since. Nil at any other time.
    @ObservationIgnored var sentDraft: Inspecting?

    /// A9: fetches what the selection needs and shows it. A13: edits not yet saved are
    /// carried over to the books as they are now, unless `keepEdits` is false.
    func refreshInspector(keepEdits: Bool = true) async {
        inspectorGeneration += 1
        let generation = inspectorGeneration
        guard let worker, !selection.isEmpty else {
            inspecting = .nothing
            return
        }
        // SV14: a missing row has nothing in the library to fetch. One that is no
        // longer shown is no longer selected.
        if holdsMissing(selection) {
            let shownIds = Set(rows.map(\.id))
            selection = selection.filter { $0 > 0 || shownIds.contains($0) }
            if holdsMissing(selection) {
                inspecting = inspectingMissing(selection)
                return
            }
            guard !selection.isEmpty else {
                inspecting = .nothing
                return
            }
        }
        do {
            if selection.count == 1, let id = selection.first {
                let detail = try await worker.detail(bookId: id)
                // The selection has changed since; a newer refresh is on its way.
                guard generation == inspectorGeneration else { return }
                guard let detail else {
                    // The book is no longer in the library.
                    selection = []
                    inspecting = .nothing
                    return
                }
                var draft = BookDraft(book: detail.row.book)
                // Read now, not before the wait: what was typed meanwhile is kept too.
                if case .one(let old, let oldDraft) = inspecting, old.row.id == id {
                    if keepEdits {
                        if oldDraft.isDirty { draft = oldDraft.reapplied(onto: detail.row.book) }
                    } else if case .one(_, let sent)? = sentDraft, sent.original.id == id, oldDraft != sent {
                        // A10: saved, but more was typed while the save ran.
                        draft = oldDraft.reapplied(changedSince: sent, onto: detail.row.book)
                    }
                }
                inspecting = .one(detail, draft)
                workOutMends()
            } else {
                // In row order; then any book that is selected only because it has unsaved edits.
                var books = rows.filter { selection.contains($0.id) }.map(\.book)
                var gone = Set<Int64>()
                for id in selection.subtracting(rows.map(\.id)).sorted() {
                    if let detail = try await worker.detail(bookId: id) {
                        books.append(detail.row.book)
                    } else {
                        gone.insert(id)
                    }
                }
                guard generation == inspectorGeneration else { return }
                if !gone.isEmpty {
                    selection.subtract(gone)
                    if selection.count < 2 {
                        await refreshInspector(keepEdits: false)
                        return
                    }
                }
                var draft = BulkDraft(books: books)
                if case .many(let old) = inspecting {
                    if keepEdits {
                        if old.isDirty {
                            draft.values = old.values
                            draft.takeGenreChanges(of: old)
                        }
                    } else if case .many(let sent)? = sentDraft {
                        // A10: saved, but more was typed while the save ran.
                        draft.values = old.values.filter { sent.values[$0.key] != $0.value }
                        draft.takeGenreChanges(of: old, since: sent)
                    }
                }
                inspecting = .many(draft)
            }
        } catch {
            guard generation == inspectorGeneration else { return }
            show(error)
        }
    }

    /// The ids in the order the rows show them, then any that are not shown.
    func ordered(_ ids: Set<Int64>) -> [Int64] {
        let shownIds = rows.map(\.id)
        return shownIds.filter(ids.contains) + ids.subtracting(shownIds).sorted()
    }

    // MARK: Looking up online

    /// The lookup that is open; not nil shows its sheet, over the import sheet when its
    /// `target` is an import entry and over the window otherwise. Opened by
    /// `beginLookup` or `beginAddAudibleBook`, closed by `applyLookup`,
    /// `addLookupSelection`, `addAudibleBookByHand` or `cancelLookup`, and whenever what
    /// it was for has gone.
    public internal(set) var lookup: LookupSession?

    /// A7: the user's own Audible store: the one searched first, whose ASIN a result
    /// carries when the store lists it, and where a book marked as on Audible is taken
    /// to be. Remembered; the Mac's region's to begin with. Changing it rebuilds what
    /// the open library looks books up with.
    public var audibleStore: AudibleStore {
        get { storedAudibleStore }
        set {
            guard newValue != storedAudibleStore else { return }
            storedAudibleStore = newValue
            defaults.set(newValue.rawValue, forKey: Keys.audibleStore)
            lookupSettingsChanged()
        }
    }

    static let defaultLookupSources: Set<LookupSource> = [.openLibrary, .audible]
    static let defaultOtherStores: Set<AudibleStore> = [.us, .uk, .au]

    /// A8b: the lookup sources that are on. Remembered; Open Library and Audible to
    /// begin with (A8c: the Library of Congress is off until it is turned on). A source
    /// that is off is never contacted: changing this rebuilds what the open library
    /// looks books up with, from the sources that are on.
    /// Whether Wikidata may be asked what a series holds. It is asked nothing else,
    /// and only by Check Series. Off, it is never contacted.
    public var asksWikidataForSeries: Bool {
        get { storedAsksWikidata }
        set {
            guard newValue != storedAsksWikidata else { return }
            storedAsksWikidata = newValue
            defaults.set(newValue, forKey: Keys.seriesAsksWikidata)
        }
    }

    private var storedAsksWikidata: Bool

    /// Whether the search field also finds books by the words of their highlights. Off
    /// to begin with: in a large library those hits crowd out titles and names. Off, it
    /// finds books by their own details alone; the highlights themselves are untouched,
    /// and are still shown on their books.
    public var searchFindsHighlights: Bool {
        get { storedSearchFindsHighlights }
        set {
            guard newValue != storedSearchFindsHighlights else { return }
            storedSearchFindsHighlights = newValue
            defaults.set(newValue, forKey: Keys.searchFindsHighlights)
            Task {
                await worker?.setSearchesHighlights(newValue)
                await reloadAll()
            }
        }
    }

    private var storedSearchFindsHighlights: Bool
    /// What `asksWikidataForSeries` is until the owner says. Tests turn it off, so
    /// that a check of a series asks only what the test set up to answer.
    nonisolated(unsafe) static var asksWikidataByDefault = true

    public var lookupSources: Set<LookupSource> {
        get { storedLookupSources }
        set {
            guard newValue != storedLookupSources else { return }
            storedLookupSources = newValue
            defaults.set(LookupSource.allCases.filter(newValue.contains).map(\.rawValue), forKey: Keys.lookupSources)
            lookupSettingsChanged()
        }
    }

    /// A8: the Audible stores searched besides the user's own. Remembered; the United
    /// States, the United Kingdom and Australia to begin with.
    public var otherAudibleStores: Set<AudibleStore> {
        get { storedOtherStores }
        set {
            guard newValue != storedOtherStores else { return }
            storedOtherStores = newValue
            defaults.set(AudibleStore.allCases.filter(newValue.contains).map(\.rawValue), forKey: Keys.audibleStores)
            lookupSettingsChanged()
        }
    }

    /// A8: the Audible stores a lookup searches: the user's own first, then the others
    /// chosen, each once.
    public var audibleStores: [AudibleStore] {
        [storedAudibleStore] + AudibleStore.allCases.filter { $0 != storedAudibleStore && storedOtherStores.contains($0) }
    }

    /// What the lookup service is built from: the sources that are on, and the stores.
    var lookupConfiguration: LookupConfiguration {
        LookupConfiguration(
            sources: sourcesInUse, audibleStores: audibleStores,
            metronToken: hasMetronToken ? metronTokens.load()?.trimmedOrNil : nil)
    }

    /// A8b: whether there is any lookup source to ask.
    var canAskLookupSources: Bool {
        !storedLookupSources.isEmpty
    }

    /// The lookup service is built again from the settings as they are now.
    ///
    /// A lookup that is open is brought into line: a search that is running is for
    /// the sources as they were, and is cancelled, its answer never shown; the results
    /// of a source that is now off go, with their ticks; and the search is made again
    /// with the sources as they are. A lookup whose values are being applied is left
    /// to finish.
    func lookupSettingsChanged() {
        worker?.setLookupService(makeLookupService(lookupConfiguration))
        guard var session = lookup else { return }
        guard session.phase != .applying else {
            session.sourcesChanged()
            lookup = session
            return
        }
        lookupSearch?.cancel()
        lookupDetailLoads.values.forEach { $0.cancel() }
        lookupDetailLoads = [:]
        // Whatever is still on its way was asked of the sources as they were.
        lookupGeneration += 1
        session.sourcesChanged(to: storedLookupSources)
        lookup = session
        startLookupSearch()
    }

    private var storedAudibleStore: AudibleStore
    private var storedLookupSources: Set<LookupSource>
    private var storedOtherStores: Set<AudibleStore>
    @ObservationIgnored private let makeLookupService: (LookupConfiguration) -> LookupService
    /// The two-letter code of the language results are preferred in: the Mac's own.
    /// Tests give another.
    @ObservationIgnored var lookupLanguage = Locale.current.language.languageCode?.identifier
    /// The search that is running, or the last that ran.
    @ObservationIgnored var lookupSearch: Task<Void, Never>?
    /// Changes whenever a lookup is opened or closed: an answer that arrives for a
    /// lookup that has closed is not for the one that is open now.
    @ObservationIgnored var lookupGeneration = 0
    /// V6: the covers of the open lookup's results, by address, and those on their way.
    @ObservationIgnored var lookupThumbnails: [URL: Data] = [:]
    @ObservationIgnored var lookupThumbnailLoads: [URL: Task<Data?, Never>] = [:]
    /// The requests for more about a result that are on their way, by the result's id.
    @ObservationIgnored var lookupDetailLoads: [String: Task<Void, Never>] = [:]
    /// The cover on its way for an Audible book that is being added; nil when none is.
    /// Closing the lookup cancels it and ends the add there and then.
    @ObservationIgnored var addCoverFetch: Task<CoverImage?, Never>?

    // MARK: Send to Phone

    enum SendKeys {
        static let squareCover = "sendSquareCover"
    }

    @ObservationIgnored let phoneLink: PhoneLinking
    @ObservationIgnored let sleepGuard: SleepGuarding
    /// What says which network the Mac is on. Tests give one they set by hand.
    @ObservationIgnored var network: LocalNetworkReading = SystemLocalNetwork()
    /// The temporary folder that VoxCarrel's own folder of send packages is made in
    /// (`sendParent(in:)`). It is never listed. Tests give a folder of their own.
    @ObservationIgnored var sendTempRoot = FileManager.default.temporaryDirectory
    /// The send that is open; not nil shows the sheet.
    var sendSession: SendSession?
    var storedSendSquareCover: Bool
    /// PH28: true while the open send runs an operation of its own (a check, a repair,
    /// a save, making the copy), which the sheet being open does not stop.
    @ObservationIgnored var sendIsActing = false
    /// PH23: what a share was handed, and the temporary folder it is in, for each share
    /// that had not reported when its sheet closed. Kept until it reports or the app quits.
    @ObservationIgnored var sharePackagesHeld: [(file: URL, folder: URL)] = []
    /// The temporary folders this run has made for sends.
    @ObservationIgnored let sendFoldersMade = SendFolderNames()
    /// The clean-up of what earlier runs left behind, which `start()` leaves running. For tests.
    @ObservationIgnored var sendCleanup: Task<Void, Never>?
    /// Awaited by that clean-up before it looks at anything. A test holds it here.
    @ObservationIgnored var beforeSendCleanup: (@Sendable () async -> Void)?
    /// PH25: whether the Mac is being kept awake for a transfer.
    @ObservationIgnored var sendKeepsAwake = false

    // MARK: Genres

    enum GenreKeys {
        static let closedGroups = "closedGenreGroups"
    }

    /// G34: the groups of the sidebar's tree that the owner has closed. Remembered.
    var closedGenreGroups: Set<GenreGroup>
    static let tidyClosedKey = "sidebarTidyClosed"
    /// Whether the sidebar's Tidy section is folded shut. Open until the owner folds it.
    var isTidyClosed: Bool
    static let sectionsClosedKey = "sidebarSectionsClosed"
    /// The other sections of the sidebar the owner has folded shut, by name. Remembered.
    var closedSidebarSections: Set<String>
    /// The lists of the sidebar's Library section the owner has turned off, by name.
    var sidebarOff: Set<String>
    /// The lists that start off and the owner has turned on, by name.
    var sidebarOn: Set<String>
    /// G23: Manage Genres; not nil shows the sheet.
    public internal(set) var genreManager: GenreManager?
    /// G14: the preview of "Update files…"; not nil shows the sheet.
    public internal(set) var genreFilesUpdate: GenreFilesUpdate?
    /// G29: Fill in Genres; not nil shows the sheet.
    public internal(set) var genreFill: GenreFillSession?
    /// GH-b: where the sidebar selection is to go when the list is next read.
    @ObservationIgnored var genreFollow: GenreFollow?
    /// GH-b: how the selection goes back if the last change to the genres is undone.
    @ObservationIgnored var genreUndo: GenreUndo?

    // MARK: Smart shelves

    /// The smart shelf being made or changed; not nil shows the sheet.
    public internal(set) var shelfEditor: ShelfEditor?

    // MARK: Hardcover account

    /// Where the keys of the sign-in are kept. Only remembered until the app says where.
    @ObservationIgnored var hardcoverKeys: any HardcoverKeyStore = InMemoryHardcoverKeyStore()
    /// Waits on this Mac for the owner coming back from Hardcover's page. Tests give their own.
    @ObservationIgnored var hardcoverReturn: any HardcoverReturning = LoopbackReturn()
    /// The app's ID at Hardcover that this build carries; nil for a build made without one.
    @ObservationIgnored var hardcoverBuiltInClientId: String? = HardcoverClient.builtIn()
    /// How long, in seconds, the owner is waited for on Hardcover's page.
    @ObservationIgnored var hardcoverWaitsFor: Double = 600
    @ObservationIgnored var hardcoverGaveUp = false
    /// The sign-in, as the key store holds it; nil when none is. Its keys are shown nowhere.
    var hardcoverSession: HardcoverSession?
    /// Counts changes of the ID the owner entered, so that what depends on it is looked at again.
    var hardcoverAppIdChanged = 0
    /// The name of the account that is connected, as Hardcover gave it.
    public internal(set) var hardcoverAccountName: String?
    /// True while the owner is away on Hardcover's page.
    public internal(set) var hardcoverIsConnecting = false
    /// Why the last attempt to connect did not; nil when it did, or none was made.
    public internal(set) var hardcoverProblem: String?
    /// What Hardcover has of the books of this library, by the book's id here, as last read.
    public internal(set) var hardcoverByBook: [Int64: HardcoverOwnedBook] = [:]
    /// How many books the Hardcover library held when it was last read, and when that was; nil before any reading.
    public internal(set) var hardcoverLastRead: (books: Int, at: Date)?
    /// True while the Hardcover library is being read.
    public internal(set) var hardcoverIsReading = false
    /// Where the last reading of Hardcover is kept on this Mac, a file for each library.
    @ObservationIgnored var hardcoverReadFolder = HardcoverKept.standardFolder
    /// The sheet that keeps books in step with Hardcover, while it is up.
    public internal(set) var hardcoverSync: HardcoverSyncSession?
    /// The sheet that brings in a Goodreads or StoryGraph export, while it is up.
    public internal(set) var readingHistory: ReadingHistorySession?
    /// The sheet that makes a library card, while it is up.
    public internal(set) var libraryCard: LibraryCardSession?
    /// The books the owner has ticked to be kept in step, as the catalogue has them.
    public internal(set) var hardcoverTracked: Set<Int64> = []

    // MARK: Audible account

    @ObservationIgnored let audibleKeys: any AudibleKeyStore
    @ObservationIgnored let audibleTransport: any AudibleTransport
    /// The text on the clipboard; nil when it holds none. Tests give their own.
    @ObservationIgnored var audibleClipboard: @MainActor () -> String? = {
        NSPasteboard.general.string(forType: .string)
    }
    /// Where a link made earlier on this Mac is kept, when there is one. Tests give a
    /// file of their own.
    @ObservationIgnored var audibleLinkFile = AudibleLinkFile.standard
    /// Downloads a cover; nil when it could not be had. Tests give their own.
    @ObservationIgnored var audibleCoverFetch: @Sendable (URL) async -> Data? = AudibleCoverDownload.fetch
    /// The account that is linked, as the key store holds it; nil when none is. Its
    /// keys are shown nowhere.
    var audibleAccount: AudibleAccount?

    /// What the last Check Connection found, a line for each library; nil until one
    /// has been made, and while one runs.
    public internal(set) var accountHealth: [AccountHealthLine]?
    public internal(set) var isCheckingConnection = false
    /// Counts the changes to the days the libraries were last read, which are kept in
    /// the settings: reading it makes a view follow them.
    var accountReadingsChanged = 0
    /// The check that is running, so that unlinking can stop it.
    @ObservationIgnored var accountCheck: Task<Void, Never>?
    /// What time it is when a good reading is noted. A test seam.
    @ObservationIgnored var accountNow: () -> Date = { Date() }
    /// Link Audible Account; not nil shows the sheet.
    public internal(set) var audibleLink: AudibleLinkSession?
    /// Import Audible Library; not nil shows the sheet.
    public internal(set) var audibleImport: AudibleImportSession?
    /// The tab the Settings window shows: one of the app's own by its name, or an extension's by its `id`.
    public var settingsTab = "general"
    /// Whether Settings shows its list of backups to restore from.
    public var isChoosingBackup = false
    /// Import from Audiobookshelf, while its sheet is up.
    public internal(set) var audiobookshelfImport: AudiobookshelfImportSession?
    /// How a file is fetched from a server to this Mac. Tests put their own in its place.
    @ObservationIgnored var audiobookshelfDownload: @Sendable (URLRequest, URL) async throws -> Int = AudiobookshelfDownload.fetch
    /// Import Kindle Library; not nil shows the sheet.
    public internal(set) var kindleImport: KindleImportSession?
    /// The sheet an extension has put on the window; see `extensionSheet`.
    var storedExtensionSheet: (any ExtensionSheet)?
    /// The covers being fetched after an import, or the last that were. Tests wait for it.
    @ObservationIgnored var audibleCovers: Task<Void, Never>?

    // MARK: Readwise account

    /// Where the keys of the sign-in are kept. Only remembered until the app says where.
    @ObservationIgnored var readwiseSignIns: any ReadwiseSignInStore = InMemoryReadwiseSignInStore()
    /// Waits on this Mac for the owner coming back from Readwise's page. Tests give their own.
    @ObservationIgnored var readwiseReturn: any HardcoverReturning = LoopbackReturn(path: ReadwiseLink.returnPath)
    /// How long, in seconds, the owner is waited for on Readwise's page.
    @ObservationIgnored var readwiseWaitsFor: Double = 600
    @ObservationIgnored var readwiseGaveUp = false
    /// The renewal under way, which everything that asks meanwhile waits for.
    @ObservationIgnored var readwiseRenewing: Task<ReadwiseSession, any Error>?
    /// The sign-in, as the store holds it; nil when there is none. Its keys are shown nowhere.
    var readwiseSession: ReadwiseSession?
    /// Counts the times something was brought in, so that Settings looks again at when.
    var readwiseBroughtInChanged = 0
    /// True while the owner is away on Readwise's page.
    public internal(set) var readwiseIsConnecting = false
    /// Why the last attempt to sign in did not, or that the sign-in has ended; nil otherwise.
    public internal(set) var readwiseProblem: String?
    /// The sheet that brings in Readwise Books, while it is up.
    public internal(set) var readwiseBooks: ReadwiseBooksSession?

    // MARK: Highlights

    @ObservationIgnored let readwiseTokens: any ReadwiseTokenStore
    /// Where the owner's Metron token is kept.
    @ObservationIgnored let metronTokens: any ReadwiseTokenStore
    /// Whether a Metron token is saved: comics can then be looked up.
    public internal(set) var hasMetronToken: Bool
    /// What is typed in the settings' Metron field. A saved token is never put here.
    public var metronTokenDraft = ""
    /// Whether a Readwise token is saved. The token itself is shown nowhere.
    public internal(set) var hasReadwiseToken: Bool
    /// What is typed into the settings' token field, until it is saved. It is kept
    /// nowhere else.
    public var readwiseTokenDraft = ""
    /// Where a token put on this Mac earlier is kept, when there is one. Tests give a
    /// file of their own.
    @ObservationIgnored var readwiseTokenFile = ReadwiseTokenFile.standard
    /// Waits when Readwise asks to be left alone a while. Tests give one that does not wait.
    @ObservationIgnored var readwiseWait: @Sendable (TimeInterval) async -> Void = {
        try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
    }
    /// Puts text on the clipboard. Tests give their own.
    @ObservationIgnored var writeClipboard: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// How many highlights each book of the library has, as last read with the rows.
    var highlightCounts: [Int64: Int] = [:]
    /// The sheet of the inspected book's highlights; not nil shows it.
    public internal(set) var highlights: HighlightsSession?
    /// The passport of one book; not nil shows it.
    public internal(set) var passport: Passport?
    /// The command palette; not nil shows it.
    public internal(set) var palette: PaletteSession?
    /// The file Quick Look is showing; nil while it is closed. The panel sets it as the owner moves through the files.
    public var quickLookURL: URL?
    /// The files Quick Look moves between.
    public internal(set) var quickLookURLs: [URL] = []
    /// Import Highlights; not nil shows the sheet.
    public internal(set) var highlightsImport: HighlightsImportSession?

    // MARK: Merge Books

    /// The merge that is open; not nil shows the sheet.
    var mergeSession: MergeSession?
    /// MG7: true while the open merge begins an operation of its own (planning again,
    /// the merge itself), which the sheet being open does not stop.
    @ObservationIgnored var mergeIsActing = false

    // MARK: Mending audio

    /// The chapters a mend would write, waiting for a yes; not nil shows the sheet.
    public internal(set) var mendChapters: MendChapters?
    /// The choice of an order for the inspected book's parts; not nil shows the sheet.
    public internal(set) var partsToOrder: PartsToOrder?

    // MARK: Checking editions

    /// K8: true while Check Edition is looking books up: it can be cancelled.
    public internal(set) var isCheckingEdition = false
    /// Not nil while Check Files or a listen for damage runs: set to true to stop it.
    @ObservationIgnored var fileCheckStop: OSAllocatedUnfairLock<Bool>?
    /// True while Check Files or a listen for damage runs, so that the progress sheet offers to stop it.
    public internal(set) var isCheckingFiles = false
    /// The lookups of a Check Edition that is running.
    @ObservationIgnored var editionCheck: Task<EditionLookups?, Never>?
    // MARK: Work in the background

    @ObservationIgnored private var background: [UUID: Task<Void, Never>] = [:]
    /// The most recent reload of the rows that a change of sidebar selection or search text started.
    @ObservationIgnored var latestReload: Task<Void, Never>?
    @ObservationIgnored var latestInspectorRefresh: Task<Void, Never>?

    /// Starts work that a property setter or a plain method cannot wait for.
    @discardableResult
    func spawn(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { @MainActor in
            await work()
            self.background[id] = nil
        }
        background[id] = task
        return task
    }

    /// Returns when nothing started by `spawn` is still running. For tests.
    func settle() async {
        while let task = background.values.first {
            await task.value
        }
    }

    // MARK: Test seams

    /// The library `lookAtFilesBehind` is at work on; and whether it is to look once more.
    @ObservationIgnored private var lookingWorker: LibraryWorker?
    @ObservationIgnored private var looksAtFilesAgain = false
    /// From when a change to the library has the files outside it looked for again.
    @ObservationIgnored private var nextOutsideLook: Date?
    /// A place outside the library has gone or come back, and its files are to be looked
    /// for whenever that was last done.
    @ObservationIgnored private var outsideLookWanted = false
    /// Whether each place outside the library could be reached when they were last looked for.
    @ObservationIgnored var outsidePlacesSeen: [String: Bool]?
    /// How long after a look that is, at the least.
    @ObservationIgnored var outsideLookSpacing: TimeInterval = 60
    /// How long a file that could not be reached is left before it is asked about once more.
    @ObservationIgnored var lookAgainAfter: Duration = .seconds(3)
    /// How the disk is asked about one file of the library (`LibraryWorker.askFile`).
    @ObservationIgnored var askFile: @Sendable (URL) -> Int64? = LibraryWorker.sizeOnDisk
    /// Awaited by every operation just after `busyLabel` is set.
    @ObservationIgnored var beforeOperation: (@Sendable () async -> Void)?
    /// Awaited by a reload of the rows when the library has answered, before the answer
    /// is used. Given the search text the reload was for.
    @ObservationIgnored var beforeApplyingRows: (@Sendable (String) async -> Void)?
    /// Awaited when a cover's file has been read, before the cover is given to the draft.
    @ObservationIgnored var beforeUsingCover: (@Sendable () async -> Void)?
    /// Whether what can be mended was last worked out with the licence for it.
    @ObservationIgnored var mendsAreWorkedOut = false
    /// Awaited when what can be mended in a book has been worked out, before it is shown.
    /// Given the book.
    @ObservationIgnored var beforeUsingMends: (@Sendable (Int64) async -> Void)?
    /// Awaited by every check of the inbox before the library is asked. An error it
    /// throws is taken as the check failing.
    @ObservationIgnored var beforeInboxCheck: (@Sendable () async throws -> Void)?
}

extension SidebarData {
    /// Whether Not Downloaded has a line: some book owned on Audible has no audio here,
    /// and some other has. With none brought over yet it would only repeat On Audible.
    var showsNotDownloaded: Bool {
        notDownloadedCount > 0 && notDownloadedCount < (counts[.onAudible] ?? 0)
    }

    /// Whether the sidebar has this item to show.
    func contains(_ item: SidebarItem) -> Bool {
        switch item {
        case .browse(let field, let value): browse[field]?.contains(value) ?? false
        // G34, G36: a group is shown while it has books, and "No genre" while a book has none.
        case .genreGroup(let group): (genreGroupCounts[group] ?? 0) > 0
        case .noGenre: noGenreCount > 0
        case .collection(let id): collections.contains { $0.id == id }
        case .shelf(let id): shelves.contains { $0.id == id }
        // Each is shown only while it has books.
        case .onKindle: kindleCount > 0
        case .notDownloaded: showsNotDownloaded
        case .comics: comicCount > 0
        // A check that finds nothing more, and has no book let off it, has no line.
        case .tidy(let check): tidy.contains { $0.check == check }
        default: true
        }
    }
}
