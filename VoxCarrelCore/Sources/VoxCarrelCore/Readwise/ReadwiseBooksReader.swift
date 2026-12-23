import Foundation
import os

/// One book of the owner's Readwise Books.
public struct ReadwiseBook: Equatable, Sendable {
    public var id: String
    public var title: String
    public var authors: [String]
    public var isbn: String?
    public var asin: String?
    /// The shelf in Readwise's own word, as in "currently_reading".
    public var shelf: String
    public var started: Date?
    public var finished: Date?
    /// When it was put on the shelf it is on.
    public var shelved: Date?
    /// 0.25 to 5, in quarters; nil for none.
    public var rating: Double?

    public init(
        id: String, title: String, authors: [String] = [], isbn: String? = nil, asin: String? = nil, shelf: String,
        started: Date? = nil, finished: Date? = nil, shelved: Date? = nil, rating: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.authors = authors
        self.isbn = isbn
        self.asin = asin
        self.shelf = shelf
        self.started = started
        self.finished = finished
        self.shelved = shelved
        self.rating = rating
    }
}

/// One time the owner sat with a book, as Readwise Books has it.
public struct ReadwiseBookSession: Equatable, Sendable {
    public var id: String
    public var bookId: String
    public var start: Date
    /// Nil while it is still going on.
    public var end: Date?
    /// Seconds paused between the two.
    public var paused: Int
    /// "paper", "ebook" or "audiobook", when Readwise says.
    public var format: String?
    public var isDeleted: Bool

    public init(
        id: String, bookId: String, start: Date, end: Date?, paused: Int = 0, format: String? = nil, isDeleted: Bool = false
    ) {
        self.id = id
        self.bookId = bookId
        self.start = start
        self.end = end
        self.paused = paused
        self.format = format
        self.isDeleted = isDeleted
    }

    /// How long it lasted by the clock, less pauses. Not Readwise's own total, which
    /// counts the audio heard: half an hour at twice the speed is an hour there.
    public var seconds: Int {
        guard let end else { return 0 }
        return max(0, Int(end.timeIntervalSince(start)) - max(0, paused))
    }
}

/// Everything read from an account's Readwise Books.
public struct ReadwiseBooksRead: Equatable, Sendable {
    public var books: [ReadwiseBook]
    public var sessions: [ReadwiseBookSession]
    /// How many entries, or days in them, were there but could not be read.
    public var unread = 0

    public init(books: [ReadwiseBook], sessions: [ReadwiseBookSession], unread: Int = 0) {
        self.books = books
        self.sessions = sessions
        self.unread = unread
    }
}

/// Reads an account's Readwise Books. Nothing is changed there.
public enum ReadwiseBooksReader {
    private static let log = Logger(subsystem: "VoxCarrelCore", category: "Readwise")
    static let root = "/books/api/v1/"
    /// More pages of a thousand than any account has.
    static let mostPages = 200

    /// Every book and every session, those deleted too, so that they can go here as well.
    ///
    /// All of it each time: Readwise does not count a changed rating as a change, so
    /// asking only for what changed would miss it. A page that cannot be read fails the
    /// whole: a part is never given as if it were everything.
    public static func read(
        key: ReadwiseKey, transport: any AudibleTransport,
        wait: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) async throws -> ReadwiseBooksRead {
        guard let authorization = key.authorization else { throw ReadwiseError.refused }
        var waited: TimeInterval = 0
        let books = try await all("books?limit=1000", authorization, transport, &waited, wait)
        let sessions = try await all("sessions?limit=1000&include_deleted=true", authorization, transport, &waited, wait)
        var unread = 0
        let found = ReadwiseBooksRead(
            books: books.compactMap { book($0, unread: &unread) }, sessions: sessions.compactMap { session($0, unread: &unread) })
        return ReadwiseBooksRead(books: found.books, sessions: found.sessions, unread: unread)
    }

    private static func all(
        _ list: String, _ authorization: String, _ transport: any AudibleTransport, _ waited: inout TimeInterval,
        _ wait: (TimeInterval) async -> Void
    ) async throws -> [Any] {
        var found: [Any] = []
        var next = URL(string: "https://\(ReadwiseReader.host)\(root)\(list)")
        var asked: Set<URL> = []
        while let url = next {
            // The key goes to the Books API and nowhere else, and no page is read twice.
            guard url.scheme == "https", url.host == ReadwiseReader.host, url.path.hasPrefix(root), url.port == nil,
                  asked.count < mostPages, asked.insert(url).inserted
            else { throw ReadwiseError.unreadable }
            let answer = try await page(url, authorization, transport, &waited, wait)
            guard let results = answer["results"] as? [Any] else { throw ReadwiseError.unreadable }
            found += results
            guard let address = answer["next"] as? String, !address.isEmpty else { break }
            guard let following = URL(string: address) else { throw ReadwiseError.unreadable }
            next = following
        }
        return found
    }

    private static func page(
        _ url: URL, _ authorization: String, _ transport: any AudibleTransport, _ waited: inout TimeInterval,
        _ wait: (TimeInterval) async -> Void
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var isSecondTry = false
        while true {
            try Task.checkCancellation()
            let (data, status): (Data, Int)
            do {
                (data, status) = try await transport.send(request)
            } catch {
                throw ReadwiseError.notReachable
            }
            let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            switch status {
            case 200:
                guard let answer else { throw ReadwiseError.unreadable }
                return answer
            case 429:
                let pause: TimeInterval = 20
                waited += pause
                guard waited <= ReadwiseReader.longestWait else { throw ReadwiseError.busy }
                await wait(pause)
            case 403 where ((answer?["error"] as? [String: Any])?["code"] as? String) == "forbidden":
                throw ReadwiseError.noBooks
            // A page that is not Readwise's own answer (a network that wants signing in to)
            // says nothing of the sign-in.
            case 401, 403 where answer != nil:
                throw ReadwiseError.refused
            case 500...:
                log.error("Readwise Books answered \(status, privacy: .public)")
                guard !isSecondTry else { throw ReadwiseError.busy }
                isSecondTry = true
                await wait(5)
            default:
                log.error("Readwise Books answered \(status, privacy: .public)")
                throw ReadwiseError.unreadable
            }
        }
    }

    private static func identifier(_ value: Any?) -> String? {
        (value as? NSNumber)?.stringValue ?? LookupText.cleaned(value as? String, limit: 60)
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap(AudibleLibraryReader.date)
    }

    /// A day that was given; counted when it cannot be read.
    private static func date(_ value: Any?, unread: inout Int) -> Date? {
        let read = date(value)
        if read == nil, let value, !(value is NSNull) { unread += 1 }
        return read
    }

    private static func book(_ item: Any, unread: inout Int) -> ReadwiseBook? {
        guard let item = item as? [String: Any], let id = identifier(item["id"]),
              let title = LookupText.cleaned(item["title"] as? String, limit: LookupText.lineLimit),
              let shelf = item["status"] as? String
        else {
            unread += 1
            return nil
        }
        let product = item["product"] as? [String: Any]
        return ReadwiseBook(
            id: id, title: title, authors: ReadwiseReader.authors(item["author"] as? String),
            isbn: LookupText.cleaned(product?["isbn"] as? String, limit: 20),
            asin: LookupText.cleaned(product?["asin"] as? String, limit: 20), shelf: shelf,
            started: date(item["started_reading_at"], unread: &unread), finished: date(item["finished_reading_at"], unread: &unread),
            shelved: date(item["status_changed_at"], unread: &unread), rating: (item["rating"] as? NSNumber)?.doubleValue)
    }

    private static func session(_ item: Any, unread: inout Int) -> ReadwiseBookSession? {
        guard let item = item as? [String: Any], let id = identifier(item["id"]) else {
            unread += 1
            return nil
        }
        // One deleted there goes by its id, whatever else is left of it.
        if (item["is_deleted"] as? Bool) == true {
            let start = date(item["started_at"])
            return ReadwiseBookSession(
                id: id, bookId: identifier(item["book_id"]) ?? "", start: start ?? .distantPast, end: date(item["ended_at"]),
                paused: (item["paused_seconds"] as? NSNumber)?.intValue ?? 0, isDeleted: true)
        }
        let ended = item["ended_at"].flatMap { $0 is NSNull ? nil : $0 }, end = date(ended)
        // An end that cannot be read is not a session still going on.
        guard let bookId = identifier(item["book_id"]), let start = date(item["started_at"]), end != nil || ended == nil else {
            unread += 1
            return nil
        }
        return ReadwiseBookSession(
            id: id, bookId: bookId, start: start, end: end,
            paused: (item["paused_seconds"] as? NSNumber)?.intValue ?? 0,
            format: LookupText.cleaned(item["format"] as? String, limit: 20), isDeleted: false)
    }
}
