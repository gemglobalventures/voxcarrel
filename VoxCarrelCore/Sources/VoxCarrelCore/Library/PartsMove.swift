import Foundation

/// How the times of a book's sound changed when its parts were put in another order: what
/// turns a time in the whole book from before into the one the same sound has now.
public struct PartsMove: Codable, Equatable, Sendable {
    public var id: String
    public var bookId: Int64
    /// The parts' lengths, in the order before.
    var seconds: [Double]
    /// For each place now, which part before it is.
    var order: [Int]

    /// Times nearer than this are the same: adding lengths up in another order gives another
    /// last digit.
    private static let slack = 0.000_001

    /// Nil when a length is not a finite number above 0, the order is not of these parts,
    /// or it changes nothing.
    init?(id: String = UUID().uuidString, bookId: Int64, seconds: [Double], order: [Int]) {
        guard seconds.allSatisfy({ $0.isFinite && $0 > 0 }), order.sorted() == Array(seconds.indices),
              order != Array(seconds.indices)
        else { return nil }
        self.id = id
        self.bookId = bookId
        self.seconds = seconds
        self.order = order
    }

    /// One that is not of its parts is not read: its times would be no part's.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let move = PartsMove(
            id: try c.decode(String.self, forKey: .id), bookId: try c.decode(Int64.self, forKey: .bookId),
            seconds: try c.decode([Double].self, forKey: .seconds), order: try c.decode([Int].self, forKey: .order))
        else { throw DecodingError.dataCorruptedError(forKey: .order, in: c, debugDescription: "Not an order of these parts") }
        self = move
    }

    /// One part: where it began before, where it begins now, and its length.
    private struct Part {
        var before = 0.0, now = 0.0, length: Double
        /// Whether it was the last, and still is.
        var staysLast = false

        /// The time nearest to `time` that is in the part now, its end not included, counted in
        /// steps of which a second has this many. Nil when the part has none.
        func nearest(to time: Double, steps: Double) -> Double? {
            let first = ((now - slack) * steps).rounded(.up), last = ((now + length - slack) * steps).rounded(.up) - 1
            return first <= last ? min(max((time * steps).rounded(), first), last) / steps : nil
        }
    }

    /// The part a time is in. One where two parts meet is in the part that begins there, and
    /// one past the end of the book in the last.
    private func part(at time: Double) -> Part? {
        guard time.isFinite, time >= 0 else { return nil }
        var parts = seconds.map { Part(length: $0) }
        var next = 0.0
        for index in parts.indices {
            parts[index].before = next
            next += parts[index].length
        }
        next = 0
        for index in order {
            parts[index].now = next
            next += parts[index].length
        }
        if order.last == parts.count - 1 { parts[parts.count - 1].staysLast = true }
        return parts.last { $0.before <= time + Self.slack }
    }

    /// Where the sound that was at `time` is now. What is no time in the book is left as it is.
    ///
    /// A whole second stays one, as some players may read no fraction: it can be up to half a
    /// second off, and up to one at the edge of its part. Any other is to the millisecond.
    /// The time stays in its part whatever is rounded, or it would be at quite other sound.
    public func moved(_ time: Double) -> Double {
        guard let part = part(at: time) else { return time }
        let shift = part.now - part.before
        guard abs(shift) > Self.slack else { return time }
        // Moved by a whole number, so that two such times stay as far apart as they were.
        if time == time.rounded(), let whole = part.nearest(to: time + shift.rounded(), steps: 1) { return whole }
        return part.nearest(to: time + shift, steps: 1000) ?? part.now
    }

    /// As above for a passage, which keeps its length. One that ran on into the next part is
    /// cut where its own ends, as the sound after that is elsewhere now.
    public func moved(_ start: Double, end: Double?) -> (start: Double, end: Double?) {
        let now = moved(start)
        // Nothing came after the last part, and nothing does where it is still the last.
        guard let end, let part = part(at: start), !part.staysLast else { return (now, end) }
        let moved = now == start ? end : ((now + end - start) * 1000).rounded() / 1000
        return (now, min(moved, part.now + part.length))
    }

    /// What takes the times back.
    func inverse(id: String = UUID().uuidString) -> PartsMove {
        var back = self
        back.id = id
        back.seconds = order.map { seconds[$0] }
        for (place, part) in order.enumerated() { back.order[part] = place }
        return back
    }
}

/// An order of the parts of a book that had no mark to move: no length was read for it. Marks
/// made since are at times in this order, and undo takes them back with the parts.
struct PartsOrdered: Codable, Equatable, Sendable {
    var bookId: Int64
    /// For each place now, which part before it is (`PartsMove.order`).
    var order: [Int]
}

/// The marks an order of the parts moved: what undo needs to put them back exactly.
struct MarksMoved: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable {
        /// Its row.
        var id: Int64
        var from: Double, to: Double
        var fromEnd: Double?, toEnd: Double?
    }

    var move: PartsMove
    var highlights: [Mark]
    /// Of people other than the owner (`PatronMark`).
    var others: [Mark]
}
