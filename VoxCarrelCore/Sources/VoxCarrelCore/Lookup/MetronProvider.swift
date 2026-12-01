import Foundation

/// Looks comics up in Metron (metron.cloud), a database of comics kept by its
/// contributors, with the owner's own token. A result is one issue, or one collected
/// volume. Its data is under the Creative Commons Attribution-ShareAlike 4.0 licence.
///
/// What is sent: the series' name, the number, and the year or number of the run where
/// the library knows it. Nothing else of the book or the library.
public struct MetronProvider: LookupProvider {
    public let source = LookupSource.metron
    private let http: any HTTPFetching
    private let token: String
    private let limit: Int

    static let host = "metron.cloud"
    /// Where its cover pictures are served from.
    static let coverHost = "static.metron.cloud"
    static let maxBytes = 2_000_000

    public init(http: any HTTPFetching, token: String, limit: Int = 12) {
        self.http = http
        self.token = token
        self.limit = limit
    }

    public func search(_ query: LookupQuery) async throws -> [LookupCandidate] {
        guard let comic = query.comic, !comic.series.isBlank else { return [] }
        var items = [URLQueryItem(name: "series_name", value: comic.series.lookupTrimmed)]
        if let number = comic.number?.nonBlank { items.append(URLQueryItem(name: "number", value: number)) }
        if let year = comic.yearBegan { items.append(URLQueryItem(name: "series_year_began", value: String(year))) }
        if let volume = comic.volume { items.append(URLQueryItem(name: "series_volume", value: String(volume))) }
        var found = try await issues(matching: items)
        // A run the library has under another year, or none: asked again by the name and number alone.
        if found.isEmpty, comic.yearBegan != nil || comic.volume != nil {
            found = try await issues(matching: Array(items.prefix(comic.number?.nonBlank == nil ? 1 : 2)))
        }
        let ofTheKind = Self.kindFirst(found, collected: comic.isCollected)
        return Self.namedFirst(ofTheKind, series: comic.series).prefix(limit).compactMap(Self.candidate(fromListed:))
    }

    /// Metron keeps a comic's single issues and its collected volumes as series of one
    /// name, and tells them apart in what it calls each issue: "Saga (2012) #1" and
    /// "Saga TPB (2012) #1". Those of the kind asked for are put first, each side
    /// keeping Metron's order: a volume's lookup offers the trade before the issue of
    /// the same number, and an issue's the issue.
    static func kindFirst(_ items: [[String: Any]], collected: Bool) -> [[String: Any]] {
        func isOfTheKind(_ item: [String: Any]) -> Bool { saysCollected(item) == collected }
        return items.filter(isOfTheKind) + items.filter { !isOfTheKind($0) }
    }

    /// Whether what Metron calls an issue marks it as a collected volume: the words
    /// between its series' name and the year, "TPB", "HC" and the like. The name is
    /// left out of the reading, so that a series called "Trade Wars" is not one.
    static func saysCollected(_ item: [String: Any]) -> Bool {
        guard var label = (item["issue"] as? String)?.lowercased() else { return false }
        if let name = ((item["series"] as? [String: Any])?["name"] as? String)?.lowercased(), label.hasPrefix(name) {
            label.removeFirst(name.count)
        }
        var info = ComicInfo()
        info.format = label.prefix { $0 != "(" && $0 != "#" }.trimmingCharacters(in: .whitespaces)
        return info.isCollected
    }

    /// Metron answers with every series whose name has the words in it, in the order of
    /// their names: asked for "Saga", it lists the Clone Saga and twenty others before
    /// Saga itself. So the series of that very name are put first, each side keeping
    /// Metron's order, before the list is cut to its length.
    static func namedFirst(_ items: [[String: Any]], series: String) -> [[String: Any]] {
        let wanted = series.lookupTrimmed.lowercased()
        func isNamed(_ item: [String: Any]) -> Bool {
            ((item["series"] as? [String: Any])?["name"] as? String)?.lookupTrimmed.lowercased() == wanted
        }
        return items.filter(isNamed) + items.filter { !isNamed($0) }
    }

    public func details(for candidate: LookupCandidate) async throws -> LookupCandidate {
        guard candidate.source == .metron, let id = Int(candidate.id.dropFirst("metron:".count)) else { return candidate }
        let data = try await get("/api/issue/\(id)/", items: [])
        guard let issue = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LookupError.unreadable
        }
        return Self.candidate(fromIssue: issue, listed: candidate)
    }

    // MARK: Asking

    private func issues(matching items: [URLQueryItem]) async throws -> [[String: Any]] {
        let data = try await get("/api/issue/", items: items)
        guard let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = page["results"] as? [[String: Any]]
        else { throw LookupError.unreadable }
        return results
    }

    private func get(_ path: String, items: [URLQueryItem]) async throws -> Data {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = path
        if !items.isEmpty { components.queryItems = items }
        guard let url = components.url else { throw LookupError.unreadable }
        let answer = try await http.get(
            url, headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"],
            maxBytes: Self.maxBytes, redirectHosts: [Self.host])
        guard answer.status == 200 else { throw LookupError.refused(status: answer.status) }
        return answer.data
    }

    // MARK: What it says, as the library keeps a comic

    /// One line of a list of issues: what tells it from the others, with little else.
    static func candidate(fromListed item: [String: Any]) -> LookupCandidate? {
        guard let id = item["id"] as? Int, let series = item["series"] as? [String: Any],
              let name = (series["name"] as? String)?.nonBlank
        else { return nil }
        var metadata = BookMetadata()
        let number = (item["number"] as? String)?.nonBlank
        metadata.series = ComicDetails.seriesName(name, volume: series["year_began"] as? Int)
        metadata.seriesNumber = number.map(ComicName.plain)
        metadata.title = ComicDetails.title(series: name, number: metadata.seriesNumber)
        metadata.year = year(of: item["cover_date"])
        let cover = (item["image"] as? String).flatMap(coverURL)
        let said = [(item["issue"] as? String)?.nonBlank, (item["cover_date"] as? String)?.nonBlank].compactMap { $0 }
        return LookupCandidate(
            id: "metron:\(id)", source: .metron, metadata: metadata, coverURL: cover, thumbnailURL: cover,
            note: said.joined(separator: " · "), hasMoreDetails: true,
            edition: EditionFacts(year: metadata.year))
    }

    /// The whole of one issue. What the list said stands where the issue says nothing.
    static func candidate(fromIssue issue: [String: Any], listed: LookupCandidate) -> LookupCandidate {
        var candidate = listed
        var metadata = listed.metadata
        let series = issue["series"] as? [String: Any]
        let kind = ((series?["series_type"] as? [String: Any])?["name"] as? String)?.nonBlank
        var info = ComicInfo()
        info.format = kind
        let name = (series?["name"] as? String)?.nonBlank
        if let name {
            metadata.series = ComicDetails.seriesName(name, volume: series?["year_began"] as? Int)
        }
        if let number = (issue["number"] as? String)?.nonBlank {
            // A collected volume's number is a volume's, as it is for a file that says so of itself.
            metadata.seriesNumber = info.isCollected ? ComicName.volumeNumber(number) : ComicName.plain(number)
        }
        let collection = (issue["title"] as? String)?.nonBlank
        let story = (issue["name"] as? [String])?.compactMap(\.nonBlank).first
        if let title = collection ?? story {
            metadata.title = title
        } else if let name {
            metadata.title = ComicDetails.title(series: name, number: metadata.seriesNumber)
        }
        let credits = issue["credits"] as? [[String: Any]] ?? []
        var writers: [String] = []
        for credit in credits {
            guard let creator = (credit["creator"] as? String)?.nonBlank else { continue }
            let roles = (credit["role"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String)?.lowercased() }
            if roles.contains(where: { $0 == "writer" || $0 == "story" || $0 == "plot" || $0 == "script" }),
               !writers.contains(creator) {
                writers.append(creator)
            }
        }
        if !writers.isEmpty { metadata.authors = writers }
        metadata.publisher = ((issue["publisher"] as? [String: Any])?["name"] as? String)?.nonBlank ?? metadata.publisher
        metadata.year = year(of: issue["cover_date"]) ?? metadata.year
        metadata.summary = (issue["desc"] as? String)?.nonBlank ?? metadata.summary
        metadata.isbn = (issue["isbn"] as? String).flatMap(LookupText.isbn) ?? metadata.isbn
        let genres = (series?["genres"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String)?.nonBlank }
        if !genres.isEmpty {
            metadata.genres = genres
            metadata.genreSource = genres.joined(separator: ", ")
        }
        if let image = (issue["image"] as? String).flatMap(coverURL) {
            candidate.coverURL = image
            candidate.thumbnailURL = image
        }
        candidate.metadata = metadata
        let said = [
            kind, (issue["cover_date"] as? String)?.nonBlank,
            (issue["page"] as? Int).map { "\($0) pages" },
        ].compactMap { $0 }
        if !said.isEmpty { candidate.note = said.joined(separator: " · ") }
        candidate.hasMoreDetails = false
        candidate.edition = EditionFacts(publisher: metadata.publisher, year: metadata.year)
        return candidate
    }

    /// The year of a day written "2012-03-14".
    static func year(of value: Any?) -> Int? {
        guard let text = value as? String, text.count >= 4, let year = Int(text.prefix(4)), (1000...9999).contains(year)
        else { return nil }
        return year
    }

    /// A cover's address, when it is on one of Metron's own hosts over `https`.
    static func coverURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased(),
              host == Self.host || host == coverHost
        else { return nil }
        return url
    }
}
