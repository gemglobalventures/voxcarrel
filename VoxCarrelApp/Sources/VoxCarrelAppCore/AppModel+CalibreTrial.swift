import Foundation
import VoxCarrelCore

/// Every sentence the trial of a calibre library shows.
public enum CalibreTrialText {
    /// On the welcome screen, where there is no library yet.
    public static let welcomeTitle = "Try Your Calibre Library…"
    public static let welcomeHelp =
        "See your calibre library here, catalogued where it is. Nothing in it is moved, copied or changed."
    /// What the folder panel says.
    public static let panelMessage =
        "Choose your calibre library's folder. Its books are catalogued where they are: nothing in it is moved, "
        + "copied or changed."
    /// Said above the books for as long as the trial lasts.
    public static let banner = "Calibre trial: your calibre library is untouched."
    public static let keepTitle = "Keep This Library…"
    public static let keepHelp =
        "Choose a new, empty folder for this library. Its record of your books moves there; the books stay in your calibre "
        + "library's folder until you bring them in."
    public static let keepPanelMessage = "Choose or make a new, empty folder to keep this library in."
    public static let stopTitle = "Stop Trying"
    public static let stopHelp =
        "Ends the trial and puts what it made in the Trash. Your calibre library stays as it always was."
    static let busy = "Setting up the trial…"
    static let keeping = "Moving the library…"
    static let finishFirst = "Finish what is open in the VoxCarrel window first, then try again."
    static let needsEmptyFolder = "Choose a new, empty folder to keep this library in."
    static let kept =
        "This is your library now. Its books are still in your calibre library's folder, and nothing there has "
        + "been changed. To have copies of them here, select the books and choose Book ▸ Bring into the Library (Copy)."
    static func notKept(_ reason: String) -> String {
        "The library could not be moved there, and is as it was. \(reason)"
    }
    static func notBegun(_ reason: String) -> String {
        "The trial could not be set up. \(reason)"
    }
    static func notStopped(_ reason: String) -> String {
        "What the trial made could not be put in the Trash, so the trial goes on. \(reason)"
    }
}

// A calibre library tried from the welcome screen: a library of its own is made in
// the app's own folder, holding a catalogue and no books, and calibre's books are
// catalogued where they are. It is remembered like any library, so it is there at the
// next launch. It ends by being kept (moved to a folder that is chosen) or stopped.
extension AppModel {
    /// Where the trial's library folder is remembered for as long as the trial lasts.
    static let calibreTrialKey = "calibreTrialPath"

    /// True while the library that is remembered is the trial of a calibre library.
    public var isTryingCalibre: Bool {
        guard !location.isShownForNow, let trial = defaults.string(forKey: Self.calibreTrialKey), !trial.isEmpty
        else { return false }
        return location.remembered?.path == trial
    }

    /// What is said above the books during the trial; nil at any other time.
    public var calibreTrialBanner: String? {
        guard isTryingCalibre, case .available = status, openFailure == nil else { return nil }
        return CalibreTrialText.banner
    }

    /// Whether a calibre library can be tried now: only before a library has been chosen.
    public var canTryCalibre: Bool { busyLabel == nil && !location.hasRemembered }

    /// Whether the trial can be kept or stopped now.
    public var canEndCalibreTrial: Bool { isTryingCalibre && busyLabel == nil }

    /// Begins a trial of the calibre library in `folder`: makes a library for it in
    /// the app's own folder, opens that, and opens the import review on calibre's
    /// books, set to leave them where they are. A folder that is no calibre library is
    /// said in `alert`, and nothing is made.
    public func tryCalibreLibrary(_ folder: URL) async {
        guard canTryCalibre else { return }
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("metadata.db").path) else {
            alert = Self.notACalibreLibrary
            return
        }
        // A new folder each time, so that nothing is ever cleared away to make room.
        let library = calibreTrialRoot
            .appendingPathComponent("Calibre Trial \(UUID().uuidString.prefix(8))", isDirectory: true)
            .appendingPathComponent("Calibre Library Trial", isDirectory: true)
        busyLabel = CalibreTrialText.busy
        do {
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        } catch {
            busyLabel = nil
            alert = CalibreTrialText.notBegun(error.localizedDescription)
            return
        }
        busyLabel = nil
        defaults.set(library.path, forKey: Self.calibreTrialKey)
        await adopt(library)
        guard openFailure == nil, isLibraryOpen else { return }
        await beginCalibreImport(folder)
    }

    /// Ends the trial by keeping it: the trial's library is moved to `folder`, which
    /// must be empty, and is the library from then on. The books stay where they are.
    public func keepCalibreTrial(in folder: URL) async {
        guard canEndCalibreTrial, let trial = location.remembered else { return }
        guard trialCanEnd() else { return }
        guard case .empty = LibraryLocation.inspect(folder, places: places) else {
            alert = CalibreTrialText.needsEmptyFolder
            return
        }
        busyLabel = CalibreTrialText.keeping
        // Nothing may hold the catalogue while it is moved.
        worker = nil
        let moved: String? = await Task.detached {
            let fm = FileManager.default
            do {
                try fm.removeItem(at: folder)
                do {
                    try fm.moveItem(at: trial, to: folder)
                } catch {
                    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    throw error
                }
                // The folder made around the trial, empty now.
                try? fm.removeItem(at: trial.deletingLastPathComponent())
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        busyLabel = nil
        if let moved {
            await openLibrary()
            alert = CalibreTrialText.notKept(moved)
            return
        }
        defaults.removeObject(forKey: Self.calibreTrialKey)
        await adopt(folder)
        if openFailure == nil, alert == nil { alert = CalibreTrialText.kept }
    }

    /// Ends the trial by stopping it: its catalogue goes to the Trash, no library is
    /// remembered, and the welcome screen is shown. Nothing of calibre's was ever touched.
    public func stopCalibreTrial() async {
        guard canEndCalibreTrial, let trial = location.remembered else { return }
        guard trialCanEnd() else { return }
        worker = nil
        let trash = trashItem ?? { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        do {
            try trash(trial)
            try? FileManager.default.removeItem(at: trial.deletingLastPathComponent())
        } catch {
            await openLibrary()
            alert = CalibreTrialText.notStopped(error.localizedDescription)
            return
        }
        defaults.removeObject(forKey: Self.calibreTrialKey)
        location.url = nil
        await openLibrary()
    }

    /// Whether nothing is open that the end of the trial would take away; says so if not.
    private func trialCanEnd() -> Bool {
        guard storedPrompt == nil, layoutPreview == nil, mergeSession == nil, sendSession == nil, review == nil,
            !hasUnsavedChanges
        else {
            alert = CalibreTrialText.finishFirst
            return false
        }
        return true
    }
}
