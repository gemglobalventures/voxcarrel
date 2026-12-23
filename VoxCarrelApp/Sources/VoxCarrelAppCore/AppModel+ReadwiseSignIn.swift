import Foundation
import VoxCarrelCore

// The account at Readwise: a sign-in on its own page, or the token the owner pasted. One
// of the two at a time, and either brings in highlights and Readwise Books.

extension AppModel {
    /// Whether Readwise can be asked: with a sign-in or a token.
    public var isReadwiseConnected: Bool { hasReadwiseToken || isSignedInToReadwise }

    public var isSignedInToReadwise: Bool { readwiseSession != nil }

    public var canConnectReadwise: Bool { !isReadwiseConnected && !readwiseIsConnecting }

    /// Not while something is being read with it.
    public var canDisconnectReadwise: Bool {
        isReadwiseConnected && highlightsImport == nil && readwiseBooks == nil
    }

    /// What Settings says under the sign-in button: where this build keeps it.
    public var readwiseExplanation: String {
        AudibleKeyStores.isSignedByADeveloper ? ReadwiseText.explanation : ReadwiseText.explanationFile
    }

    /// Tells the model where the sign-in is kept, and reads what is kept there. The app
    /// does this once as it starts; a model that is told nothing only remembers.
    public func useReadwiseSignIns(_ store: any ReadwiseSignInStore) {
        readwiseSignIns = store
        readwiseSession = store.load()
    }

    /// Signs in: opens Readwise's page in the browser, waits on this Mac for the owner to
    /// come back, and exchanges what they come back with for keys.
    public func connectReadwise() async {
        guard canConnectReadwise else { return }
        readwiseProblem = nil
        readwiseIsConnecting = true
        defer { readwiseIsConnecting = false }
        let listener = readwiseReturn
        let port: Int
        do {
            port = try await listener.start()
        } catch {
            readwiseProblem = ReadwiseText.cannotListen
            return
        }
        defer { listener.stop() }
        let attempt = ReadwiseLink.begin(port: port)
        readwiseGaveUp = false
        opener.openWeb(attempt.page)
        // The owner may never come back: the waiting ends by itself.
        let limit = readwiseWaitsFor
        let giveUp = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            if !Task.isCancelled {
                await MainActor.run { self?.readwiseGaveUp = true }
                listener.stop()
            }
        }
        defer { giveUp.cancel() }
        guard let back = await listener.returned() else {
            // Stopped: by Cancel, which says nothing, or by the wait running out.
            if readwiseGaveUp { readwiseProblem = ReadwiseText.timedOut }
            return
        }
        do {
            let code = try ReadwiseLink.code(in: back, for: attempt)
            let session = try await ReadwiseLink.exchange(code: code, for: attempt, transport: audibleTransport)
            do {
                try readwiseSignIns.save(session)
            } catch {
                readwiseProblem = ReadwiseText.cannotKeep
                await ReadwiseLink.end(session, transport: audibleTransport)
                return
            }
            readwiseSession = session
        } catch {
            readwiseProblem = ReadwiseText.problem(error)
        }
    }

    /// Stops waiting for a sign-in that was begun.
    public func cancelReadwiseConnect() {
        guard readwiseIsConnecting else { return }
        readwiseReturn.stop()
    }

    /// Ends the sign-in, or forgets the token. The keys are removed from this Mac whether
    /// or not Readwise could be told.
    public func disconnectReadwise() async {
        guard canDisconnectReadwise else { return }
        readwiseProblem = nil
        if hasReadwiseToken { removeReadwiseToken() }
        guard let session = readwiseSession else { return }
        forgetReadwiseSignIn()
        let told = await ReadwiseLink.end(session, transport: audibleTransport)
        if !told, !isReadwiseConnected { readwiseProblem = ReadwiseText.notToldOfTheEnd }
    }

    private func forgetReadwiseSignIn() {
        readwiseSession = nil
        readwiseSignIns.remove()
    }

    /// Readwise no longer takes the sign-in: it is of no use to keep. A token stays, for
    /// the owner to look at. True when there was a sign-in.
    @discardableResult
    func readwiseRefused(_ key: ReadwiseKey?) -> Bool {
        guard case .signIn(let used)? = key else { return false }
        // One made since is another, and stays.
        if readwiseSession?.accessToken == used {
            forgetReadwiseSignIn()
            readwiseProblem = ReadwiseText.ended
        }
        return true
    }

    /// What to ask Readwise with. A sign-in with little of its time left is renewed first,
    /// once however many ask, and what comes back is kept at once: the key spent on
    /// renewing is of no use again.
    func readwiseKey(now: Date = Date()) async throws -> ReadwiseKey {
        if let token = readwiseTokens.load()?.trimmedOrNil { return .token(token) }
        guard let session = readwiseSession else { throw ReadwiseError.refused }
        guard session.needsRenewing(now: now) else { return .signIn(session.accessToken) }
        do {
            return try await renewed(session, now: now)
        } catch ReadwiseLinkError.signedOut {
            readwiseRefused(.signIn(session.accessToken))
            throw ReadwiseError.refused
        } catch let error as ReadwiseLinkError {
            // It could not be renewed now, but works until its time is up.
            if let ends = session.expiresAt, ends > now { return .signIn(session.accessToken) }
            switch error {
            case .notReachable: throw ReadwiseError.notReachable
            case .busy: throw ReadwiseError.busy
            default: throw ReadwiseError.unreadable
            }
        }
    }

    /// Asks Readwise for something with the key. A sign-in that is refused is renewed once
    /// before it is taken as ended, and is kept while Readwise cannot say.
    func readingReadwise<T: Sendable>(_ read: (ReadwiseKey) async throws -> T) async throws -> T {
        let key = try await readwiseKey()
        do {
            return try await read(key)
        } catch ReadwiseError.refused {
            guard case .signIn(let used) = key, let session = readwiseSession else { throw ReadwiseError.refused }
            let next: ReadwiseKey
            do {
                // Another asker may have renewed it meanwhile.
                next = session.accessToken == used ? try await renewed(session) : .signIn(session.accessToken)
            } catch ReadwiseLinkError.notReachable {
                throw ReadwiseError.notReachable
            } catch ReadwiseLinkError.busy {
                throw ReadwiseError.busy
            } catch ReadwiseLinkError.signedOut {
                readwiseRefused(key)
                throw ReadwiseError.refused
            } catch is ReadwiseLinkError {
                // Only Readwise saying that the sign-in has ended ends it: this may be a network's page.
                throw ReadwiseError.unreadable
            }
            do {
                return try await read(next)
            } catch ReadwiseError.refused {
                readwiseRefused(next)
                throw ReadwiseError.refused
            }
        }
    }

    /// The key of the sign-in renewed, once however many ask.
    private func renewed(_ session: ReadwiseSession, now: Date = Date()) async throws -> ReadwiseKey {
        let renewing = readwiseRenewing ?? Task { [audibleTransport] in
            try await ReadwiseLink.renew(session, transport: audibleTransport, now: now)
        }
        readwiseRenewing = renewing
        defer { readwiseRenewing = nil }
        let renewed = try await renewing.value
        // Disconnected meanwhile: it is not brought back.
        guard let held = readwiseSession else { throw ReadwiseError.refused }
        if held == session {
            readwiseSession = renewed
            do {
                try readwiseSignIns.save(renewed)
            } catch {
                readwiseProblem = ReadwiseText.renewedNotKept
            }
        }
        return .signIn(renewed.accessToken)
    }

    /// Opens Readwise Books in the browser, for an account that has not used it yet.
    public func openReadwiseBooksPage() {
        opener.openWeb(URL(string: "https://readwise.io/books")!)
    }

    // MARK: When each was last brought in

    private func readwiseKeyOfLast(_ what: String) -> String? {
        worker.map { "readwise\(what)LastBroughtIn.\($0.libraryRoot.path)" }
    }

    private func lastBroughtIn(_ what: String) -> Date? {
        _ = readwiseBroughtInChanged
        return readwiseKeyOfLast(what).flatMap { defaults.object(forKey: $0) as? Date }
    }

    private func noteBroughtIn(_ what: String) {
        guard let key = readwiseKeyOfLast(what) else { return }
        defaults.set(Date(), forKey: key)
        readwiseBroughtInChanged += 1
    }

    /// When Readwise Books was last brought into this library; nil when it never was.
    public var readwiseBooksLastRead: Date? { lastBroughtIn("Books") }
    public var readwiseBooksLine: String {
        readwiseBooksLastRead.map { ReadwiseText.lastBroughtIn($0) } ?? "Dates, ratings and sessions. \(ReadwiseText.notBroughtInYet)"
    }
    /// Older copies of the app kept no note of when, so with none nothing is said of it.
    public var readwiseHighlightsLine: String {
        lastBroughtIn("Highlights").map { ReadwiseText.lastBroughtIn($0) } ?? ReadwiseText.highlightsLine
    }

    func noteReadwiseBooksBroughtIn() { noteBroughtIn("Books") }
    func noteReadwiseHighlightsBroughtIn() { noteBroughtIn("Highlights") }
}
