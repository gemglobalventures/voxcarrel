import Foundation

/// How far along a book is on Hardcover, as Hardcover numbers it.
public enum HardcoverStatus: Int, Codable, Sendable, CaseIterable {
    case wantToRead = 1, reading = 2, read = 3, paused = 4, didNotFinish = 5, ignored = 6
}

/// An edition of a book as Hardcover has it: what progress is measured against.
public struct HardcoverEdition: Equatable, Sendable, Codable {
    public var id: Int
    public var isbn13: String?
    public var isbn10: String?
    public var asin: String?
    public var pages: Int?
    public var audioSeconds: Int?
    /// Hardcover's number for the form of the edition; 2 is an audiobook.
    public var formatId: Int?

    public init(
        id: Int, isbn13: String? = nil, isbn10: String? = nil, asin: String? = nil, pages: Int? = nil, audioSeconds: Int? = nil,
        formatId: Int? = nil
    ) {
        self.id = id
        self.isbn13 = isbn13
        self.isbn10 = isbn10
        self.asin = asin
        self.pages = pages
        self.audioSeconds = audioSeconds
        self.formatId = formatId
    }

    public var isAudiobook: Bool { formatId == 2 }
}

/// The read of a book that is begun and not finished.
public struct HardcoverRead: Equatable, Sendable, Codable {
    public var id: Int
    public var pages: Int?
    public var seconds: Int?
    public var started: String?
    public var edition: HardcoverEdition?

    public init(id: Int, pages: Int? = nil, seconds: Int? = nil, started: String? = nil, edition: HardcoverEdition? = nil) {
        self.id = id
        self.pages = pages
        self.seconds = seconds
        self.started = started
        self.edition = edition
    }

    /// How far through, 0 to 1, worked out from the edition; nil when it cannot be.
    public var fraction: Double? {
        if let seconds, let whole = edition?.audioSeconds, whole > 0 { return min(1, Double(seconds) / Double(whole)) }
        if let pages, let whole = edition?.pages, whole > 0 { return min(1, Double(pages) / Double(whole)) }
        return nil
    }
}

/// The latest read of a book, begun or finished, with the days Hardcover has for it.
public struct HardcoverReadDays: Equatable, Sendable, Codable {
    public var id: Int
    /// "2026-11-25"; nil when Hardcover has none.
    public var started: String?
    public var finished: String?

    public init(id: Int, started: String? = nil, finished: String? = nil) {
        self.id = id
        self.started = started
        self.finished = finished
    }
}

/// A book of the owner's library on Hardcover.
public struct HardcoverOwnedBook: Equatable, Sendable, Identifiable, Codable {
    /// The library entry's own number, which changes are made by.
    public var id: Int
    public var bookId: Int
    public var title: String
    /// Who wrote it, as Hardcover credits them; empty when it does not say.
    public var authors: [String] = []
    public var status: HardcoverStatus?
    /// 0 to 5, in halves; nil when not rated.
    public var rating: Double?
    /// 1 for everyone, 2 for followers, 3 for the owner alone.
    public var privacy: Int?
    public var edition: HardcoverEdition?
    public var read: HardcoverRead?
    public var updated: Date?
    /// The latest read, whether or not it is finished, with its days.
    public var latest: HardcoverReadDays?

    public init(
        id: Int, bookId: Int, title: String, authors: [String] = [], status: HardcoverStatus? = nil, rating: Double? = nil,
        privacy: Int? = nil, edition: HardcoverEdition? = nil, read: HardcoverRead? = nil, updated: Date? = nil,
        latest: HardcoverReadDays? = nil
    ) {
        self.latest = latest
        self.id = id
        self.bookId = bookId
        self.title = title
        self.authors = authors
        self.status = status
        self.rating = rating
        self.privacy = privacy
        self.edition = edition
        self.read = read
        self.updated = updated
    }
}

/// Reads the owner's library from Hardcover. Nothing is changed there.
public enum HardcoverLibraryReader {
    public static let address = URL(string: "https://api.hardcover.app/v1/graphql")!
    static let pageSize = 100
    /// More pages than any library has: a stop for an answer that never ends.
    static let mostPages = 500

    /// Asks Hardcover one question and gives back the `data` of its answer.
    public static func ask(
        _ query: String, variables: [String: Any] = [:], session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> [String: Any] {
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("VoxCarrel (voxcarrel.com)", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let answer: (data: Data, status: Int)
        do {
            answer = try await transport.send(request)
        } catch {
            throw HardcoverError.notReachable
        }
        let body = (try? JSONSerialization.jsonObject(with: answer.data)) as? [String: Any]
        guard answer.status == 200 else {
            if answer.status == 401 { throw HardcoverError.signedOut }
            if AudibleAccountError.saysNotNow(answer.status) { throw HardcoverError.busy(answer.status) }
            throw HardcoverError.refused(answer.status, body?["error_description"] as? String ?? body?["error"] as? String)
        }
        if let errors = body?["errors"] as? [[String: Any]], let first = errors.first {
            throw HardcoverError.refused(200, first["message"] as? String)
        }
        guard let data = body?["data"] as? [String: Any] else { throw HardcoverError.unreadable }
        return data
    }

    /// Whose library this is: the account's number and name.
    public static func account(session: HardcoverSession, transport: any AudibleTransport) async throws -> (id: Int, name: String) {
        let data = try await ask("query Me { me { id username } }", session: session, transport: transport)
        // Hardcover gives `me` as a list of one.
        let me = (data["me"] as? [[String: Any]])?.first ?? data["me"] as? [String: Any]
        guard let me, let id = me["id"] as? Int else { throw HardcoverError.unreadable }
        return (id, me["username"] as? String ?? "")
    }

    static let editionFields = "id isbn_13 isbn_10 asin pages audio_seconds reading_format_id"
    static let libraryQuery = """
        query Library($user: Int!, $limit: Int!, $offset: Int!) {
          user_books(where: {user_id: {_eq: $user}}, order_by: {id: asc}, limit: $limit, offset: $offset) {
            id book_id status_id rating privacy_setting_id updated_at
            book { title cached_contributors }
            edition { \(editionFields) }
            user_book_reads(where: {finished_at: {_is_null: true}}, order_by: {id: desc}, limit: 1) {
              id progress_pages progress_seconds started_at
              edition { \(editionFields) }
            }
            latest: user_book_reads(order_by: {id: desc}, limit: 1) { id started_at finished_at }
          }
        }
        """

    /// Every book of the account's library, in the order they were added.
    public static func books(of user: Int, session: HardcoverSession, transport: any AudibleTransport) async throws
        -> [HardcoverOwnedBook]
    {
        var found: [HardcoverOwnedBook] = []
        var seen = Set<Int>()
        for page in 0..<mostPages {
            let data = try await ask(
                libraryQuery, variables: ["user": user, "limit": pageSize, "offset": page * pageSize], session: session,
                transport: transport)
            guard let items = data["user_books"] as? [[String: Any]] else { throw HardcoverError.unreadable }
            for item in items {
                guard let book = book(from: item), seen.insert(book.id).inserted else { continue }
                found.append(book)
            }
            if items.count < pageSize { break }
        }
        return found
    }

    static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
    }

    static func edition(from item: Any?) -> HardcoverEdition? {
        guard let item = item as? [String: Any], let id = item["id"] as? Int else { return nil }
        func text(_ key: String) -> String? { (item[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return HardcoverEdition(
            id: id, isbn13: text("isbn_13"), isbn10: text("isbn_10"), asin: text("asin"), pages: item["pages"] as? Int,
            audioSeconds: item["audio_seconds"] as? Int, formatId: item["reading_format_id"] as? Int)
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// The names in what Hardcover keeps of a book's credits: a list of entries, each
    /// with an author who has a name. Whatever else is there is passed over.
    static func names(in credits: Any?) -> [String] {
        guard let list = credits as? [[String: Any]] else { return [] }
        var found: [String] = []
        for entry in list {
            let name = (entry["author"] as? [String: Any])?["name"] as? String ?? entry["name"] as? String
            if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, !found.contains(name) { found.append(name) }
        }
        return found
    }

    static func book(from item: [String: Any]) -> HardcoverOwnedBook? {
        guard let id = item["id"] as? Int, let bookId = item["book_id"] as? Int else { return nil }
        var read: HardcoverRead?
        if let first = (item["user_book_reads"] as? [[String: Any]])?.first, let readId = first["id"] as? Int {
            read = HardcoverRead(
                id: readId, pages: first["progress_pages"] as? Int, seconds: first["progress_seconds"] as? Int,
                started: first["started_at"] as? String, edition: edition(from: first["edition"]))
        }
        let about = item["book"] as? [String: Any]
        var latest: HardcoverReadDays?
        if let last = (item["latest"] as? [[String: Any]])?.first, let lastId = last["id"] as? Int {
            latest = HardcoverReadDays(id: lastId, started: last["started_at"] as? String, finished: last["finished_at"] as? String)
        }
        return HardcoverOwnedBook(
            id: id, bookId: bookId, title: about?["title"] as? String ?? "", authors: names(in: about?["cached_contributors"]),
            status: (item["status_id"] as? Int).flatMap(HardcoverStatus.init(rawValue:)),
            rating: number(item["rating"]).flatMap { $0 > 0 ? $0 : nil }, privacy: item["privacy_setting_id"] as? Int,
            edition: edition(from: item["edition"]), read: read, updated: date(item["updated_at"]), latest: latest)
    }
}
