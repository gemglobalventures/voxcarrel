import Foundation

/// What checking a series came to.
public enum SeriesCheckOutcome: Equatable, Sendable {
    /// A list to keep, how it came to be the series' list, and for a fallback the
    /// source that was passed over.
    case keep(SeriesList, origin: SeriesLinkOrigin, fellFrom: SeriesPass?)
    /// Several series it could be, of one source: the owner says which. `passed` are
    /// the sources passed over before that one.
    case choose([SeriesCandidate], passed: [SeriesPass])
    /// No source gave a list. What is stored stays as it was.
    case nothing(passed: [SeriesPass])
}

/// Checking a series against the sources that may be asked: which are asked, in what
/// order, and when the next is asked. Reads and stores nothing itself.
public enum SeriesCheck {
    /// The sources to ask, in order, and how a list they give came to be.
    ///
    /// A series never checked asks every source that may be asked. Changing a series
    /// from one source's list to another's loses what the owner hid, so a check again
    /// keeps to the list's own source: a list the owner chose, to that source and no
    /// other; the first source's list, to that source while it may be asked. Only a
    /// list that was itself a fallback is checked from the top, so that the series
    /// returns to the first source when it answers again.
    ///
    /// - Parameter allowed: The sources that may be asked, in the order to ask.
    /// - Parameter chosenByHand: The source the owner asked for just now.
    /// - Returns: `origin` is `.chosen` for a list that is the owner's choice, and
    ///   `.first` otherwise: `run` then says whether it was the first or a fallback.
    public static func plan(stored: SeriesLink?, allowed: [SeriesSource], chosenByHand: SeriesSource?)
        -> (sources: [SeriesSource], origin: SeriesLinkOrigin)
    {
        if let chosenByHand { return (allowed.filter { $0 == chosenByHand }, .chosen) }
        guard let stored else { return (allowed, .first) }
        switch stored.origin {
        case .chosen: return (allowed.filter { $0 == stored.source }, .chosen)
        case .first: return (allowed.contains(stored.source) ? [stored.source] : allowed, .first)
        case .fallback: return (allowed, .first)
        }
    }

    /// Asks each source in turn and stops at the first that has the series: its list is
    /// kept, or its several series are the owner's to choose between. A source that
    /// cannot be asked, knows no such series or has an empty list is passed over.
    ///
    /// A source after the first finds the series by its name, which another series may
    /// share: its list is kept only when `matches` says it holds a book of the
    /// library's. The first source's list, and one the owner chose, is kept regardless.
    ///
    /// - Parameter origin: `plan`'s.
    /// - Throws: `CancellationError`; nothing else.
    public static func run(
        _ sources: [any SeriesListSource], query: SeriesQuery, origin: SeriesLinkOrigin,
        matches: @Sendable (SeriesList) -> Bool
    ) async throws -> SeriesCheckOutcome {
        var passed: [SeriesPass] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            do {
                switch try await source.find(query) {
                case .none:
                    passed.append(SeriesPass(source: source.source, reason: .noSeries))
                case .several(let candidates):
                    return .choose(candidates, passed: passed)
                case .one(let candidate):
                    let list = try await source.list(candidate)
                    if list.editions.isEmpty {
                        passed.append(SeriesPass(source: source.source, reason: .emptyList))
                    } else if index > 0, origin != .chosen, !matches(list) {
                        passed.append(SeriesPass(source: source.source, reason: .noMatch))
                    } else {
                        let kept = kept(after: passed, planned: origin)
                        return .keep(list, origin: kept.origin, fellFrom: kept.fellFrom)
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                passed.append(SeriesPass(source: source.source, reason: reason(for: error)))
            }
        }
        return .nothing(passed: passed)
    }

    /// How a list is kept, given the sources passed over before the one that gave it.
    /// Of those, the one kept with the list is the first, unless a source was passed
    /// for want of linking: that is the one the owner can do something about.
    public static func kept(after passed: [SeriesPass], planned: SeriesLinkOrigin)
        -> (origin: SeriesLinkOrigin, fellFrom: SeriesPass?)
    {
        if planned == .chosen { return (.chosen, nil) }
        guard let first = passed.first else { return (.first, nil) }
        return (.fallback, passed.first { $0.reason == .needsLinking } ?? first)
    }

    /// Whether a list holds a book of the library's: one of its entries is matched by
    /// one of these books, as the series' books are matched with a stored list.
    public static func holds(_ list: SeriesList, anyOf books: [LibrarySeriesBook]) -> Bool {
        !SeriesMatch.match(SeriesMatch.entries(from: list.editions, preferring: [], folding: list.folds), with: books).owned.isEmpty
    }

    /// Why a source that threw this is passed over.
    public static func reason(for error: any Error) -> SeriesPassReason {
        switch error {
        case LookupError.notReachable, HardcoverError.notReachable: .notReached
        case LookupError.refused, HardcoverError.refused: .refused
        case HardcoverError.signedOut: .needsLinking
        default: .unreadable
        }
    }

    // MARK: The words

    /// One sentence for a source that was passed over.
    static func sentence(_ pass: SeriesPass) -> String {
        switch pass.reason {
        case .notReached, .refused, .unreadable: "\(pass.source.title) did not answer."
        case .noSeries, .emptyList, .noMatch: "\(pass.source.title) does not list this series."
        case .needsLinking: "\(pass.source.title) needs linking again."
        }
    }

    /// For a list kept because an earlier source was passed over: whose it is and why,
    /// in one line. Nil for any other list.
    public static func headerNote(for link: SeriesLink) -> String? {
        guard link.origin == .fallback, let pass = link.fellFrom else { return nil }
        return "\(sentence(pass)) This list is \(link.source.title)'s."
    }

    /// What to say when no source gave a list: each source that was asked, in order.
    public static func alert(passed: [SeriesPass], hadList: Bool) -> String {
        (passed.map(sentence) + (hadList ? ["The list you had is unchanged."] : [])).joined(separator: " ")
    }
}
