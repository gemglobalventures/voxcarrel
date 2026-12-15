import AppKit
import UniformTypeIdentifiers
import VoxCarrelAppCore
import VoxCarrelCore

/// The open panels, and handing what was chosen in them to the model.
@MainActor
enum Panels {
    /// Asks for a folder (a new one can be made in the panel) and makes it the library.
    static func chooseLibrary(for model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.chooseLibrary")
        panel.title = "Choose Library Folder"
        panel.message = "Choose the folder to keep your books in, or make a new one."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.chooseLibrary(folder) }
    }

    /// Asks for one folder and has the library watch it. A folder that cannot be watched
    /// is refused by the model, which says why.
    static func addWatchFolder(for model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.addWatchFolder")
        panel.title = "Add Watch Folder"
        panel.message = "Choose a folder to watch for books that arrive."
        panel.prompt = "Watch"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.addWatchFolder(folder) }
    }

    /// Asks for files and folders and begins importing them.
    static func importFiles(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.import")
        panel.title = "Import"
        panel.message = "Choose audiobooks, ebooks, or folders of them."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await model.beginImport(urls) }
    }

    /// Asks for a calibre library's folder and begins importing its books. The panel
    /// opens at the folder calibre makes for a library unless told otherwise, when
    /// there is one.
    static func importCalibreLibrary(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.importCalibre")
        panel.title = "Import Calibre Library"
        panel.message = "Choose your calibre library's folder. Its books are copied; the calibre library is left as it is."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        let usual = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Calibre Library", isDirectory: true)
        if FileManager.default.fileExists(atPath: usual.path) { panel.directoryURL = usual }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.beginCalibreImport(folder) }
    }

    /// Asks for a calibre library's folder and begins a trial of it, with nothing in it
    /// moved, copied or changed. The panel opens at the folder calibre makes unless
    /// told otherwise, when there is one.
    static func tryCalibreLibrary(for model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.tryCalibre")
        panel.title = "Try Your Calibre Library"
        panel.message = CalibreTrialText.panelMessage
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        let usual = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Calibre Library", isDirectory: true)
        if FileManager.default.fileExists(atPath: usual.path) { panel.directoryURL = usual }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.tryCalibreLibrary(folder) }
    }

    /// Asks for a new, empty folder and keeps the trial of a calibre library there.
    static func keepCalibreTrial(for model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.keepCalibreTrial")
        panel.title = "Keep This Library"
        panel.message = CalibreTrialText.keepPanelMessage
        panel.prompt = "Keep Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.keepCalibreTrial(in: folder) }
    }

    /// Asks where to save a book's highlights as a Markdown note, saves it, and shows
    /// it in the Finder.
    static func exportHighlights(of session: HighlightsSession) {
        let panel = NSSavePanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.exportHighlights")
        panel.title = "Export Highlights"
        panel.message = "Saves the highlights shown as one Markdown note, for a notes app or anywhere else."
        panel.nameFieldStringValue = session.exportFileName
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != "md" { url.appendPathExtension("md") }
        if session.export(to: url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Asks for a Kindle's clippings file or a Kobo's database, or the device itself,
    /// and opens Import Highlights on what it holds.
    static func importHighlightsFile(into model: AppModel) {
        // A Kindle on USB that shows no disk (a Kindle Scribe, or one from 2024 on) is read
        // straight off it; the review names it. Without one, a file or device is asked for.
        let kindles = model.connectedUSBKindles()
        if kindles.count == 1 {
            Task { await model.beginHighlightsImport(fromUSBKindle: kindles[0]) }
            return
        }
        if kindles.count > 1 {
            switch whichKindle(of: kindles) {
            case .kindle(let kindle): Task { await model.beginHighlightsImport(fromUSBKindle: kindle) }
            case .file: importHighlightsFromPanel(into: model)
            case .cancel: break
            }
            return
        }
        importHighlightsFromPanel(into: model)
    }

    private enum KindleChoice { case kindle(USBKindle), file, cancel }

    /// With more than one Kindle on USB, asks which to read, or for a file instead.
    private static func whichKindle(of kindles: [USBKindle]) -> KindleChoice {
        let alert = NSAlert()
        alert.messageText = "Which Kindle?"
        alert.informativeText = "\(kindles.count) Kindles are connected by USB. Choose the one to read highlights from. It is only read."
        let list = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        list.addItems(withTitles: kindles.map(\.name))
        list.setAccessibilityIdentifier("alert.whichKindle.list")
        alert.accessoryView = list
        alert.addButton(withTitle: "Read")
        alert.addButton(withTitle: "Choose a File…")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .kindle(kindles[max(0, list.indexOfSelectedItem)])
        case .alertSecondButtonReturn: return .file
        default: return .cancel
        }
    }

    /// Asks for a Kindle's clippings file, a Kobo's database or Gleeman's marks, or a device
    /// that shows as a disk.
    private static func importHighlightsFromPanel(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.importHighlightsFile")
        panel.title = "Import Highlights from a Kindle, Kobo or Gleeman"
        // A Kindle Scribe or a Kindle from 2024 on shows no disk (it speaks MTP only): it is
        // read without this panel when it is plugged in and unlocked.
        panel.message = "Choose the device itself, a Kindle's My Clippings.txt, a Kobo's KoboReader.sqlite, or a file of marks sent from Gleeman. It is only read.\n"
            + "A Kindle Scribe or a Kindle from 2024 on does not show up here: plug it in and unlock it, then choose this command again, and it is read straight off the Kindle."
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        // A Kobo keeps its database in a hidden folder.
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.beginHighlightsImport(fromFile: url) }
    }

    /// Asks for the file Libro.fm saves of a library, and offers to bring in what it lists.
    static func bringInHeldList(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.heldList")
        panel.title = "Books from a Libro.fm File"
        panel.message = "Choose the file saved from your Library page on Libro.fm. It is only read."
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.beginHeldList(fromFile: url) }
    }

    /// Asks for the file Goodreads or StoryGraph exports, and shows what bringing it in would change.
    static func bringInReadingHistory(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.readingHistory")
        panel.title = "Reading History"
        panel.message = ReadingHistoryText.panelMessage
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.beginReadingHistory(fromFile: url) }
    }

    /// Asks for a list of books saved as comma-separated text, from anywhere, and then
    /// where its books are held.
    static func bringInListFile(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.listFile")
        panel.title = "Books from a List File"
        panel.message = HeldText.listPanelMessage
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.askWhereListIsHeld(url)
    }

    /// Asks where to save a diagnostics report, and whether it may name books, then
    /// saves it and shows it in the Finder. Nothing is sent anywhere.
    static func exportDiagnostics(for model: AppModel) {
        let panel = NSSavePanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.exportDiagnostics")
        panel.title = "Export Diagnostics"
        panel.message = "Saves a zip of text files about the app and the library, for you to look over and send yourself. Nothing is sent by VoxCarrel."
        panel.prompt = "Export"
        panel.nameFieldStringValue = DiagnosticsText.fileName(on: Date())
        // A zip and nothing else: the name keeps its ".zip", shown and written.
        panel.allowedContentTypes = [.zip]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        let titles = NSButton(
            checkboxWithTitle: "Include the titles and file names of books that need attention", target: nil, action: nil)
        titles.state = .off
        titles.setAccessibilityIdentifier("panel.exportDiagnostics.titles")
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 36))
        titles.frame = NSRect(x: 16, y: 8, width: 440, height: 20)
        holder.addSubview(titles)
        panel.accessoryView = holder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let includingTitles = titles.state == .on
        Task {
            if await model.exportDiagnostics(to: url, includingTitles: includingTitles) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    /// I5: asks for an image and makes it the inspected book's cover, not yet saved.
    static func chooseCover(for model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.chooseCover")
        panel.title = "Choose Cover Image"
        panel.message = "Choose a JPEG or PNG image to use as the cover."
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.jpeg, .png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.setCover(from: url) }
    }

    /// I6: asks for the file to use in place of one that is missing; only a file of the
    /// same type can be chosen.
    static func locate(_ file: FileRow, for model: AppModel) {
        let panel = NSOpenPanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.locate")
        panel.title = "Locate File"
        panel.message = "Choose the file to use in place of \"\(file.name)\". It will be moved into the library."
        panel.prompt = "Use This File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: file.url.pathExtension)].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.locate(fileId: file.id, at: url) }
    }
}
