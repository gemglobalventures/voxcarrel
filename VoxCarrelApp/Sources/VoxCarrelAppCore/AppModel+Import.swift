import Foundation
import VoxCarrelCore

extension AppModel {
    /// A19: scans what was dropped or chosen and opens the review. Does nothing while a
    /// review is already open.
    ///
    /// Q13: only files and folders are taken; a link (dragged from a browser, say) is not.
    ///
    /// A calibre library's own folder, given by itself, is read as a calibre library
    /// (`beginCalibreImport`), so that its details and its columns come with the books.
    public func beginImport(_ urls: [URL]) async {
        let files = urls.filter(\.isFileURL)
        if files.count == 1, CalibreLibraryReader.isCalibreLibrary(files[0]) {
            await beginCalibreImport(files[0])
            return
        }
        await beginImport(files, untracked: false)
    }

    /// A26: the app has been asked to open these files and folders, by a drop on its
    /// Dock icon or from the Finder: they are imported like files dropped on the window.
    ///
    /// The user is not looking at the window, so nothing is refused without a word.
    /// Before the library has been opened, and while an operation runs, the files are
    /// held and imported when that is over. With no library open, or with an import
    /// already being reviewed, they are not taken and `alert` says what to do.
    public func openFiles(_ urls: [URL]) async {
        // Q13
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        // FL8: nor while a change of folder layout is previewed.
        // PH28: nor while Send to Phone is open. MG7: nor Merge Books.
        guard hasTriedLibrary, busyLabel == nil, layoutPreview == nil, sendSession == nil, mergeSession == nil
        else {
            heldFiles += files
            return
        }
        guard isLibraryOpen else {
            alert = status == .notChosen ? Self.openedWithNoLibraryChosen : Self.openedWithLibraryNotOpen
            return
        }
        guard review == nil else {
            alert = Self.openedDuringReview
            return
        }
        // FL12
        guard !layoutChangeIsUnresolved else {
            alert = Self.openedWhileLayoutUnresolved
            return
        }
        await beginImport(files)
    }

    static let openedWithNoLibraryChosen =
        "Choose a library folder first, then open the files with VoxCarrel again."
    static let openedWithLibraryNotOpen =
        "The library is not open, so nothing was imported. Open the files with VoxCarrel again when it is."
    static let openedWhileLayoutUnresolved =
        "Nothing can be imported until the interrupted change of folder layout is resolved. "
        + "Open the library again to see what can be done."
    static let openedDuringReview =
        "Finish or cancel the import you are reviewing, then open the files with VoxCarrel again."

    /// A26: takes up the held files again, now that the library has been looked for or
    /// an operation has ended.
    func importHeldFiles() {
        guard !heldFiles.isEmpty else { return }
        spawn {
            let files = self.heldFiles
            self.heldFiles = []
            await self.openFiles(files)
        }
    }

    /// Says how far the reading before a review has got, while it is still going: a
    /// word that comes late, after the reading has ended, changes nothing.
    func sayFilesRead(_ done: Int, of total: Int) {
        guard let label = busyLabel, label.hasPrefix(ImportReview.readingFiles) else { return }
        busyLabel = ImportReview.filesRead(done, of: total)
    }

    /// - Parameter untracked: True when the files are those the launch check found
    ///   loose in the library folder.
    private func beginImport(_ urls: [URL], untracked: Bool) async {
        // FL12: the import itself would be refused.
        guard !urls.isEmpty, review == nil, !layoutChangeIsUnresolved,
              let worker = await begin(ImportReview.readingFiles)
        else { return }
        do {
            let said: @Sendable (Int, Int) -> Void = { [weak self] done, total in
                Task { @MainActor in self?.sayFilesRead(done, of: total) }
            }
            let scan = try await untracked
                ? worker.prepareImport(untracked: urls, progress: said) : worker.prepareImport(urls, progress: said)
            if scan.seeds.isEmpty, !scan.alreadyInLibrary.isEmpty {
                alert = ImportReview.allAlreadyInLibrary(scan.alreadyInLibrary.count)
            } else if scan.seeds.isEmpty {
                alert = Self.nothingFound(skipped: scan.skipped.count)
            } else {
                // Files that are in the library already are moved into place: a copy
                // would leave the originals behind to be found again at the next launch.
                let files = scan.seeds.flatMap(\.candidate.files).map(\.url)
                let moveOnly = await worker.areInsideLibrary(files)
                reviewIsOfUntracked = untracked
                var opened = ImportReview(
                    seeds: scan.seeds, skipped: scan.skipped, copyInsteadOfMove: copyOnImport,
                    moveOnly: moveOnly, alreadyInLibrary: scan.alreadyInLibrary.count)
                opened.libraryNotCompared = scan.libraryNotCompared
                await openReview(opened)
            }
            // Reading changes nothing in the library, so there is nothing to reload.
            busyLabel = nil
        } catch {
            show(error)
            await finish()
        }
    }

    /// Shows a review that has just been made, and works out where its books would be filed.
    func openReview(_ opened: ImportReview) async {
        var opened = opened
        // FP20: the review marks and words its books by the library's own folder pattern.
        if let pattern = try? await worker?.folderPattern() { opened.folderPattern = pattern }
        review = opened
        reviewBeganCopying = opened.copyInsteadOfMove
        await fillDestinations()
    }

    private static func nothingFound(skipped: Int) -> String {
        let found = "No audiobooks or ebooks were found."
        switch skipped {
        case 0: return found
        case 1: return found + " 1 item was skipped because VoxCarrel cannot import it."
        default: return found + " \(skipped) items were skipped because VoxCarrel cannot import them."
        }
    }

    /// Changes the review. A20: the folders of the entries the change affects are worked
    /// out again, and arrive a moment later.
    public func updateReview(_ change: (inout ImportReview) -> Void) {
        guard var changed = review else { return }
        change(&changed)
        review = changed
        spawn { await self.fillDestinations() }
    }

    /// A20, A23: first which library book each changed entry matches, since an entry
    /// that joins a book has that book's folder; then the folders of the rest.
    ///
    /// R9: a matched book that has no files yet (it is on Audible only) is in no folder:
    /// the folder it will be filed in is worked out from its own details, and from the
    /// files for what those lack.
    private func fillDestinations() async {
        guard let worker else { return }
        // Answers are put into the review many at a time: the review is one value, and
        // changing it once for every book of a large import took longer than the import.
        let batch = 200
        func entriesById(_ ids: [UUID]) -> [UUID: ImportReview.Entry] {
            let wanted = Set(ids)
            var found: [UUID: ImportReview.Entry] = [:]
            for entry in review?.entries ?? [] where wanted.contains(entry.id) { found[entry.id] = entry }
            return found
        }

        var matches: [(id: UUID, match: ImportMatch?, metadata: BookMetadata)] = []
        func putMatches() {
            guard !matches.isEmpty, var changed = review else { return }
            for answer in matches { changed.setMatch(answer.match, for: answer.id, matchingMetadata: answer.metadata) }
            matches = []
            review = changed
        }
        var ids = review?.entriesNeedingMatch ?? []
        var entries = entriesById(ids)
        // The library is read once for each batch of entries, not once for each entry.
        var start = 0
        while start < ids.count {
            let chunk = ids[start..<min(start + batch, ids.count)].compactMap { id in entries[id].map { (id, $0) } }
            start += batch
            // A comic is never a form of a book the library has, whatever it is called.
            let asked = chunk.filter { $0.1.kind != .comic }
            let found = (try? await worker.importMatches(for: asked.map(\.1.candidate.metadata)))
                ?? Array(repeating: nil, count: asked.count)
            var byId: [UUID: ImportMatch] = [:]
            for (entry, match) in zip(asked, found) { if let match { byId[entry.0] = match } }
            for (id, entry) in chunk {
                // IH2: a possible match is offered too, and the review decides where the
                // switch stands. Ignored by the review if the entry's details have changed
                // again meanwhile.
                matches.append((id, byId[id], entry.candidate.metadata))
            }
            putMatches()
        }

        var folders: [(id: UUID, folder: String?, metadata: BookMetadata, kind: BookKind, refusal: String?)] = []
        func putFolders() {
            guard !folders.isEmpty, var changed = review else { return }
            for answer in folders {
                // Ignored by the review if the entry's details or files have changed again meanwhile.
                changed.setDestination(
                    answer.folder, for: answer.id, matchingMetadata: answer.metadata, kind: answer.kind,
                    refusal: answer.refusal)
            }
            folders = []
            review = changed
        }
        ids = review?.entriesNeedingDestination ?? []
        entries = entriesById(ids)
        // The library's folders are read once for each batch of entries, not once for each entry.
        start = 0
        while start < ids.count {
            let chunk = ids[start..<min(start + batch, ids.count)].compactMap { id in entries[id].map { (id, $0) } }
            start += batch
            // FP41: a folder that is another book's is not named: the import would refuse it.
            let planned = await worker.plannedNewFilings(for: chunk.map { ($0.1.candidate.metadata, $0.1.kind) })
            for ((id, entry), answer) in zip(chunk, planned) {
                folders.append((id, answer.folder, entry.candidate.metadata, entry.kind, answer.refusal))
            }
            putFolders()
        }

        var matchFolders: [(id: UUID, folder: String?, book: Book, refusal: String?)] = []
        func putMatchFolders() {
            guard !matchFolders.isEmpty, var changed = review else { return }
            for answer in matchFolders {
                // Ignored by the review if the entry has another match by now.
                changed.setMatchDestination(answer.folder, for: answer.id, matchedBook: answer.book, refusal: answer.refusal)
            }
            matchFolders = []
            review = changed
        }
        ids = review?.entriesNeedingMatchDestination ?? []
        entries = entriesById(ids)
        start = 0
        while start < ids.count {
            let chunk = ids[start..<min(start + batch, ids.count)].compactMap { id -> (UUID, Book, [CandidateFile])? in
                guard let entry = entries[id], let match = entry.existingMatch else { return nil }
                return (id, match, entry.candidate.files)
            }
            start += batch
            // What the book lacks (an author, a series) it takes from these files.
            // FL14: a folder that is another book's is not named: the import would refuse it.
            let planned = await worker.plannedFirstFilings(for: chunk.map { ($0.1, $0.2) })
            for ((id, match, _), answer) in zip(chunk, planned) {
                matchFolders.append((id, answer.folder, match, answer.refusal))
            }
            putMatchFolders()
        }
    }

    /// A21: imports the review's included books. Does nothing unless `review.canImport`.
    public func confirmImport() async {
        guard busyLabel == nil, worker != nil, let review, review.canImport else { return }
        let items = review.items()
        let titles = review.entries.filter(\.included).map(\.candidate.metadata.title)
        let options = review.options
        let wasOfUntracked = reviewIsOfUntracked
        self.review = nil
        reviewIsOfUntracked = false
        // Remembered when it is the user's choice, not merely what the review began
        // with; a review that could only move says nothing about that choice. Nor does
        // one from the Inbox (WF19): its tick began as its watch folder's setting.
        if review.offersCopy, !review.isFromInbox, review.copyInsteadOfMove != reviewBeganCopying {
            copyOnImport = review.copyInsteadOfMove
        }

        guard let worker = await begin(ImportText.label(items.count)) else { return }
        // The label counts the books as they are done with. A count that arrives after
        // the import is over, or belongs to an earlier one, is not shown.
        importRun += 1
        let run = importRun
        isImporting = true
        importShow = ImportShow(items: items, entries: review.entries)
        defer { importShow = nil }
        // Many books at once: the catalogue is kept as it is first.
        if items.count >= Self.largeImport { await backUpBefore("before import", with: worker, always: false) }
        var imported = Set<Int64>()
        var summary: ResultSummary?
        do {
            let outcome = try await worker.importItems(
                items, options: options,
                progress: { [weak self] done, total in
                    Task { @MainActor [weak self] in
                        guard let self, self.isImporting, self.importRun == run, self.busyLabel != nil else { return }
                        self.busyLabel = ImportText.progress(done, of: total)
                        self.importShow?.advance(to: done)
                    }
                })
            isImporting = false
            for case .imported(let id, _) in outcome.outcomes { imported.insert(id) }
            for case .needsAttention(let id) in outcome.outcomes { imported.insert(id) }
            summary = UserMessage.summary(of: outcome, titles: titles)
            if let calibre = review.calibre {
                try await applyCalibreExtras(calibre, to: items, outcomes: outcome.outcomes, with: worker)
            }
            if wasOfUntracked {
                // A22: the files that are now a book's are no longer on offer.
                var taken = Set<String>()
                for (item, result) in zip(items, outcome.outcomes) {
                    if case .failed = result { continue }
                    taken.formUnion(item.candidate.files.map(\.url.standardizedFileURL.path))
                }
                forgetUntracked { taken.contains($0.standardizedFileURL.path) }
            }
            if review.isFromInbox {
                // WF20: not the files of a book that failed: it is still waiting.
                var taken: [URL] = []
                for (item, result) in zip(items, outcome.outcomes) {
                    if case .failed = result { continue }
                    taken += item.candidate.files.map(\.url)
                }
                await recordInboxImport(of: taken, with: worker)
            }
        } catch {
            show(error)
        }
        isImporting = false
        await reloadAll()
        // The imported books that are shown become the selection, unless that would
        // take the inspector away from unsaved edits.
        imported.formIntersection(rows.map(\.id))
        if !imported.isEmpty, !hasUnsavedChanges {
            applySelection(imported, anchor: nil)
            await latestInspectorRefresh?.value
        }
        if let summary, !summary.isClean { result = summary }
        busyLabel = nil
        if !imported.isEmpty { landed = LandedBooks(count: landed.count + 1, ids: imported) }
    }

    public func cancelImport() {
        review = nil
        reviewIsOfUntracked = false
    }

    /// A22: begins an import of the files the launch check found in the library folder
    /// that no book uses. They stay on the check until that import is confirmed.
    public func importUntracked() async {
        guard busyLabel == nil, worker != nil, review == nil,
              let check = libraryCheck, !check.untrackedFiles.isEmpty
        else { return }
        await beginImport(check.untrackedFiles, untracked: true)
    }

    /// Takes files off the launch check's list of those no book uses, and closes the
    /// check when nothing is left to tell.
    private func forgetUntracked(where isTaken: (URL) -> Bool) {
        guard var check = libraryCheck else { return }
        check.untrackedFiles.removeAll(where: isTaken)
        let nothingLeft = check.untrackedFiles.isEmpty && check.booksWithMissingFiles.isEmpty
            && check.strandedFiles.isEmpty && check.mendCopies.isEmpty && check.mendCopiesNotNeeded.isEmpty && check.strandedFolders.isEmpty
            && check.reencodeOriginals.isEmpty
        libraryCheck = nothingLeft ? nil : check
    }
}

/// What the window says while an import runs.
public enum ImportText {
    /// Before the first book is done with.
    public static func label(_ count: Int) -> String {
        count == 1 ? "Importing 1 book…" : "Importing \(count) books…"
    }

    /// As the books are done with. One book has nothing to count.
    public static func progress(_ done: Int, of total: Int) -> String {
        total <= 1 ? label(total) : "Importing \(min(done, total)) of \(total) books…"
    }
}
