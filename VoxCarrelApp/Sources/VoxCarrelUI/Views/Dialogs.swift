import SwiftUI
import VoxCarrelAppCore

/// V5: the sheets, alerts and questions the model asks the window to show.
///
/// One sheet at a time, in the model's order (`AppModel.windowSheet`): progress, the
/// import review, a result, the launch check, the preview of a change of folder layout,
/// the choice between Audible series, a
/// lookup (for the inspected book, or to add an Audible book), Send to Phone, Merge
/// Books, the three sheets about genres, the editor of a smart shelf, Link Audible Account, Import Audible
/// Library, and last a sheet an extension has put up. Send to Phone, Merge Books and Manage Genres
/// show what they are doing themselves: progress does not take their place. Which is up is
/// `SheetPresentation`'s to say: a sheet of another kind is shown only when the one that
/// is up has closed, so each has a sheet window of its own, at its own size.
///
/// A lookup is last: it is begun only when none of the others is wanted, and if one
/// arrives while it is open (files opened from the Finder, say) that one is shown, and
/// the lookup comes back as it was when it has been dealt with. A lookup for an entry of
/// an import is not the window's sheet: it is shown over the import sheet (`ImportLookup`).
///
/// The progress sheet's words are the model's `progressSheetLabel`, which is nil while an
/// Audible book is being added: the add sheet shows that itself, and stays up meanwhile.
struct Dialogs: ViewModifier {
    @Environment(AppModel.self) private var model
    /// Set a moment after an operation starts, so a short one shows no sheet at all.
    @State private var progressDue = false
    @State private var sheets = SheetPresentation<WindowSheet>()

    /// The sheet the model wants shown now.
    private var wanted: WindowSheet? {
        model.windowSheet(progressDue: progressDue)
    }

    func body(content: Content) -> some View {
        content
            .task(id: model.progressSheetLabel != nil) {
                guard model.progressSheetLabel != nil else {
                    progressDue = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { progressDue = true }
            }
            .onChange(of: wanted, initial: true) {
                sheets.want(wanted, messageIsUp: model.alert != nil)
            }
            // The message has been read: a sheet that waited for it is shown.
            .onChange(of: model.alert != nil) {
                sheets.want(wanted, messageIsUp: model.alert != nil)
            }
            // A book added by hand, held elsewhere: open only while nothing else is.
            .sheet(isPresented: Binding(get: { model.isAddingHeldBook }, set: { if !$0 { model.cancelAddHeldBook() } })) {
                AddHeldBookSheet()
            }
            .sheet(isPresented: Binding(get: { model.heldListFile != nil }, set: { if !$0 { model.cancelListQuestion() } })) {
                HeldForm(
                    heading: HeldText.listQuestion, note: HeldText.listNote, confirm: HeldText.next,
                    cancel: { model.cancelListQuestion() }
                ) { copy in
                    Task { await model.answerListQuestion(copy) }
                }
            }
            // The model closes each sheet itself; nothing else can.
            .sheet(item: Binding(get: { sheets.presented }, set: { _ in })) {
                sheets.didDismiss(wanted: wanted)
            } content: { presented in
                // What the model has for this sheet now; what it last had, while the sheet closes.
                switch wanted?.id == presented.id ? wanted ?? presented : presented {
                case .progress(let label):
                    ProgressSheet(label: label)
                case .review(let review):
                    ImportReviewSheet(review: review)
                        .modifier(ImportLookup())
                case .result(let summary):
                    ResultSheet(summary: summary)
                        .modifier(Questions(isActive: true))
                case .check(let summary):
                    LibraryCheckSheet(summary: summary)
                        .modifier(Questions(isActive: true))
                case .layoutPreview(let preview):
                    LayoutPreviewSheet(model: model, preview: preview)
                        .modifier(Questions(isActive: true))
                case .seriesChoice(let choices):
                    SeriesPickerSheet(model: model, choices: choices)
                        .modifier(Questions(isActive: true))
                case .lookup(let lookup):
                    LookupSheet(shown: lookup)
                        .modifier(Questions(isActive: true))
                case .sendToPhone(let state):
                    SendToPhoneSheet(model: model, state: state)
                        .modifier(Questions(isActive: true))
                case .mergeBooks(let state):
                    MergeBooksSheet(model: model, state: state)
                        .modifier(Questions(isActive: true))
                case .manageGenres(let shown):
                    ManageGenresSheet(model: model, manager: shown.state)
                        .modifier(Questions(isActive: true))
                case .genreFiles(let shown):
                    GenreFilesSheet(update: shown.state)
                        .modifier(Questions(isActive: true))
                case .genreFill(let shown):
                    GenreFillSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .shelfEditor(let shown):
                    ShelfEditorSheet(editor: shown.state)
                        .modifier(Questions(isActive: true))
                case .audibleLink(let shown):
                    AudibleLinkSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .audiobookshelfImport(let shown):
                    AudiobookshelfImportSheet(session: shown.state)
                case .audibleImport(let shown):
                    AudibleImportSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .kindleImport(let shown):
                    KindleImportSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .highlights(let shown):
                    HighlightsSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .passport(let passport):
                    PassportSheet(passport: passport)
                case .palette(let shown):
                    PaletteSheet(session: shown.state)
                case .highlightsImport(let shown):
                    HighlightsImportSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .mendChapters(let shown):
                    MendChaptersSheet(model: model, sheet: shown)
                        .modifier(Questions(isActive: true))
                case .partsOrder(let shown):
                    PartsOrderSheet(model: model, sheet: shown)
                        .modifier(Questions(isActive: true))
                case .problemReport(let draft):
                    ProblemReportSheet(draft: draft)
                case .hardcoverSync(let shown):
                    HardcoverSyncSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .readingHistory(let shown):
                    ReadingHistorySheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .readwiseBooks(let shown):
                    ReadwiseBooksSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .libraryCard(let shown):
                    LibraryCardSheet(session: shown.state)
                        .modifier(Questions(isActive: true))
                case .extension(let shown):
                    // The view is the extension's own. The model keeps no sheet that
                    // has none, so there is one.
                    model.extensions.sheetView(for: shown.sheet)
                        .modifier(Questions(isActive: true))
                }
            }
            // While a sheet is up, or about to be, the sheet shows them. A sheet that waits
            // for a message to be read is not about to be.
            .modifier(Questions(isActive: sheets.isIdle && (wanted == nil || model.alert != nil)))
    }
}

/// V5: on the import sheet: the lookup for one of its entries, as a sheet of its own
/// over it, at its own size. The import sheet is as it was when the lookup closes.
///
/// The alert and the questions are shown by whichever of the two is in front: the
/// lookup while it is up, and the import sheet once the lookup has gone (which is when
/// it is told that a cover could not be downloaded).
private struct ImportLookup: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var sheets = SheetPresentation<Shown>()

    private struct Shown: Identifiable, Equatable {
        let lookup: LookupSession

        var id: String { "lookup" }
    }

    private var wanted: Shown? {
        model.importLookup.map(Shown.init)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: wanted, initial: true) {
                sheets.want(wanted)
            }
            // The model closes the lookup itself; nothing else can.
            .sheet(item: Binding(get: { sheets.presented }, set: { _ in })) {
                sheets.didDismiss(wanted: wanted)
            } content: { presented in
                LookupSheet(shown: presented.lookup)
                    .modifier(Questions(isActive: true))
            }
            .modifier(Questions(isActive: sheets.isIdle && wanted == nil))
    }
}

/// The alert, and the questions in `model.prompt`.
private struct Questions: ViewModifier {
    @Environment(AppModel.self) private var model
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .alert(
                model.alert ?? "",
                isPresented: Binding(
                    get: { isActive && model.alert != nil },
                    set: { shown in
                        if !shown { model.alert = nil }
                    })
            ) {
                Button("OK") { model.alert = nil }
                    .accessibilityIdentifier("alert.ok")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(unsavedChanges), titleVisibility: .visible
            ) {
                Button("Save") {
                    Task { await model.resolveUnsaved(.save) }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("prompt.unsaved.save")
                Button("Discard", role: .destructive) {
                    Task { await model.resolveUnsaved(.discard) }
                }
                .accessibilityIdentifier("prompt.unsaved.discard")
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .accessibilityIdentifier("prompt.unsaved.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(removeBooks), titleVisibility: .visible
            ) {
                // Plan 6, V6: books that have no files have nothing to send to the Trash:
                // the model then names one button only.
                if let title = model.prompt?.removeTrashTitle {
                    Button(title, role: .destructive) {
                        Task { await model.confirmRemove(moveFilesToTrash: true) }
                    }
                    .accessibilityIdentifier("prompt.remove.trash")
                }
                if let title = model.prompt?.removeOnlyTitle {
                    Button(title) {
                        Task { await model.confirmRemove(moveFilesToTrash: false) }
                    }
                    .accessibilityIdentifier("prompt.remove.libraryOnly")
                }
                // Return is Cancel: sending files to the Trash takes a deliberate click.
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("prompt.remove.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(folderWithFiles != nil),
                titleVisibility: .visible, presenting: folderWithFiles
            ) { folder in
                Button("Use This Folder") {
                    Task { await model.confirmChooseLibrary(folder) }
                }
                .accessibilityIdentifier("prompt.folder.use")
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .accessibilityIdentifier("prompt.folder.cancel")
            } message: { _ in
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(stopLayoutRecovery), titleVisibility: .visible
            ) {
                Button(model.prompt?.stopLayoutRecoveryTitle ?? "", role: .destructive) {
                    Task { await model.confirmStopLayoutRecovery() }
                }
                .accessibilityIdentifier("prompt.stopLayoutRecovery.stop")
                // Return is Cancel: giving up on the folders takes a deliberate click.
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("prompt.stopLayoutRecovery.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(deleteShelf), titleVisibility: .visible
            ) {
                Button(model.prompt?.deleteShelfTitle ?? "", role: .destructive) {
                    Task { await model.confirmDeleteShelf() }
                }
                .accessibilityIdentifier("prompt.deleteShelf.delete")
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .accessibilityIdentifier("prompt.deleteShelf.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(repairOutside), titleVisibility: .visible
            ) {
                Button(model.prompt?.repairOutsideTitle ?? "") {
                    Task { await model.confirmRepairOutside() }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("prompt.repairOutside.repair")
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .accessibilityIdentifier("prompt.repairOutside.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(reencode), titleVisibility: .visible
            ) {
                Button(model.prompt?.reencodeTitle ?? "") {
                    Task { await model.confirmReencode() }
                }
                .accessibilityIdentifier("prompt.reencode.reencode")
                Button(MendText.reencodeCancel, role: .cancel) {
                    model.prompt = nil
                }
                .accessibilityIdentifier("prompt.reencode.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.prompt?.title ?? "", isPresented: isAsking(unlinkAudible), titleVisibility: .visible
            ) {
                Button(model.prompt?.unlinkAudibleTitle ?? "", role: .destructive) {
                    Task { await model.confirmUnlinkAudible() }
                }
                .accessibilityIdentifier("prompt.unlinkAudible.unlink")
                Button("Cancel", role: .cancel) {
                    model.prompt = nil
                }
                .accessibilityIdentifier("prompt.unlinkAudible.cancel")
            } message: {
                Text(model.prompt?.message ?? "")
            }
            .confirmationDialog(
                model.heldListOffer?.title ?? "", isPresented: isAsking(model.heldListOffer != nil), titleVisibility: .visible
            ) {
                Button(HeldText.confirmList) {
                    Task { await model.confirmHeldList() }
                }
                .accessibilityIdentifier("prompt.heldList.confirm")
                Button("Cancel", role: .cancel) {
                    model.cancelHeldList()
                }
                .accessibilityIdentifier("prompt.heldList.cancel")
            } message: {
                Text(model.heldListOffer?.message ?? "")
            }
    }

    private var unlinkAudible: Bool {
        model.prompt?.unlinkAudibleTitle != nil
    }

    private var deleteShelf: Bool {
        model.prompt?.deleteShelfTitle != nil
    }

    private var repairOutside: Bool {
        model.prompt?.repairOutsideTitle != nil
    }

    private var reencode: Bool {
        model.prompt?.reencodeTitle != nil
    }

    private var stopLayoutRecovery: Bool {
        // For a change of folder layout or a merge of books that was interrupted.
        model.prompt?.stopLayoutRecoveryTitle != nil
    }

    private var unsavedChanges: Bool {
        model.prompt == .unsavedChanges
    }

    private var removeBooks: Bool {
        if case .removeBooks = model.prompt { true } else { false }
    }

    private var folderWithFiles: URL? {
        if case .chooseFolderWithFiles(let folder, _, _) = model.prompt { folder } else { nil }
    }

    /// A question is closed by its buttons, each of which answers the model. The dialog
    /// closing is not itself an answer, so setting this does nothing.
    private func isAsking(_ asking: Bool) -> Binding<Bool> {
        Binding(get: { isActive && asking }, set: { _ in })
    }
}

/// V5: a spinner and what is being done. It goes when the work is done, not before.
/// Work that can be stopped (the model says which) has a Cancel button.
private struct ProgressSheet: View {
    @Environment(AppModel.self) private var model
    let label: String
    /// The import as it last was: the shelf stays until the sheet has gone.
    @State private var lastShow: ImportShow?

    var body: some View {
        Group {
            if let show = model.importShow ?? lastShow, show.total > 1 {
                ImportShowView(show: show, label: label)
                    .padding(20)
                    .frame(width: 500)
                    .interactiveDismissDisabled()
            } else {
                spinner
            }
        }
        .onChange(of: model.importShow, initial: true) { _, show in
            if let show { lastShow = show }
        }
    }

    private var spinner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .accessibilityIdentifier("progress.spinner")
            Text(label)
                .monospacedDigit()
                .accessibilityIdentifier("progress.label")
            Spacer(minLength: 0)
            if let title = model.progressCancelTitle {
                Button(title) {
                    model.cancelProgress()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("progress.cancel")
            }
        }
        .padding(20)
        .frame(width: 320)
        .interactiveDismissDisabled()
    }
}

/// The sheet for adding a book that has no files here and is held somewhere else.
private struct AddHeldBookSheet: View {
    @Environment(AppModel.self) private var model
    @State private var book = NewHeldBook()

    var body: some View {
        HeldForm(book: $book, cancel: { model.cancelAddHeldBook() }) { copy in
            Task { await model.addHeldBook(book, copy: copy) }
        }
    }
}
