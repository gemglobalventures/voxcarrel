import Foundation

/// Looks comics up in the Grand Comics Database (comics.org), a catalogue of comics
/// kept by volunteers. A result is one issue. Its data is under the Creative Commons
/// Attribution-ShareAlike 4.0 licence.
///
/// What is sent: the series' name and the issue's number, as part of the address
/// asked. Nothing else of the book or the library. No cover is taken from it: its
/// pictures are not given to a program that asks for them (tried 2026-11-30). It is asked without an account,
/// which its keepers allow for now and limit to a few questions an hour.
public struct GCDProvider: LookupProvider {
    public let source = LookupSource.gcd
    private let http: any HTTPFetching
    private let limit: Int

    static let host = "www.comics.org"
    /// The fewest pages a collected volume has: what has fewer is an issue. The list a
    /// search gives says nothing else of which a result is.
    static let collectedPages = 60.0
    static let maxBytes = 2_000_000

    public init(http: any HTTPFetching, limit: Int = 12) {
        self.http = http
        self.limit = limit
    }

    public func search(_ query: LookupQuery) async throws -> [LookupCandidate] {
        // It finds an issue by its series and number together: with no number there is
        // nothing to ask it.
        guard let comic = query.comic, let name = Self.forPath(comic.series), let number = comic.number.flatMap(Self.forPath)
        else { return [] }
        let data = try await get("/api/series/name/\(name)/issue/\(number)/")
        guard let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = page["results"] as? [[String: Any]]
        else { throw LookupError.unreadable }
        let found = results.compactMap { Self.candidate(fromListed: $0, collected: comic.isCollected) }
        return Array(Self.ordered(found, for: comic).prefix(limit))
    }

    public func details(for candidate: LookupCandidate) async throws -> LookupCandidate {
        guard candidate.source == .gcd, let id = Int(candidate.id.dropFirst("gcd:".count)) else { return candidate }
        let data = try await get("/api/issue/\(id)/")
        guard let issue = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LookupError.unreadable
        }
        return Self.candidate(fromIssue: issue, listed: candidate)
    }

    // MARK: Asking

    /// A name as one part of an address: what cannot stand there is taken out or
    /// written as the address wants it. Nil for a name with nothing left.
    static func forPath(_ text: String) -> String? {
        let plain = text.replacingOccurrences(of: "/", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%;")
        guard !plain.isEmpty, plain != ".", plain != "..",
              let encoded = plain.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        return encoded
    }

    private func get(_ path: String) async throws -> Data {
        guard let url = URL(string: "https://\(Self.host)\(path)") else { throw LookupError.unreadable }
        let answer = try await http.get(
            url, headers: ["Accept": "application/json", "User-Agent": "VoxCarrel/0.1 (https://voxcarrel.com)"],
            maxBytes: Self.maxBytes, redirectHosts: [Self.host])
        guard answer.status == 200 else { throw LookupError.refused(status: answer.status) }
        return answer.data
    }

    // MARK: What it says, as the library keeps a comic

    /// "Saga (2012 series)" as the name and the year the run began.
    static func series(_ text: String) -> (name: String, year: Int?) {
        guard let found = text.range(of: #"\s*\((\d{4}) series\)\s*$"#, options: .regularExpression) else {
            return (text.trimmingCharacters(in: .whitespaces), nil)
        }
        let year = Int(text[found].filter(\.isNumber))
        return (String(text[text.startIndex..<found.lowerBound]).trimmingCharacters(in: .whitespaces), year)
    }

    /// The issues of the series that was asked for first: of that name exactly, then of
    /// the run asked for; the others as they came. It finds every series whose name
    /// has the words in it.
    static func ordered(_ found: [LookupCandidate], for comic: ComicQuery) -> [LookupCandidate] {
        func rank(_ candidate: LookupCandidate) -> Int {
            let series = candidate.metadata.series ?? ""
            let name = ComicQuery(metadata: candidate.metadata)
            let sameName = name?.series.compare(comic.series, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            let sameRun = comic.yearBegan != nil && name?.yearBegan == comic.yearBegan
            // Asked for a volume, the volumes come before the issues of the same number.
            let wrongKind = comic.isCollected && candidate.metadata.seriesNumber.flatMap(ComicName.volume(in:)) == nil
            return (sameName ? 0 : 4) + (sameRun || comic.yearBegan == nil ? 0 : 2) + (wrongKind ? 1 : 0) + (series.isEmpty ? 8 : 0)
        }
        return found.enumerated().sorted { a, b in
            (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
    }

    /// One line of what a search finds. A variant of an issue is not given: the issue is.
    static func candidate(fromListed item: [String: Any], collected: Bool) -> LookupCandidate? {
        guard let address = item["api_url"] as? String, let id = issueId(in: address),
              let named = (item["series_name"] as? String)?.nonBlank
        else { return nil }
        if let variant = item["variant_of"], !(variant is NSNull), (variant as? String)?.nonBlank != nil { return nil }
        let (name, began) = series(named)
        var metadata = BookMetadata()
        metadata.series = ComicDetails.seriesName(name, volume: began)
        if let number = (item["descriptor"] as? String)?.nonBlank {
            // Asked for a collected volume, the series' issue of the same number comes
            // back beside it: what is too thin to be a volume is kept as an issue.
            let pages = (item["page_count"] as? String).flatMap(Double.init)
            let isVolume = collected && (pages.map { $0 >= collectedPages } ?? true)
            metadata.seriesNumber = self.number(number, collected: isVolume)
        }
        metadata.title = ComicDetails.title(series: name, number: metadata.seriesNumber)
        let said = [named, (item["publication_date"] as? String)?.nonBlank].compactMap { $0 }
        return LookupCandidate(
            id: "gcd:\(id)", source: .gcd, metadata: metadata, note: said.joined(separator: " · "), hasMoreDetails: true)
    }

    /// The whole of one issue. What the list said stands where the issue says nothing.
    static func candidate(fromIssue issue: [String: Any], listed: LookupCandidate) -> LookupCandidate {
        var candidate = listed
        var metadata = listed.metadata
        let collected = (listed.metadata.seriesNumber).flatMap(ComicName.volume(in:)) != nil
        var name: String?
        if let named = (issue["series_name"] as? String)?.nonBlank {
            let (plain, began) = series(named)
            name = plain
            metadata.series = ComicDetails.seriesName(plain, volume: began)
        }
        if let number = ((issue["number"] as? String)?.nonBlank ?? (issue["descriptor"] as? String)?.nonBlank) {
            metadata.seriesNumber = self.number(number, collected: collected)
        }
        let stories = (issue["story_set"] as? [[String: Any]] ?? []).filter { ($0["type"] as? String) == "comic story" }
        let ownTitle = (issue["title"] as? String)?.nonBlank ?? stories.lazy.compactMap { ($0["title"] as? String)?.nonBlank }.first
        if let ownTitle {
            metadata.title = ownTitle
        } else if let name {
            metadata.title = ComicDetails.title(series: name, number: metadata.seriesNumber)
        }
        var writers: [String] = []
        for story in stories {
            for writer in people(story["script"] as? String) where !writers.contains(writer) { writers.append(writer) }
        }
        if !writers.isEmpty { metadata.authors = writers }
        metadata.publisher = (issue["indicia_publisher"] as? String)?.nonBlank ?? metadata.publisher
        metadata.year = MetronProvider.year(of: issue["key_date"]) ?? metadata.year
        metadata.isbn = (issue["isbn"] as? String).flatMap(LookupText.isbn) ?? metadata.isbn
        var genres: [String] = []
        for story in stories {
            for genre in ((story["genre"] as? String) ?? "").split(separator: ";") {
                let name = genre.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !genres.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                    genres.append(name.prefix(1).uppercased() + name.dropFirst())
                }
            }
        }
        if !genres.isEmpty {
            metadata.genres = genres
            metadata.genreSource = genres.joined(separator: ", ")
        }
        candidate.metadata = metadata
        let pages = (issue["page_count"] as? String).flatMap(Double.init).map { "\($0.rounded().plainText) pages" }
        let said = [(issue["publication_date"] as? String)?.nonBlank, (issue["price"] as? String)?.nonBlank, pages]
            .compactMap { $0 }
        if !said.isEmpty { candidate.note = said.joined(separator: " · ") }
        candidate.hasMoreDetails = false
        candidate.edition = EditionFacts(publisher: metadata.publisher, year: metadata.year)
        return candidate
    }

    /// A number as the library keeps it: an issue's plainly, a collected volume's as a volume's.
    static func number(_ text: String, collected: Bool) -> String {
        let whole = text.split(separator: " ").first.map(String.init) ?? text
        let plain = whole.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) ? ComicName.plain(whole) : text
        return collected ? ComicName.volumeNumber(plain) : plain
    }

    /// The people a credit names: "Brian K. Vaughan (credited); Someone Else (as S. E.)"
    /// gives the two names. What is no one's name ("None", "?", "typeset") is left out.
    static func people(_ credit: String?) -> [String] {
        (credit ?? "").split(separator: ";").compactMap { part in
            let name = part.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let none = ["none", "?", "typeset", "various", "unknown", "anonymous"]
            return name.isEmpty || none.contains(name.lowercased()) ? nil : name
        }
    }

    /// The number of the issue an address of its own is for.
    static func issueId(in address: String) -> Int? {
        guard let url = URL(string: address), url.host?.lowercased() == host else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 3, parts[0] == "api", parts[1] == "issue" else { return nil }
        return Int(parts[2])
    }

}
