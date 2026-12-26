import Foundation

/// A book as Hardcover's catalogue has it, found for a book of this library.
public struct HardcoverFound: Equatable, Sendable {
    public var bookId: Int
    /// The edition that was found by its number; nil for a book found by its name.
    public var editionId: Int?
    public var title: String
    public var authors: [String]
    /// What tells two books of one name apart: when it came out, how many of
    /// Hardcover's readers have it, and how many editions it is known in there.
    public var year: Int?
    public var readers: Int?
    public var editions: Int?

    public init(
        bookId: Int, editionId: Int?, title: String, authors: [String] = [], year: Int? = nil, readers: Int? = nil,
        editions: Int? = nil
    ) {
        self.bookId = bookId
        self.editionId = editionId
        self.title = title
        self.authors = authors
        self.year = year
        self.readers = readers
        self.editions = editions
    }
}

/// Looking a book up in Hardcover's catalogue, and changing the owner's library there.
/// The changes are the only things in the app that alter anything at Hardcover; each
/// is made for one book, at the owner's word.
public enum HardcoverChanges {
    // MARK: Finding

    /// The books that have an edition with this ISBN or this Audible ID.
    public static func find(
        isbn: String? = nil, asin: String? = nil, session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> [HardcoverFound] {
        var found: [HardcoverFound] = []
        var seen = Set<Int>()
        var wanted: [(String, String)] = []
        if let number = HardcoverMatching.isbn13(isbn) { wanted.append(("isbn_13", number)) }
        if let asin = HardcoverMatching.asin(asin) { wanted.append(("asin", asin)) }
        for (field, value) in wanted {
            let data = try await HardcoverLibraryReader.ask(
                "query Edition($value: String!) { editions(where: {\(field): {_eq: $value}}, limit: 5) { id book_id title book { title cached_contributors } } }",
                variables: ["value": value], session: session, transport: transport)
            guard let editions = data["editions"] as? [[String: Any]] else { throw HardcoverError.unreadable }
            for edition in editions {
                guard let id = edition["id"] as? Int, let bookId = edition["book_id"] as? Int, seen.insert(bookId).inserted else { continue }
                let book = edition["book"] as? [String: Any]
                found.append(
                    HardcoverFound(
                        bookId: bookId, editionId: id, title: book?["title"] as? String ?? edition["title"] as? String ?? "",
                        authors: HardcoverLibraryReader.names(in: book?["cached_contributors"])))
            }
        }
        return found
    }

    /// The books Hardcover's own search gives for these words, the likeliest first.
    public static func search(
        _ words: String, session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> [HardcoverFound] {
        let asked = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return [] }
        let data = try await HardcoverLibraryReader.ask(
            "query Search($words: String!) { search(query: $words, query_type: \"Book\", per_page: 5) { ids } }",
            variables: ["words": asked], session: session, transport: transport)
        guard let search = data["search"] as? [String: Any] else { throw HardcoverError.unreadable }
        // The ids come as numbers or as text, as the search engine behind it gives them.
        let ids = ((search["ids"] as? [Any]) ?? []).compactMap { $0 as? Int ?? ($0 as? String).flatMap(Int.init) }
        guard !ids.isEmpty else { return [] }
        let books = try await HardcoverLibraryReader.ask(
            "query Books($ids: [Int!]!) { books(where: {id: {_in: $ids}}) { id title cached_contributors release_year users_count editions_count } }",
            variables: ["ids": ids], session: session, transport: transport)
        guard let list = books["books"] as? [[String: Any]] else { throw HardcoverError.unreadable }
        var byId: [Int: HardcoverFound] = [:]
        for book in list {
            guard let id = book["id"] as? Int else { continue }
            byId[id] = HardcoverFound(
                bookId: id, editionId: nil, title: book["title"] as? String ?? "",
                authors: HardcoverLibraryReader.names(in: book["cached_contributors"]), year: book["release_year"] as? Int,
                readers: book["users_count"] as? Int, editions: book["editions_count"] as? Int)
        }
        return ids.compactMap { byId[$0] }
    }

    /// The audiobook edition of a book whose length is nearest to this many seconds;
    /// nil when it has none that says how long it is. For a book found by its name,
    /// so that listening is counted against a recording and not against pages.
    public static func audiobookEdition(
        of bookId: Int, near seconds: Double, session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> Int? {
        let data = try await HardcoverLibraryReader.ask(
            "query Audio($book: Int!) { editions(where: {book_id: {_eq: $book}, reading_format_id: {_eq: 2}, audio_seconds: {_gt: 0}}, limit: 25) { id audio_seconds } }",
            variables: ["book": bookId], session: session, transport: transport)
        guard let editions = data["editions"] as? [[String: Any]] else { throw HardcoverError.unreadable }
        let known = editions.compactMap { edition -> (id: Int, seconds: Double)? in
            guard let id = edition["id"] as? Int, let length = HardcoverLibraryReader.number(edition["audio_seconds"]) else { return nil }
            return (id, length)
        }
        return known.min { abs($0.seconds - seconds) < abs($1.seconds - seconds) }?.id
    }

    /// The latest read of an entry of the owner's library; nil when it has none.
    public static func latestRead(
        entry id: Int, session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> Int? {
        let data = try await HardcoverLibraryReader.ask(
            "query Reads($id: Int!) { user_books(where: {id: {_eq: $id}}) { user_book_reads(order_by: {id: desc}, limit: 1) { id } } }",
            variables: ["id": id], session: session, transport: transport)
        guard let entries = data["user_books"] as? [[String: Any]] else { throw HardcoverError.unreadable }
        return ((entries.first?["user_book_reads"] as? [[String: Any]])?.first?["id"]) as? Int
    }

    /// What an entry of the owner's library is, once it is there: its latest read, the
    /// edition Hardcover has it on (the one asked for, or one of its own choosing), and
    /// for an audiobook edition how long it is.
    public struct Added: Equatable, Sendable {
        public var read: Int?
        public var edition: Int?
        public var audioSeconds: Int?

        public init(read: Int? = nil, edition: Int? = nil, audioSeconds: Int? = nil) {
            self.read = read
            self.edition = edition
            self.audioSeconds = audioSeconds
        }
    }

    public static func added(
        entry id: Int, session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> Added {
        let data = try await HardcoverLibraryReader.ask(
            "query Entry($id: Int!) { user_books(where: {id: {_eq: $id}}) { edition_id edition { audio_seconds reading_format_id } user_book_reads(order_by: {id: desc}, limit: 1) { id } } }",
            variables: ["id": id], session: session, transport: transport)
        guard let entries = data["user_books"] as? [[String: Any]] else { throw HardcoverError.unreadable }
        guard let entry = entries.first else { return Added() }
        let edition = entry["edition"] as? [String: Any]
        let isAudio = (edition?["reading_format_id"] as? Int) == 2
        return Added(
            read: ((entry["user_book_reads"] as? [[String: Any]])?.first?["id"]) as? Int, edition: entry["edition_id"] as? Int,
            audioSeconds: isAudio ? HardcoverLibraryReader.number(edition?["audio_seconds"]).flatMap { Int(exactly: $0.rounded(.towardZero)) } : nil)
    }

    // MARK: Changing

    /// What Hardcover says of a change it would not make; nil when it made it.
    private static func refusal(in data: [String: Any], _ name: String) throws -> [String: Any] {
        guard let answer = data[name] as? [String: Any] else { throw HardcoverError.unreadable }
        if let error = answer["error"] as? String, !error.isEmpty { throw HardcoverError.refused(200, error) }
        return answer
    }

    /// Adds a book to the owner's library. Returns the number of the new entry.
    /// - Parameter privacy: 1 for everyone, 2 for followers, 3 for the owner alone; nil leaves it to the account's own setting.
    public static func add(
        bookId: Int, editionId: Int?, status: HardcoverStatus, rating: Double? = nil, privacy: Int? = nil,
        session: HardcoverSession, transport: any AudibleTransport
    ) async throws -> Int {
        var object: [String: Any] = ["book_id": bookId, "status_id": status.rawValue]
        if let editionId { object["edition_id"] = editionId }
        if let rating { object["rating"] = rating }
        if let privacy { object["privacy_setting_id"] = privacy }
        let data = try await HardcoverLibraryReader.ask(
            "mutation Add($object: UserBookCreateInput!) { insert_user_book(object: $object) { id error } }",
            variables: ["object": object], session: session, transport: transport)
        let answer = try refusal(in: data, "insert_user_book")
        guard let id = answer["id"] as? Int else { throw HardcoverError.unreadable }
        return id
    }

    /// Changes an entry of the owner's library: its status, its rating, or both. Only
    /// what is given is changed. Setting Currently Reading starts a read and Read finishes it, at Hardcover.
    public static func update(
        entry id: Int, status: HardcoverStatus? = nil, rating: Double? = nil, session: HardcoverSession,
        transport: any AudibleTransport
    ) async throws {
        var object: [String: Any] = [:]
        if let status { object["status_id"] = status.rawValue }
        if let rating { object["rating"] = rating }
        guard !object.isEmpty else { return }
        let data = try await HardcoverLibraryReader.ask(
            "mutation Update($id: Int!, $object: UserBookUpdateInput!) { update_user_book(id: $id, object: $object) { id error } }",
            variables: ["id": id, "object": object], session: session, transport: transport)
        _ = try refusal(in: data, "update_user_book")
    }

    /// Says how far a read has got: pages, or seconds for an audiobook.
    public static func progress(
        read id: Int, pages: Int? = nil, seconds: Int? = nil, session: HardcoverSession, transport: any AudibleTransport
    ) async throws {
        var object: [String: Any] = [:]
        if let pages { object["progress_pages"] = pages }
        if let seconds { object["progress_seconds"] = seconds }
        guard !object.isEmpty else { return }
        let data = try await HardcoverLibraryReader.ask(
            "mutation Progress($id: Int!, $object: DatesReadInput!) { update_user_book_read(id: $id, object: $object) { id error } }",
            variables: ["id": id, "object": object], session: session, transport: transport)
        _ = try refusal(in: data, "update_user_book_read")
    }
}

extension HardcoverChanges {
    /// A day as Hardcover takes it: "2026-11-25", by the calendar of this Mac.
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Says when a read was begun and finished, as this library has it. Only the
    /// dates given are changed; a finish is never said without being given.
    public static func dates(
        read id: Int, started: Date?, finished: Date?, calendar: Calendar = .current, session: HardcoverSession,
        transport: any AudibleTransport
    ) async throws {
        var object: [String: Any] = [:]
        if let started { object["started_at"] = day(started, calendar: calendar) }
        if let finished { object["finished_at"] = day(finished, calendar: calendar) }
        guard !object.isEmpty else { return }
        let data = try await HardcoverLibraryReader.ask(
            "mutation Dates($id: Int!, $object: DatesReadInput!) { update_user_book_read(id: $id, object: $object) { id error } }",
            variables: ["id": id, "object": object], session: session, transport: transport)
        guard let answer = data["update_user_book_read"] as? [String: Any] else { throw HardcoverError.unreadable }
        if let error = answer["error"] as? String, !error.isEmpty { throw HardcoverError.refused(200, error) }
    }
}

/// What keeping one book in step with Hardcover would change, on either side: worked
/// out from how the book stands here, how it stands there, and how each stood when
/// the two were last put in step. Nothing is changed by working it out.
public enum HardcoverPlan {
    /// How a book stands in this library.
    public struct Here: Equatable, Sendable {
        public var status: ReadStatus
        /// 0 for no rating, else 1 to 5.
        public var rating: Int

        public init(status: ReadStatus, rating: Int) {
            self.status = status
            self.rating = rating
        }
    }

    /// How a book stood on both sides when they were last put in step.
    public struct Before: Codable, Equatable, Sendable {
        public var here: ReadStatus
        public var hereRating: Int
        public var there: HardcoverStatus?
        public var thereRating: Double?

        public init(here: ReadStatus, hereRating: Int, there: HardcoverStatus?, thereRating: Double?) {
            self.here = here
            self.hereRating = hereRating
            self.there = there
            self.thereRating = thereRating
        }
    }

    public enum Change: Equatable, Sendable {
        /// The book is not in the Hardcover library: it would be added, so.
        case add(status: HardcoverStatus, rating: Double?)
        case statusThere(from: HardcoverStatus?, to: HardcoverStatus)
        case ratingThere(from: Double?, to: Double)
        case statusHere(from: ReadStatus, to: ReadStatus)
        case ratingHere(from: Int, to: Int)
        /// Both sides have a rating and they differ: neither is changed, and the owner is told.
        case ratingsDiffer(here: Int, there: Double)
    }

    public static func there(for status: ReadStatus) -> HardcoverStatus {
        switch status {
        case .unread: .wantToRead
        case .inProgress: .reading
        case .finished: .read
        case .didNotFinish: .didNotFinish
        }
    }

    /// What a status on Hardcover is here; nil for one this library has no word for.
    public static func here(for status: HardcoverStatus) -> ReadStatus? {
        switch status {
        case .wantToRead: .unread
        case .reading, .paused: .inProgress
        case .read: .finished
        case .didNotFinish: .didNotFinish
        case .ignored: nil
        }
    }


    public static func changes(here: Here, there: HardcoverOwnedBook?, before: Before? = nil) -> [Change] {
        guard let there else {
            return [.add(status: Self.there(for: here.status), rating: here.rating > 0 ? Double(here.rating) : nil)]
        }
        var changes: [Change] = []
        // Which side has moved since the two were last in step: that side is followed.
        let hereMoved = before.map { $0.here != here.status }
        let thereMoved = before.map { $0.there != there.status }
        let thereAsHere = there.status.flatMap(Self.here(for:))
        if thereAsHere != here.status {
            if hereMoved == true, thereMoved == false {
                changes.append(.statusThere(from: there.status, to: Self.there(for: here.status)))
            } else if thereMoved == true, hereMoved == false {
                if let thereAsHere { changes.append(.statusHere(from: here.status, to: thereAsHere)) }
            } else if hereMoved == nil || (hereMoved == true && thereMoved == true) {
                // Never put in step before, or both moved: the side further along is followed,
                // so that nothing read is ever marked unread by this.
                if let thereAsHere {
                    if here.status.rank > thereAsHere.rank {
                        changes.append(.statusThere(from: there.status, to: Self.there(for: here.status)))
                    } else if thereAsHere.rank > here.status.rank {
                        changes.append(.statusHere(from: here.status, to: thereAsHere))
                    } else if thereAsHere == .didNotFinish {
                        // As far along, but given up on says more than being read.
                        changes.append(.statusHere(from: here.status, to: .didNotFinish))
                    } else if here.status == .didNotFinish {
                        changes.append(.statusThere(from: there.status, to: .didNotFinish))
                    }
                } else if here.status == .finished {
                    // Set aside there, finished here: finished is the later word.
                    changes.append(.statusThere(from: there.status, to: .read))
                }
            }
        }
        // Ratings: here whole stars, there halves. A half there that rounds to the stars here is the same rating.
        let thereRating = there.rating
        let same = thereRating.map { Int($0.rounded()) == here.rating && here.rating > 0 } ?? (here.rating == 0)
        if !same {
            let hereRated = before.map { $0.hereRating != here.rating }
            let thereRated = before.map { $0.thereRating != thereRating }
            if here.rating > 0, thereRating == nil {
                changes.append(.ratingThere(from: nil, to: Double(here.rating)))
            } else if here.rating == 0, let thereRating {
                changes.append(.ratingHere(from: 0, to: max(1, Int(thereRating.rounded()))))
            } else if let thereRating {
                if hereRated == true, thereRated == false {
                    changes.append(.ratingThere(from: thereRating, to: Double(here.rating)))
                } else if thereRated == true, hereRated == false {
                    changes.append(.ratingHere(from: here.rating, to: max(1, Int(thereRating.rounded()))))
                } else {
                    changes.append(.ratingsDiffer(here: here.rating, there: thereRating))
                }
            }
        }
        return changes
    }
}
