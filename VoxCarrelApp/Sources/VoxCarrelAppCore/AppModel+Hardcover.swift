import Foundation
import VoxCarrelCore

// Connecting a Hardcover account. HC10 onwards.
//
// The owner signs in on Hardcover's own page, in their browser, and is sent back to an
// address on this Mac; the app never has the password. What the app keeps is the keys
// Hardcover gives, where it keeps keys. Connecting reads which account it is and
// nothing more: nothing is sent to Hardcover or changed there by connecting.

/// Every sentence said about the Hardcover account.
public enum HardcoverText {
    public static let sectionTitle = "Hardcover Account"
    public static let connectTitle = "Connect…"
    public static let disconnectTitle = "Disconnect"
    public static let cancelTitle = "Cancel"
    public static let explanation =
        "Connect your Hardcover account to see, on each book here, what Hardcover has of it: its status, your rating and "
        + "how far you have read. You sign in on Hardcover's own page; VoxCarrel never sees your password. "
        + "Connecting changes nothing on Hardcover: Library > Keep in Step with Hardcover… shows what would change, "
        + "there and here, and changes nothing until you press Apply. " + seriesNote
    /// What a linked account is also used for, and what that sends.
    public static let seriesNote =
        "While connected, Hardcover is also asked what books a series holds when you check a series. It is sent the "
        + "series' name, and nothing else of your library."
    public static let waiting = "Waiting for you to approve on Hardcover's page, in your browser…"
    public static let appIdTitle = "Hardcover app ID"
    public static let appIdPrompt = "The client ID of your own app at Hardcover"
    public static let appIdHelp =
        "This copy of VoxCarrel was built without an app ID for Hardcover. To connect, register an app of your own at "
        + "hardcover.app (Account, then API, then Developer Apps): type “Mobile, desktop, or CLI”, redirect "
        + "http://127.0.0.1/hardcover/callback, device sign-in off, and the permissions read:library, write:library, "
        + "read:catalog and read:me. Then paste its client ID here."

    public static func summary(name: String?) -> String {
        name.map { "Connected as \($0)" } ?? "Connected"
    }

    public static func problem(_ error: any Error) -> String {
        switch error as? HardcoverError {
        case .denied: "Hardcover was not connected: the request was declined on Hardcover's page."
        case .notThisSignIn: "What came back was not the answer to this sign-in, so it was not used. Try Connect again."
        case .refused(_, let why): "Hardcover refused the sign-in." + (why.map { " It said: \($0)." } ?? "")
        case .signedOut: "The sign-in to Hardcover has ended. Connect again."
        case .notReachable: "Hardcover could not be reached. Check the network and try again."
        case .busy: "Hardcover cannot answer just now. Try again in a little while."
        case .unreadable, .none: "Hardcover answered in a way VoxCarrel does not know. Nothing was connected."
        }
    }

    public static let readNowTitle = "Read Now"
    public static let reading = "Reading your Hardcover library…"
    public static let notReadYet = "Your Hardcover library has not been read yet."

    public static func read(books: Int, matched: Int, at date: Date) -> [String] {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let held = books == 1 ? "1 book" : "\(books.formatted()) books"
        let here = matched == 1 ? "1 is matched to a book here" : "\(matched.formatted()) are matched to books here"
        return ["\(held) in your Hardcover library; \(here).", "Read \(formatter.string(from: date)). Nothing is changed on Hardcover."]
    }

    public static func status(_ status: HardcoverStatus) -> String {
        switch status {
        case .wantToRead: "Want to Read"
        case .reading: "Currently Reading"
        case .read: "Read"
        case .paused: "Paused"
        case .didNotFinish: "Did Not Finish"
        case .ignored: "Ignored"
        }
    }

    static func clock(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func rating(_ rating: Double) -> String {
        rating == rating.rounded() ? String(Int(rating)) : String(format: "%.1f", rating)
    }

    /// "On Hardcover: Currently Reading · rated 4.5 · page 100 of 400 (25%)".
    public static func line(for book: HardcoverOwnedBook) -> String {
        var parts: [String] = []
        if let state = book.status { parts.append(status(state)) }
        if let rating = book.rating { parts.append("rated \(self.rating(rating))") }
        if let read = book.read {
            let percent = read.fraction.map { " (\(Int(($0 * 100).rounded()))%)" } ?? ""
            if let seconds = read.seconds, seconds > 0 {
                let whole = read.edition?.audioSeconds.flatMap { $0 > 0 ? " of \(clock($0))" : nil } ?? ""
                parts.append("\(clock(seconds))\(whole)\(percent)")
            } else if let pages = read.pages, pages > 0 {
                let whole = read.edition?.pages.flatMap { $0 > 0 ? " of \($0)" : nil } ?? ""
                parts.append("page \(pages)\(whole)\(percent)")
            }
        }
        return "On Hardcover" + (parts.isEmpty ? "" : ": " + parts.joined(separator: " · "))
    }

    public static let cannotListen = "VoxCarrel could not wait on this Mac for Hardcover's answer. Try again."
    public static let cannotKeep = "The sign-in could not be kept on this Mac, so Hardcover was not connected."
    public static let timedOut = "Nothing came back from Hardcover's page. Try Connect again when you are ready."
}

/// The app's ID at Hardcover: what its sign-in page knows the app by. It is no secret.
public enum HardcoverClient {
    /// Where a build of the app carries its own.
    public static let infoKey = "HardcoverClientID"
    /// Where one the owner entered is kept.
    public static let defaultsKey = "hardcoverClientID"

    /// The ID this build was made with; nil for a build made without one.
    public static func builtIn(in bundle: Bundle = .main) -> String? {
        (bundle.object(forInfoDictionaryKey: infoKey) as? String)?.trimmedOrNil
    }
}

extension AppModel {
    // MARK: The app's ID

    /// True when this build carries no ID of its own, and the owner may enter one.
    public var hardcoverNeedsAppId: Bool { hardcoverBuiltInClientId == nil }

    /// The ID the owner entered, in a build that carries none.
    public var hardcoverEnteredAppId: String {
        get { defaults.string(forKey: HardcoverClient.defaultsKey) ?? "" }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: HardcoverClient.defaultsKey)
            hardcoverAppIdChanged += 1
        }
    }

    /// The ID a sign-in is made with: the build's own, else the one entered; nil with neither.
    var hardcoverClientId: String? {
        _ = hardcoverAppIdChanged
        return hardcoverBuiltInClientId ?? defaults.string(forKey: HardcoverClient.defaultsKey)?.trimmedOrNil
    }

    // MARK: The account

    public var isHardcoverConnected: Bool { hardcoverSession != nil }

    /// "Connected as ann"; nil when no account is connected.
    public var hardcoverSummary: String? {
        isHardcoverConnected ? HardcoverText.summary(name: hardcoverAccountName) : nil
    }

    /// Whether an account can be connected now: none is, an ID is known, and no sign-in is under way.
    public var canConnectHardcover: Bool {
        !isHardcoverConnected && hardcoverClientId != nil && !hardcoverIsConnecting
    }

    /// Tells the model where the keys are kept, and reads what is kept there. The app
    /// does this once as it starts; a model that is told nothing only remembers.
    public func useHardcoverKeys(_ store: any HardcoverKeyStore) {
        hardcoverKeys = store
        hardcoverSession = store.load()
        hardcoverAccountName = hardcoverSession == nil ? nil : defaults.string(forKey: "hardcoverAccountName")
    }

    /// Signs in: opens Hardcover's page in the browser, waits on this Mac for the
    /// owner to come back, exchanges what they come back with for keys, and asks which
    /// account it is. Nothing else is asked of Hardcover, and nothing is changed there.
    public func connectHardcover() async {
        guard canConnectHardcover, let clientId = hardcoverClientId else { return }
        hardcoverProblem = nil
        hardcoverIsConnecting = true
        defer { hardcoverIsConnecting = false }
        let listener = hardcoverReturn
        let port: Int
        do {
            port = try await listener.start()
        } catch {
            hardcoverProblem = HardcoverText.cannotListen
            return
        }
        defer { listener.stop() }
        let attempt = HardcoverLink.begin(clientId: clientId, port: port)
        opener.openWeb(attempt.page)
        // The owner may never come back: the waiting ends by itself.
        let limit = hardcoverWaitsFor
        let giveUp = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            if !Task.isCancelled {
                await MainActor.run { self?.hardcoverGaveUp = true }
                listener.stop()
            }
        }
        defer { giveUp.cancel() }
        hardcoverGaveUp = false
        guard let back = await listener.returned() else {
            // Stopped: by Cancel, which says nothing, or by the wait running out.
            if hardcoverGaveUp { hardcoverProblem = HardcoverText.timedOut }
            return
        }
        do {
            let code = try HardcoverLink.code(in: back, for: attempt)
            let session = try await HardcoverLink.exchange(code: code, for: attempt, clientId: clientId, transport: audibleTransport)
            let account = try await HardcoverLibraryReader.account(session: session, transport: audibleTransport)
            do {
                try hardcoverKeys.save(session)
            } catch {
                hardcoverProblem = HardcoverText.cannotKeep
                return
            }
            hardcoverSession = session
            hardcoverAccountName = account.name.trimmedOrNil
            defaults.set(hardcoverAccountName, forKey: "hardcoverAccountName")
            // What Hardcover has is read at once, so that connecting shows something.
            hardcoverIsConnecting = false
            await readHardcover()
        } catch {
            hardcoverProblem = HardcoverText.problem(error)
        }
    }

    // MARK: Reading the library

    /// Whether the Hardcover library can be read now: an account is connected and it is not being read already.
    public var canReadHardcover: Bool { isHardcoverConnected && !hardcoverIsReading }

    /// What Settings says of the last reading: how many books, how many matched, and when.
    public var hardcoverReadLines: [String] {
        if hardcoverIsReading { return [HardcoverText.reading] }
        guard let last = hardcoverLastRead else { return isHardcoverConnected ? [HardcoverText.notReadYet] : [] }
        return HardcoverText.read(books: last.books, matched: hardcoverByBook.count, at: last.at)
    }

    /// What Hardcover has of the one inspected book; nil when it has nothing, or one book is not what is inspected.
    public var inspectorHardcoverText: String? {
        guard case .one(let detail, _) = inspecting, let found = hardcoverByBook[detail.row.id] else { return nil }
        return HardcoverText.line(for: found)
    }

    /// Reads the owner's library from Hardcover and matches its books to the books of
    /// this library. Only reads: nothing is sent of this library but the questions, and
    /// nothing is changed on Hardcover or here beyond what is shown.
    public func readHardcover(now: Date = Date()) async {
        guard canReadHardcover else { return }
        hardcoverIsReading = true
        defer { hardcoverIsReading = false }
        do {
            let session = try await hardcoverSessionForUse(now: now)
            let account = try await HardcoverLibraryReader.account(session: session, transport: audibleTransport)
            let theirs = try await HardcoverLibraryReader.books(of: account.id, session: session, transport: audibleTransport)
            // Every book of the library, not only those listed in the window just now; and a
            // book whose entry there the catalogue already knows is that entry, whatever its name.
            guard let worker else { return }
            let (books, ties) = try await worker.withService { service in
                (try service.store.books(), try service.store.hardcoverTies())
            }
            let mine = books.compactMap { book in
                book.id.map { HardcoverLocalBook(id: $0, title: book.title, authors: book.authors, isbn: book.isbn, asin: book.asin) }
            }
            var found = HardcoverMatching.match(local: mine, hardcover: theirs).matches
            let byEntry = Dictionary(theirs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, tie) in ties {
                guard let entry = tie.userBookId, let known = byEntry[entry] else { continue }
                // The entry is this book's: no other book here is shown as having it.
                for (other, book) in found where other != id && book.id == entry { found[other] = nil }
                found[id] = known
            }
            hardcoverByBook = found
            hardcoverLastRead = (theirs.count, now)
            hardcoverProblem = nil
            keepHardcoverReading()
        } catch {
            hardcoverProblem = HardcoverText.problem(error)
        }
    }

    /// Stops waiting for a sign-in that was begun.
    public func cancelHardcoverConnect() {
        guard hardcoverIsConnecting else { return }
        hardcoverReturn.stop()
    }

    /// Ends the sign-in: Hardcover is told, so that the app is no longer among the
    /// owner's connected apps, and the keys are removed from this Mac whether or not
    /// Hardcover could be told.
    public func disconnectHardcover() async {
        guard let session = hardcoverSession else { return }
        hardcoverSession = nil
        hardcoverAccountName = nil
        hardcoverProblem = nil
        // What was read of the account is not kept once it is disconnected.
        hardcoverByBook = [:]
        hardcoverLastRead = nil
        forgetHardcoverReadings()
        hardcoverKeys.remove()
        defaults.removeObject(forKey: "hardcoverAccountName")
        if let clientId = hardcoverClientId {
            await HardcoverLink.end(session, clientId: clientId, transport: audibleTransport)
        }
    }

    /// The keys to ask Hardcover with: renewed first when they are about to run out,
    /// and what comes back kept at once, since the key spent is of no use again.
    func hardcoverSessionForUse(now: Date = Date()) async throws -> HardcoverSession {
        guard let session = hardcoverSession, let clientId = hardcoverClientId else { throw HardcoverError.signedOut }
        guard session.needsRenewing(now: now) else { return session }
        do {
            let renewed = try await HardcoverLink.renew(session, clientId: clientId, transport: audibleTransport, now: now)
            try? hardcoverKeys.save(renewed)
            hardcoverSession = renewed
            return renewed
        } catch HardcoverError.signedOut {
            // Hardcover no longer takes the keys: they are of no use to keep.
            hardcoverSession = nil
            hardcoverAccountName = nil
            hardcoverByBook = [:]
            hardcoverLastRead = nil
            forgetHardcoverReadings()
            hardcoverKeys.remove()
            throw HardcoverError.signedOut
        }
    }
}
