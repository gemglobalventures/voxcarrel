import DemoContent
import Foundation

/// Every sentence Open Demo Library shows.
public enum DemoLibraryText {
    /// The command, in the Help menu.
    public static let commandTitle = "Open Demo Library"
    /// The same on the welcome screen, where there is no library yet.
    public static let welcomeTitle = "Try a Demo Library"
    public static let busy = "Making the demo library…"
    public static let fetching = "Fetching the sample books…"
    /// Said before the library's totals in the status bar while the demo is shown.
    public static let mark = "Demo library"
    static let finishFirst = "Finish what is open in the VoxCarrel window first, then open the demo library again."
    static let whatItIs =
        "This is a demo library of made-up books, kept in a temporary folder. Try anything: nothing here touches "
        + "your own books. Your own library opens again when you press Back to My Library above the books, or "
        + "the next time you start VoxCarrel."
    /// The same for someone who has not chosen a library yet: there is none to go back to.
    static let whatItIsAtFirst =
        "This is a demo library of made-up books, kept in a temporary folder. Try anything: nothing here touches "
        + "your own books. When you are ready for a library of your own, press Start My Own Library above the "
        + "books, or choose its folder in Settings ▸ General."

    /// The two above, when the books are the real ones that were fetched.
    static let whatItIsWithRealBooks = whatItIs.replacingOccurrences(of: madeUp, with: real)
    static let whatItIsAtFirstWithRealBooks = whatItIsAtFirst.replacingOccurrences(of: madeUp, with: real)
    private static let madeUp = "a demo library of made-up books"
    private static let real = "a demo library of real books, all in the public domain, in Standard Ebooks' editions"

    /// Said above the books for as long as the demo is shown, with the way out beside it.
    public static let banner = "Demo library: your own books are untouched."
    public static let backToMine = "Back to My Library"
    public static let startMine = "Start My Own Library…"
    public static let startMineHelp = "Choose a new, empty folder for your own library, then import your books into it"

    static func failed(_ reason: String) -> String {
        "The demo library could not be made. \(reason)"
    }
}

extension AppModel {
    /// True while the library shown is the demo.
    public var isShowingDemoLibrary: Bool { location.isShownForNow }

    /// What is said above the books while the demo is shown, and the way out of it: back
    /// to the library that is remembered, or, where there is none yet, to choosing one.
    public struct DemoBanner: Equatable, Sendable {
        public var message: String
        public var actionTitle: String
        /// True when there is a library to go back to; false when one has still to be chosen.
        public var goesBack: Bool
    }

    public var demoBanner: DemoBanner? {
        guard isShowingDemoLibrary else { return nil }
        let back = location.hasRemembered
        return DemoBanner(
            message: DemoLibraryText.banner, actionTitle: back ? DemoLibraryText.backToMine : DemoLibraryText.startMine,
            goesBack: back)
    }

    /// Leaves the demo for the library that is remembered. As choosing that library: it
    /// is not done, and why is said, while something is running or waiting for an answer.
    public func leaveDemoLibrary() async {
        guard isShowingDemoLibrary, let own = location.remembered else { return }
        await chooseLibrary(own)
    }

    /// Whether Open Demo Library is offered: not while the demo is already shown.
    public var canOpenDemoLibrary: Bool { !isShowingDemoLibrary && busyLabel == nil }

    /// Makes a library of sample books in a temporary folder and shows it, in one
    /// step. The library that is remembered is not changed: it opens again at the next
    /// launch, or when it is chosen in Settings. The books are real ones in the public
    /// domain, fetched as one pack; when the pack cannot be had, or is not what it should
    /// be, the books are made-up ones and nothing more is asked of the network. No
    /// account is involved.
    public func openDemoLibrary() async {
        guard canOpenDemoLibrary else { return }
        guard storedPrompt == nil, layoutPreview == nil, mergeSession == nil, sendSession == nil, !hasUnsavedChanges
        else {
            alert = DemoLibraryText.finishFirst
            return
        }
        // A new folder each time, so that nothing is ever cleared away to make room.
        let place = demoRoot.appendingPathComponent("VoxCarrel Demo \(UUID().uuidString.prefix(8))", isDirectory: true)
        let folder = place.appendingPathComponent("Demo Library", isDirectory: true)
        let make = demoMaker
        busyLabel = DemoLibraryText.fetching
        let pack = await samplePack()
        busyLabel = DemoLibraryText.busy
        let made: Result<Bool, DemoFailure> = await Task.detached {
            let fm = FileManager.default
            defer { if let pack { try? fm.removeItem(at: pack) } }
            do {
                try fm.createDirectory(at: place, withIntermediateDirectories: true)
                if let pack {
                    do {
                        try SampleBooks.makeLibrary(fromPack: pack, at: folder)
                        return .success(true)
                    } catch {
                        // What a pack that fell short left behind makes way for the made-up books.
                        try? fm.removeItem(at: folder)
                    }
                }
                try make(folder)
                return .success(false)
            } catch {
                return .failure(DemoFailure(reason: "\(error)"))
            }
        }.value
        busyLabel = nil
        let real: Bool
        switch made {
        case .success(let withRealBooks): real = withRealBooks
        case .failure(let failure):
            alert = DemoLibraryText.failed(failure.reason)
            return
        }
        await showForNow(folder)
        if openFailure == nil {
            alert =
                switch (real, location.hasRemembered) {
                case (false, true): DemoLibraryText.whatItIs
                case (false, false): DemoLibraryText.whatItIsAtFirst
                case (true, true): DemoLibraryText.whatItIsWithRealBooks
                case (true, false): DemoLibraryText.whatItIsAtFirstWithRealBooks
                }
        }
    }
}

private struct DemoFailure: Error { let reason: String }

/// Fetching the pack of real books the demo library is made of.
enum SamplePackFetch {
    /// The pack as a file in the temporary folder, or nil: when there is no answer in
    /// time, when the answer is not the pack, or when its sum is not the one expected.
    static func fetch(
        from url: URL = SampleBooks.packURL, sum: String = SampleBooks.packSum,
        session: URLSession = SamplePackFetch.session
    ) async -> URL? {
        guard let (file, response) = try? await session.download(from: url) else { return nil }
        let fm = FileManager.default
        guard (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? url.isFileURL,
            (try? SampleBooks.sum(of: file)) == sum
        else {
            try? fm.removeItem(at: file)
            return nil
        }
        return file
    }

    /// Nothing kept, nothing sent but the request, and no long wait: the made-up books
    /// are there to fall back on.
    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 45
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
}
