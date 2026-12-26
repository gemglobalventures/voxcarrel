import Foundation
import Observation
import VoxCarrelCore

/// Everything Import from Audiobookshelf says.
public enum AudiobookshelfImportText {
    public static let menuTitle = "Import from Audiobookshelf…"
    public static let title = "Import from Audiobookshelf"
    public static let addressPrompt = "Server address, such as books.example.com or 192.168.1.20:13378"
    public static let usernamePrompt = "Username"
    public static let passwordPrompt = "Password"
    public static let keyPrompt = "API key"
    public static let usesKeyTitle = "Sign in with an API key"
    public static let connectTitle = "Connect"
    public static let importTitle = "Import"
    public static let stopTitle = "Stop"
    public static let connecting = "Reading the server…"
    public static let filesTitle = "Bring the books' files in"
    public static let signInNote =
        "Your password is sent to your server once, to sign in, and is not kept. Nothing on the server is changed."
    public static let filesNote =
        "Turned off, no file is fetched: only what you have heard and marked there is brought to the books you already have here."

    static func books(_ count: Int) -> String {
        count == 1 ? "1 book" : "\(count) books"
    }

    static func problem(_ error: Error) -> String {
        switch error as? AudiobookshelfError {
        case .notReachable: "There was no answer at that address. Check it, and that the server is running."
        case .notAudiobookshelf: "Something answered at that address, but it is not an Audiobookshelf server."
        case .notSetUp: "That Audiobookshelf server has not been set up yet: it has no account to sign in to."
        case .wrongSignIn: "The server did not accept that sign-in."
        case .notAllowed: "That account is not allowed to do this on the server."
        case .unreadable, nil: "The server answered with something VoxCarrel could not read."
        }
    }

    static let noAddress = "That is not an address VoxCarrel can ask."
    static let noBooks = "The server has no book library this account can see."
    static let cannotDownload =
        "This account may not download files from the server, so only what you have heard and marked there can be brought in."

    /// "42 books on the server (3.2 GB). 30 are already in your library."
    static func summary(total: Int, had: Int, bytes: Int64, version: String) -> String {
        var text = "\(books(total)) on the server"
        if bytes > 0 { text += " (\(size(bytes)))" }
        text += "."
        if had > 0 { text += " \(had) \(had == 1 ? "is" : "are") already in your library." }
        return text
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "Book 3 of 12: Dune"
    static func progress(_ index: Int, of count: Int, title: String) -> String {
        "Book \(index) of \(count): \(title)"
    }

    /// What the import did, as the lines of its last page.
    static func outcome(imported: Int, updated: Int, bookmarks: Int, failed: [String], stopped: Bool) -> [String] {
        var lines: [String] = []
        if imported > 0 { lines.append("Brought in \(books(imported)).") }
        if updated > 0 { lines.append("Set the reading status of \(books(updated)) from the server.") }
        if bookmarks > 0 {
            lines.append("Added \(bookmarks) \(bookmarks == 1 ? "highlight" : "highlights") from your bookmarks and where you had got to.")
        }
        if lines.isEmpty, failed.isEmpty { lines.append("Everything on the server is here already. Where you had got to is up to date.") }
        if !failed.isEmpty { lines.append("\(books(failed.count)) could not be brought in: \(failed.prefix(5).joined(separator: "; ")).") }
        if stopped { lines.append("Stopped before the end. Run it again to go on: what is here already is skipped.") }
        return lines
    }
}

/// One book of the server as the review lists it.
public struct AudiobookshelfImportRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    /// The library has this book already: its files are not fetched.
    public var isHad: Bool
}

/// The state of Import from Audiobookshelf. It decides everything the sheet shows.
///
/// The owner signs in, the server's books are read and compared with the library, and
/// nothing here changes until Import. Nothing on the server changes at all. The
/// password is used once and dropped; no token or key is kept after the sheet closes.
@MainActor @Observable
public final class AudiobookshelfImportSession {
    public enum Phase: Equatable, Sendable {
        case signIn, reading, review, importing, done
    }

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private let worker: LibraryWorker
    @ObservationIgnored private var server: AudiobookshelfServer?
    @ObservationIgnored private var listed: [AudiobookshelfListed] = []
    @ObservationIgnored private var matches: [String: Int64] = [:]
    @ObservationIgnored private var listener = AudiobookshelfListener(progress: [:], bookmarks: [:], canDownload: true)
    /// The reading or the import that is running, or the last that ran. Tests wait for it.
    @ObservationIgnored var running: Task<Void, Never>?

    init(model: AppModel, worker: LibraryWorker) {
        self.model = model
        self.worker = worker
    }

    public private(set) var phase = Phase.signIn

    // MARK: Signing in

    public var addressText = ""
    public var username = ""
    public var password = ""
    public var apiKey = ""
    /// True to sign in with an API key and not a name and password.
    public var usesKey = false
    /// What went wrong, as a sentence; nil when nothing has.
    public private(set) var problem: String?

    public var canConnect: Bool {
        guard phase == .signIn, addressText.trimmedOrNil != nil else { return false }
        return usesKey ? apiKey.trimmedOrNil != nil : username.trimmedOrNil != nil
    }

    /// Asks the server what it is, signs in, and reads its books and what the listener
    /// has done. Then the review is shown.
    public func connect() {
        guard canConnect else { return }
        guard let address = AudiobookshelfReader.address(from: addressText) else {
            problem = AudiobookshelfImportText.noAddress
            return
        }
        let (name, secret, key) = (username.trimmed, password, usesKey ? apiKey.trimmed : nil)
        // The password is this call's alone from here on.
        password = ""
        problem = nil
        phase = .reading
        let transport = model.audibleTransport
        let worker = worker
        running = Task { [weak self] in
            do {
                _ = try await AudiobookshelfReader.status(at: address, transport: transport)
                let server: AudiobookshelfServer
                if let key {
                    server = AudiobookshelfServer(address: address, token: key)
                } else {
                    server = try await AudiobookshelfReader.signIn(at: address, username: name, password: secret, transport: transport)
                }
                let listener = try await AudiobookshelfReader.listener(of: server, transport: transport)
                let libraries = try await AudiobookshelfReader.libraries(of: server, transport: transport).filter(\.isBooks)
                var listed: [AudiobookshelfListed] = []
                for library in libraries {
                    listed += try await AudiobookshelfReader.listed(in: library.id, of: server, transport: transport)
                }
                let matches = try await worker.audiobookshelfMatches(listed)
                guard let self, !Task.isCancelled, self.phase == .reading else { return }
                guard !libraries.isEmpty else {
                    self.fail(AudiobookshelfImportText.noBooks)
                    return
                }
                (self.server, self.listener, self.listed, self.matches) = (server, listener, listed, matches)
                self.fetchesFiles = listener.canDownload
                self.phase = .review
            } catch {
                guard let self, !Task.isCancelled, self.phase == .reading else { return }
                self.fail(AudiobookshelfImportText.problem(error))
            }
        }
    }

    private func fail(_ problem: String) {
        self.problem = problem
        phase = .signIn
    }

    // MARK: The review

    /// True to fetch the files of the books the library does not have. False brings
    /// only what was heard and marked, to the books it has.
    public var fetchesFiles = true

    public var canFetchFiles: Bool { listener.canDownload }

    public var rows: [AudiobookshelfImportRow] {
        listed.map { book in
            var parts: [String] = []
            if !book.author.isEmpty { parts.append(book.author) }
            if matches[book.id] != nil {
                parts.append("already in your library")
            } else if book.size > 0 {
                parts.append(AudiobookshelfImportText.size(book.size))
            }
            return AudiobookshelfImportRow(
                id: book.id, title: book.title.trimmedOrNil ?? "Untitled book", detail: parts.joined(separator: " · "),
                isHad: matches[book.id] != nil)
        }
    }

    public var summary: String {
        AudiobookshelfImportText.summary(
            total: listed.count, had: matches.count, bytes: listed.filter { matches[$0.id] == nil }.reduce(0) { $0 + $1.size },
            version: "")
    }

    /// Said when the account may not download.
    public var downloadNote: String? {
        listener.canDownload ? nil : AudiobookshelfImportText.cannotDownload
    }

    /// The books the import would do something with: every one the library lacks, when
    /// files are fetched; and every one it has that the listener began, finished or marked.
    private var wanted: [AudiobookshelfListed] {
        listed.filter { book in
            if matches[book.id] == nil { return fetchesFiles }
            return listener.progress[book.id] != nil || listener.bookmarks[book.id] != nil
        }
    }

    public var canImport: Bool {
        phase == .review && !wanted.isEmpty && model.busyLabel == nil
    }

    // MARK: Importing

    /// "Book 3 of 12: Dune" while the import runs.
    public private(set) var progressText = ""
    /// What the import did, a line for each thing.
    public private(set) var outcome: [String] = []

    /// Brings the books in, one at a time: a book's files are fetched to a folder of
    /// their own, moved into the library with the server's details, and what was heard
    /// and marked is kept. A book that fails is named at the end and the rest go on.
    public func start() {
        guard canImport, let server else { return }
        let books = wanted
        let (matches, listener, fetchesFiles) = (matches, listener, fetchesFiles)
        let (worker, transport, download) = (worker, model.audibleTransport, model.audiobookshelfDownload)
        phase = .importing
        progressText = ""
        running = Task { [weak self] in
            var (imported, updated, bookmarks) = (0, 0, 0)
            var failed: [String] = []
            for (index, listed) in books.enumerated() {
                if Task.isCancelled { break }
                self?.progressText = AudiobookshelfImportText.progress(index + 1, of: books.count, title: listed.title)
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("VoxCarrel-Audiobookshelf-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                do {
                    let book = try await AudiobookshelfReader.book(listed.id, of: server, transport: transport)
                    let existing = matches[listed.id]
                    var files: [URL] = []
                    var cover: Data?
                    if existing == nil, fetchesFiles {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        for (number, file) in book.files.enumerated() {
                            try Task.checkCancellation()
                            let destination = try Self.place(for: file, number: number, in: folder)
                            let status = try await download(AudiobookshelfReader.fileRequest(file, ofBook: book.id, on: server), destination)
                            guard status == 200 else { throw status == 403 ? AudiobookshelfError.notAllowed : AudiobookshelfError.unreadable }
                            files.append(destination)
                        }
                        guard !files.isEmpty else { throw AudiobookshelfError.unreadable }
                        if book.hasCover { cover = await AudiobookshelfReader.cover(ofBook: book.id, on: server, transport: transport) }
                    }
                    try Task.checkCancellation()
                    let outcome = try await worker.bringInAudiobookshelf(
                        book, files: files, cover: cover, existing: existing, progress: listener.progress[listed.id],
                        bookmarks: listener.bookmarks[listed.id] ?? [])
                    if let problem = outcome.problem { failed.append("\(listed.title) (\(problem))") }
                    if outcome.imported { imported += 1 }
                    if outcome.statusChanged { updated += 1 }
                    bookmarks += outcome.bookmarks
                } catch is CancellationError {
                    break
                } catch {
                    failed.append(listed.title)
                }
            }
            guard let self else { return }
            let stopped = Task.isCancelled
            self.outcome = AudiobookshelfImportText.outcome(
                imported: imported, updated: updated, bookmarks: bookmarks, failed: failed, stopped: stopped)
            self.phase = .done
            if self.model.worker === worker { await self.model.reloadAll() }
        }
    }

    /// Where a file is fetched to: a folder of its own within `folder`, as a book in disc
    /// folders has several files of one name. The name is the server's to say, so only its
    /// last part is used, and none that stands for a folder.
    static func place(for file: AudiobookshelfFile, number: Int, in folder: URL) throws -> URL {
        let own = folder.appendingPathComponent(String(format: "%05d", number), isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let name = (file.name as NSString).lastPathComponent
        return own.appendingPathComponent(["", ".", "..", "/"].contains(name) ? "file" : name)
    }

    /// Stops the import after the book it is on. What has come in stays.
    public func stop() {
        guard phase == .importing else { return }
        running?.cancel()
    }

    // MARK: Closing

    public var closeTitle: String {
        phase == .done ? "Done" : "Cancel"
    }

    /// Closes the sheet. While books are coming in it stops the import first.
    public func cancel() {
        guard model.audiobookshelfImport === self else { return }
        model.closeAudiobookshelfImport()
    }

    /// Forgets what the server was asked with.
    func forget() {
        running?.cancel()
        server = nil
        password = ""
        apiKey = ""
    }
}

/// Fetches one file from a server to a place on this Mac, without holding it in memory.
public enum AudiobookshelfDownload {
    /// The HTTP status. The file is at `destination` only when that is 200.
    public static let fetch: @Sendable (URLRequest, URL) async throws -> Int = { request, destination in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            try? FileManager.default.removeItem(at: file)
            return status
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        return status
    }
}

extension AppModel {
    /// Whether Import from Audiobookshelf can open now: a library is open, nothing is
    /// running, and no sheet of the window is up.
    public var canImportFromAudiobookshelf: Bool {
        isLibraryOpen && busyLabel == nil && storedPrompt == nil && windowSheet(progressDue: false) == nil
    }

    /// Opens Import from Audiobookshelf at its sign-in. Nothing is asked of any server
    /// until the owner chooses Connect.
    public func beginAudiobookshelfImport() {
        guard canImportFromAudiobookshelf, let worker else { return }
        audiobookshelfImport = AudiobookshelfImportSession(model: self, worker: worker)
    }

    public func closeAudiobookshelfImport() {
        audiobookshelfImport?.forget()
        audiobookshelfImport = nil
    }
}
