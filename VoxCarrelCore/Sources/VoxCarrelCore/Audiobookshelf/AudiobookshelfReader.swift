import Foundation

/// An Audiobookshelf server the owner has signed in to: where it is, and what it is asked with.
public struct AudiobookshelfServer: Equatable, Sendable {
    public var address: URL
    /// An access token from signing in, or an API key: either is sent the same way.
    public var token: String

    public init(address: URL, token: String) {
        self.address = address
        self.token = token
    }
}

public enum AudiobookshelfError: Error, Equatable, Sendable {
    /// There was no answer at the address.
    case notReachable
    /// Something answered, and it is not an Audiobookshelf server.
    case notAudiobookshelf
    /// The server has not been set up yet: it has no account to sign in to.
    case notSetUp
    /// The name and password, or the key, were refused.
    case wrongSignIn
    /// The account may not do this: download, most likely.
    case notAllowed
    /// The server answered with something this cannot read.
    case unreadable
}

/// What a server says of itself before anyone signs in.
public struct AudiobookshelfStatus: Equatable, Sendable {
    public var version: String

    public init(version: String) {
        self.version = version
    }
}

public struct AudiobookshelfLibrary: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// False for a library of podcasts, which is not read.
    public var isBooks: Bool

    public init(id: String, name: String, isBooks: Bool) {
        self.id = id
        self.name = name
        self.isBooks = isBooks
    }
}

/// A book as the server's list has it: enough to show and to match, not its files.
public struct AudiobookshelfListed: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// The authors as one line, as the list gives them.
    public var author: String
    public var asin: String?
    public var isbn: String?
    /// The size of all the item's files, in bytes.
    public var size: Int64
    public var audioFiles: Int
    public var hasEbook: Bool

    public init(id: String, title: String, author: String, asin: String?, isbn: String?, size: Int64, audioFiles: Int, hasEbook: Bool) {
        self.id = id
        self.title = title
        self.author = author
        self.asin = asin
        self.isbn = isbn
        self.size = size
        self.audioFiles = audioFiles
        self.hasEbook = hasEbook
    }
}

/// One file of a book on the server.
public struct AudiobookshelfFile: Equatable, Sendable {
    /// What the server calls the file: the name it is asked for by.
    public var ino: String
    public var name: String
    public var size: Int64
    public var isEbook: Bool

    public init(ino: String, name: String, size: Int64, isEbook: Bool) {
        self.ino = ino
        self.name = name
        self.size = size
        self.isEbook = isEbook
    }
}

/// A book in full: its details and the files that are the book.
public struct AudiobookshelfBook: Equatable, Identifiable, Sendable {
    public var id: String
    public var metadata: BookMetadata
    public var tags: [String]
    /// The audio files in their order, then the ebook when there is one.
    public var files: [AudiobookshelfFile]
    public var hasCover: Bool
    public var addedAt: Date?

    public init(id: String, metadata: BookMetadata, tags: [String], files: [AudiobookshelfFile], hasCover: Bool, addedAt: Date?) {
        self.id = id
        self.metadata = metadata
        self.tags = tags
        self.files = files
        self.hasCover = hasCover
        self.addedAt = addedAt
    }
}

/// How far the signed-in listener has got in one book.
public struct AudiobookshelfProgress: Equatable, Sendable {
    public var itemId: String
    /// Seconds from the start of the audio.
    public var seconds: Double
    public var isFinished: Bool
    public var startedAt: Date?
    public var finishedAt: Date?

    public init(itemId: String, seconds: Double, isFinished: Bool, startedAt: Date?, finishedAt: Date?) {
        self.itemId = itemId
        self.seconds = seconds
        self.isFinished = isFinished
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

public struct AudiobookshelfBookmark: Equatable, Sendable {
    public var itemId: String
    public var title: String
    public var seconds: Double
    public var madeAt: Date?

    public init(itemId: String, title: String, seconds: Double, madeAt: Date?) {
        self.itemId = itemId
        self.title = title
        self.seconds = seconds
        self.madeAt = madeAt
    }
}

/// What the server knows of the signed-in listener.
public struct AudiobookshelfListener: Equatable, Sendable {
    /// By the item's id. Podcast episodes are left out.
    public var progress: [String: AudiobookshelfProgress]
    /// By the item's id, each in the book's order.
    public var bookmarks: [String: [AudiobookshelfBookmark]]
    /// Whether the account may download files.
    public var canDownload: Bool

    public init(progress: [String: AudiobookshelfProgress], bookmarks: [String: [AudiobookshelfBookmark]], canDownload: Bool) {
        self.progress = progress
        self.bookmarks = bookmarks
        self.canDownload = canDownload
    }
}

/// Reads an Audiobookshelf server: what it is, its libraries, its books and what the
/// signed-in listener has done with them. It asks and never changes anything there.
public enum AudiobookshelfReader {
    /// How many books a page of the list asks for.
    static let pageSize = 100

    /// The address as typed, made into one that can be asked: "books.example.com" is
    /// taken as https, a bare address on the local network or with a port as http
    /// when it says neither. Nil for what is no address.
    public static func address(from typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, !text.contains(" "), !text.hasSuffix(":") else { return nil }
        if !text.lowercased().hasPrefix("http://"), !text.lowercased().hasPrefix("https://") {
            let host = text.split(separator: "/").first.map(String.init) ?? text
            let name = host.split(separator: ":").first.map(String.init) ?? host
            let isLocal = host.contains(":") || !name.contains(".") || name.hasSuffix(".local")
                || name.allSatisfy { $0.isNumber || $0 == "." }
            text = (isLocal ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    // MARK: Asking

    private static func request(_ path: String, query: [URLQueryItem] = [], at address: URL, token: String? = nil) -> URLRequest {
        var components = URLComponents(url: address, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + path
        components.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: components.url ?? address)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func ask(_ request: URLRequest, transport: any AudibleTransport) async throws -> [String: Any] {
        let answer: (data: Data, status: Int)
        do { answer = try await transport.send(request) } catch { throw AudiobookshelfError.notReachable }
        switch answer.status {
        case 200: break
        case 401: throw AudiobookshelfError.wrongSignIn
        case 403: throw AudiobookshelfError.notAllowed
        default: throw AudiobookshelfError.unreadable
        }
        guard let object = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any] else {
            throw AudiobookshelfError.unreadable
        }
        return object
    }

    private static func get(_ path: String, query: [URLQueryItem] = [], of server: AudiobookshelfServer, transport: any AudibleTransport)
        async throws -> [String: Any]
    {
        try await ask(request(path, query: query, at: server.address, token: server.token), transport: transport)
    }

    // MARK: The server and signing in

    /// What is at the address, asked without signing in.
    public static func status(at address: URL, transport: any AudibleTransport) async throws -> AudiobookshelfStatus {
        let answer: [String: Any]
        do {
            answer = try await ask(request("/status", at: address), transport: transport)
        } catch AudiobookshelfError.notReachable {
            throw AudiobookshelfError.notReachable
        } catch {
            throw AudiobookshelfError.notAudiobookshelf
        }
        // An older server names no app; it still says whether it has been set up.
        guard answer["app"] as? String == "audiobookshelf" || answer["isInit"] is Bool else {
            throw AudiobookshelfError.notAudiobookshelf
        }
        if answer["isInit"] as? Bool == false { throw AudiobookshelfError.notSetUp }
        return AudiobookshelfStatus(version: answer["serverVersion"] as? String ?? "")
    }

    /// Signs in with a name and password and gives the token to ask with. Neither is
    /// kept by this; the token of a newer server lasts an hour.
    public static func signIn(
        at address: URL, username: String, password: String, transport: any AudibleTransport
    ) async throws -> AudiobookshelfServer {
        var request = request("/login", at: address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let answer = try await ask(request, transport: transport)
        let user = answer["user"] as? [String: Any] ?? [:]
        // A server before access tokens gives only the old one, which does not run out.
        guard let token = (user["accessToken"] as? String) ?? (user["token"] as? String), !token.isEmpty else {
            throw AudiobookshelfError.unreadable
        }
        return AudiobookshelfServer(address: address, token: token)
    }

    // MARK: Libraries and books

    public static func libraries(of server: AudiobookshelfServer, transport: any AudibleTransport) async throws -> [AudiobookshelfLibrary] {
        let answer = try await get("/api/libraries", of: server, transport: transport)
        guard let libraries = answer["libraries"] as? [[String: Any]] else { throw AudiobookshelfError.unreadable }
        return libraries.compactMap { library in
            guard let id = library["id"] as? String else { return nil }
            return AudiobookshelfLibrary(
                id: id, name: library["name"] as? String ?? "", isBooks: library["mediaType"] as? String == "book")
        }
    }

    /// Every book of a library as its list has it, a page at a time.
    public static func listed(
        in libraryId: String, of server: AudiobookshelfServer, transport: any AudibleTransport
    ) async throws -> [AudiobookshelfListed] {
        var found: [AudiobookshelfListed] = []
        var page = 0
        while true {
            try Task.checkCancellation()
            let answer = try await get(
                "/api/libraries/\(libraryId)/items",
                query: [URLQueryItem(name: "limit", value: String(pageSize)), URLQueryItem(name: "page", value: String(page))],
                of: server, transport: transport)
            guard let results = answer["results"] as? [[String: Any]] else { throw AudiobookshelfError.unreadable }
            found += results.compactMap(listed)
            let total = int(answer["total"]) ?? 0
            page += 1
            if results.isEmpty || Int64(page * pageSize) >= total { break }
        }
        return found
    }

    private static func listed(_ item: [String: Any]) -> AudiobookshelfListed? {
        guard let id = item["id"] as? String, item["mediaType"] as? String ?? "book" == "book" else { return nil }
        let media = item["media"] as? [String: Any] ?? [:]
        let metadata = media["metadata"] as? [String: Any] ?? [:]
        return AudiobookshelfListed(
            id: id, title: text(metadata["title"]) ?? "", author: text(metadata["authorName"]) ?? "",
            asin: text(metadata["asin"]), isbn: text(metadata["isbn"]), size: int(item["size"]) ?? int(media["size"]) ?? 0,
            audioFiles: Int(int(media["numAudioFiles"]) ?? 0), hasEbook: text(media["ebookFormat"]) != nil)
    }

    /// One book in full.
    public static func book(_ id: String, of server: AudiobookshelfServer, transport: any AudibleTransport) async throws -> AudiobookshelfBook {
        let item = try await get("/api/items/\(id)", query: [URLQueryItem(name: "expanded", value: "1")], of: server, transport: transport)
        guard let media = item["media"] as? [String: Any], let said = media["metadata"] as? [String: Any] else {
            throw AudiobookshelfError.unreadable
        }
        var metadata = BookMetadata(
            title: text(said["title"]) ?? "",
            authors: (said["authors"] as? [[String: Any]] ?? []).compactMap { text($0["name"]) })
        metadata.subtitle = text(said["subtitle"])
        metadata.narrators = (said["narrators"] as? [Any] ?? []).compactMap(text)
        if let series = (said["series"] as? [[String: Any]])?.first {
            metadata.series = text(series["name"])
            metadata.seriesNumber = text(series["sequence"])
        }
        metadata.genres = (said["genres"] as? [Any] ?? []).compactMap(text)
        metadata.year = text(said["publishedYear"]).flatMap { Int($0.prefix(4)) }
        metadata.publisher = text(said["publisher"])
        metadata.summary = text(said["descriptionPlain"]) ?? text(said["description"])
        metadata.language = text(said["language"])
        metadata.isbn = text(said["isbn"])
        metadata.asin = text(said["asin"])
        if let seconds = media["duration"] as? Double, seconds > 0 { metadata.durationSeconds = seconds }

        let audio = (media["audioFiles"] as? [[String: Any]] ?? [])
            .filter { $0["exclude"] as? Bool != true }
            .sorted { (int($0["index"]) ?? 0) < (int($1["index"]) ?? 0) }
        var files = audio.compactMap { file($0, isEbook: false) }
        if let ebook = media["ebookFile"] as? [String: Any], let file = file(ebook, isEbook: true) { files.append(file) }
        return AudiobookshelfBook(
            id: id, metadata: metadata, tags: (media["tags"] as? [Any] ?? []).compactMap(text), files: files,
            hasCover: text(media["coverPath"]) != nil, addedAt: date(item["addedAt"]))
    }

    private static func file(_ said: [String: Any], isEbook: Bool) -> AudiobookshelfFile? {
        let about = said["metadata"] as? [String: Any] ?? [:]
        guard let ino = text(said["ino"]), let name = text(about["filename"]) else { return nil }
        return AudiobookshelfFile(ino: ino, name: name, size: int(about["size"]) ?? 0, isEbook: isEbook)
    }

    // MARK: The listener

    /// What the signed-in listener has heard and marked.
    public static func listener(of server: AudiobookshelfServer, transport: any AudibleTransport) async throws -> AudiobookshelfListener {
        let me = try await get("/api/me", of: server, transport: transport)
        var progress: [String: AudiobookshelfProgress] = [:]
        for said in me["mediaProgress"] as? [[String: Any]] ?? [] {
            guard let id = text(said["libraryItemId"]), text(said["episodeId"]) == nil else { continue }
            progress[id] = AudiobookshelfProgress(
                itemId: id, seconds: said["currentTime"] as? Double ?? 0, isFinished: said["isFinished"] as? Bool ?? false,
                startedAt: date(said["startedAt"]), finishedAt: date(said["finishedAt"]))
        }
        var bookmarks: [String: [AudiobookshelfBookmark]] = [:]
        for said in me["bookmarks"] as? [[String: Any]] ?? [] {
            guard let id = text(said["libraryItemId"]), let seconds = said["time"] as? Double else { continue }
            bookmarks[id, default: []].append(
                AudiobookshelfBookmark(itemId: id, title: text(said["title"]) ?? "", seconds: seconds, madeAt: date(said["createdAt"])))
        }
        for id in bookmarks.keys { bookmarks[id]?.sort { $0.seconds < $1.seconds } }
        let permissions = me["permissions"] as? [String: Any] ?? [:]
        return AudiobookshelfListener(progress: progress, bookmarks: bookmarks, canDownload: permissions["download"] as? Bool ?? true)
    }

    // MARK: Files

    /// What asks the server for one file of a book, as it is on the server's disk.
    public static func fileRequest(_ file: AudiobookshelfFile, ofBook id: String, on server: AudiobookshelfServer) -> URLRequest {
        request("/api/items/\(id)/file/\(file.ino)/download", at: server.address, token: server.token)
    }

    /// The book's cover as the server keeps it; nil when it has none or will not give it.
    public static func cover(ofBook id: String, on server: AudiobookshelfServer, transport: any AudibleTransport) async -> Data? {
        var request = request("/api/items/\(id)/cover", query: [URLQueryItem(name: "raw", value: "1")], at: server.address, token: server.token)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        guard let answer = try? await transport.send(request), answer.status == 200, !answer.data.isEmpty else { return nil }
        return answer.data
    }

    // MARK: Reading what is said

    /// Text that says something; nil for none, for blank text and for what is no text.
    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func int(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }

    /// A moment the server gives in milliseconds.
    private static func date(_ value: Any?) -> Date? {
        guard let milliseconds = (value as? NSNumber)?.doubleValue, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }
}
