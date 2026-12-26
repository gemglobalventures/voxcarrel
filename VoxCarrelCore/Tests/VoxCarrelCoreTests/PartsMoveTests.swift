import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// The bookmarks and marks of a book, which are kept by their time in the whole of it, when its
/// parts are put in another order: each keeps its part, and its place in that part.
@Suite struct PartsMoveTests {
    typealias F = LibraryFixture
    typealias Mark = (source: HighlightSource, sourceId: String)

    // MARK: A time

    static let lengths = [100.4, 50.3, 80.2]

    func move(_ order: [Int] = [1, 2, 0], _ seconds: [Double] = lengths) throws -> PartsMove {
        try #require(PartsMove(bookId: 1, seconds: seconds, order: order))
    }

    /// Where each part begins, by its place before, when the parts are in this order.
    func starts(_ seconds: [Double], _ order: [Int]) -> [Double] {
        var starts = [Double](repeating: 0, count: seconds.count), next = 0.0
        for part in order {
            starts[part] = next
            next += seconds[part]
        }
        return starts
    }

    func isNear(_ a: Double?, _ b: Double?, _ within: Double = 0.001) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a - b) <= within + 1e-9
    }

    @Test func AM71_aTimeKeepsItsPartAndItsOffset() throws {
        let move = try move()
        #expect(isNear(move.moved(10.25), 140.75, 0) && isNear(move.moved(100.4), 0, 0) && isNear(move.moved(0.5), 131, 0))
        #expect(isNear(move.moved(120.4), 20, 0) && isNear(move.moved(160.95), 60.55, 0))
        // Its exact place is 130.5.
        #expect(move.moved(0) == 131)
        // Where the part begins as before, nothing is rounded.
        #expect(try self.move([0, 2, 1]).moved(33.333_333_3) == 33.333_333_3)
    }

    @Test(arguments: [[1, 2, 0], [2, 1, 0], [0, 2, 1], [1, 0, 2], [2, 0, 1]])
    func AM71b_aWholeSecondStaysWholeAndInItsPart(order: [Int]) throws {
        let move = try move(order), before = starts(Self.lengths, [0, 1, 2]), after = starts(Self.lengths, order)
        for time in stride(from: 0.0, through: 230, by: 1) {
            let part = try #require(before.lastIndex { $0 <= time }), exact = after[part] + time - before[part]
            let now = move.moved(time)
            #expect(now == now.rounded() && abs(now - exact) <= 1, "\(time)")
            #expect(now >= after[part] && now < after[part] + Self.lengths[part], "\(time)")
        }
    }

    /// No whole second is in such a part, and the right sound matters more.
    @Test func AM71h_inAPartWithNoWholeSecondInItTheMarkStaysInThePart() throws {
        // The second part, from 0.8 to 1.3, is now from 20.3 to 20.8.
        let move = try move([2, 1, 0], [0.8, 0.5, 20.3])
        #expect(isNear(move.moved(1), 20.5, 0) && isNear(move.inverse().moved(20.5), 1, 0))
    }

    @Test func AM71c_aTimePastTheEndStaysWithTheLastPart() throws {
        let moved = try move()
        // The last part is now from 50.3 to 130.5.
        for time in [230.9, 231, 300, 300.5, 1e7] {
            let now = moved.moved(time)
            #expect(now > 129 && now < 130.5, "\(time)")
        }
        #expect(moved.moved(300) == 130)
        let still = try move([1, 0, 2])
        for time in [230.9, 231, 300, 300.123_45] { #expect(still.moved(time) == time) }
        #expect(still.moved(300, end: 310.5) == (300, 310.5))
        for move in [moved, still] {
            #expect(move.moved(-3) == -3 && move.moved(.nan).isNaN && move.moved(.infinity) == .infinity)
        }
    }

    @Test func AM71d_anEndIsCutWhereItsPartEnds() throws {
        let move = try move()
        let cut = move.moved(95.25, end: 104)
        #expect(isNear(cut.start, 225.75) && isNear(cut.end, 230.9))
        let inside = move.moved(10.25, end: 20.75)
        #expect(isNear(inside.start, 140.75) && isNear(inside.end, 151.25))
        let whole = move.moved(10, end: 20)
        #expect(whole.start == 141 && whole.end == 151)
        let none = move.moved(10.25, end: nil)
        #expect(isNear(none.start, 140.75) && none.end == nil)
        // The part begins as before, and what came after it does not.
        let stays = try self.move([0, 2, 1])
        #expect(stays.moved(33.333_333_3, end: 44.444_444_4) == (33.333_333_3, 44.444_444_4))
        #expect(isNear(stays.moved(95.25, end: 104).end, 100.4))
    }

    @Test func AM71e_theInverseTakesATimeBack() throws {
        let move = try move(), back = move.inverse()
        #expect(back.bookId == move.bookId && back.id != move.id)
        #expect(back.seconds == [50.3, 80.2, 100.4] && back.order == [2, 0, 1])
        for second in 0..<230 {
            for part in [0.25, 0.5, 0.75] {
                let time = Double(second) + part, now = move.moved(time)
                // One that comes to a whole second cannot be told from one that was whole.
                #expect(isNear(back.moved(now), time, now == now.rounded() ? 0.5 : 0.001), "\(time)")
            }
            let time = Double(second)
            guard [0, 100.4, 150.7, 230.9].allSatisfy({ abs($0 - time) > 1 }) else { continue }
            #expect(back.moved(move.moved(time)) == time)
        }
    }

    @Test func AM71f_noMoveIsMadeOfALengthThatIsNotOne() throws {
        func make(_ seconds: [Double], _ order: [Int]) -> PartsMove? { PartsMove(bookId: 1, seconds: seconds, order: order) }
        #expect(make([1, 2], [1, 0]) != nil)
        for wrong in [0, -1, .nan, .infinity] as [Double] { #expect(make([1, wrong], [1, 0]) == nil, "\(wrong)") }
        for order in [[0, 1], [1], [1, 1], [1, 2], [0, 1, 2], []] { #expect(make([1, 2], order) == nil, "\(order)") }
        #expect(make([], []) == nil)
    }

    /// What is read from the catalogue is held to the same.
    @Test func AM71g_aMoveThatIsNoneIsNotReadAsOne() throws {
        let move = try move()
        let data = try JSONEncoder().encode(move)
        #expect(try JSONDecoder().decode(PartsMove.self, from: data) == move)
        let wrong = Data(#"{"id":"a","bookId":1,"seconds":[1,2],"order":[1,7]}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(PartsMove.self, from: wrong) }
    }

    // MARK: The marks of a book

    let parts = PartsOrderTests()

    /// Every mark kept of any book, the owner's and other people's.
    struct Kept: Equatable {
        var highlights: [Highlight], others: [PatronMark]

        func at(_ sourceId: String) -> Highlight? { highlights.first { $0.sourceId == sourceId } }
    }

    func kept(_ f: F) throws -> Kept {
        Kept(
            highlights: try f.store.allHighlights(),
            others: try f.store.dbQueue.read { try PatronMark.fetchAll($0, sql: "SELECT * FROM patronMark ORDER BY id") })
    }

    /// The lengths of a book's parts as a player is told them, in the order they are in now.
    func seconds(_ f: F, _ id: Int64) throws -> [Double] {
        try parts.rows(f, id).map { try #require(try f.io.read(f.store.url(for: $0)).metadata.durationSeconds) }
    }

    func mark(
        _ id: Int64, _ source: HighlightSource, _ sourceId: String, _ start: Double?, end: Double? = nil,
        kind: HighlightLocationKind = .time
    ) -> Highlight {
        Highlight(
            bookId: id, source: source, sourceId: sourceId, text: "Words of \(sourceId)", note: "A note", location: start,
            endLocation: end, locationKind: kind, isFavourite: true, tags: ["kept"])
    }

    func keep(_ f: F, _ marks: [Highlight]) throws { try f.store.apply(highlights: marks, removing: []) }

    func keepOther(_ f: F, _ id: Int64, _ sourceId: String, _ start: Double, end: Double? = nil) throws {
        try f.store.dbQueue.write { db in
            var mark = PatronMark(
                patronId: 2, bookId: id, source: .player, sourceId: sourceId, text: "Theirs", note: "Their note", location: start,
                endLocation: end, locationKind: .time, tags: ["theirs"])
            try mark.insert(db)
        }
    }

    /// A book whose order by track number is its second part, its third and its first, with a
    /// player's bookmark a quarter of a second into each.
    func marked(_ f: F, _ title: String = "Parts", tracks: [String] = ["3", "1", "2"]) throws -> (id: Int64, lengths: [Double], before: Kept) {
        let id = try parts.filed(f, title, tracks: tracks), lengths = try seconds(f, id)
        let starts = starts(lengths, [0, 1, 2])
        try keep(f, (0..<3).map { mark(id, .player, "\(id)/\($0)", starts[$0] + 0.25) })
        return (id, lengths, try kept(f))
    }

    func order(_ f: F, _ id: Int64) throws { #expect(parts.isSaved(try f.service.putPartsInOrder(bookId: id, order: .tracks))) }

    /// Whether those three bookmarks are at their places in the new order.
    func haveMoved(_ f: F, _ id: Int64, _ lengths: [Double]) throws -> Bool {
        let now = starts(lengths, [1, 2, 0]), marks = try kept(f)
        return (0..<3).allSatisfy { isNear(marks.at("\(id)/\($0)")?.location, now[$0] + 0.25) }
    }

    @Test func AM72_marksGoWithTheirPartsAndUndoTakesThemBack() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"]), lengths = try seconds(f, id)
        let (was, now) = (starts(lengths, [0, 1, 2]), starts(lengths, [1, 2, 0]))
        try keep(f, [
            mark(id, .player, "\(id)/0", was[0] + 0.333_333), mark(id, .gleeman, "g", was[1] + 0.25, end: was[1] + 0.75),
            mark(id, .own, "o", was[2] + 1.125),
        ])
        try keepOther(f, id, "p", was[1] + 0.5, end: was[1] + 0.625)
        let before = try kept(f)
        try order(f, id)

        let after = try kept(f)
        #expect(isNear(after.at("\(id)/0")?.location, now[0] + 0.333_333))
        #expect(isNear(after.at("g")?.location, now[1] + 0.25) && isNear(after.at("g")?.endLocation, now[1] + 0.75))
        #expect(isNear(after.at("o")?.location, now[2] + 1.125) && after.at("o")?.endLocation == nil)
        #expect(isNear(after.others.first?.location, now[1] + 0.5) && isNear(after.others.first?.endLocation, now[1] + 0.625))
        // Nothing else of them has changed.
        var same = after
        for index in same.highlights.indices {
            same.highlights[index].location = before.highlights[index].location
            same.highlights[index].endLocation = before.highlights[index].endLocation
        }
        same.others[0].location = before.others[0].location
        same.others[0].endLocation = before.others[0].endLocation
        #expect(same == before)
        let listed = try f.store.partsMoves()
        #expect(listed.map(\.order) == [[1, 2, 0]] && listed.first?.bookId == id)
        #expect(try f.store.partsMoves(ofBook: id) == listed)
        #expect(try f.store.keptLibraryId() != nil)

        try f.service.undoLast()
        #expect(try kept(f) == before)
        let both = try f.store.partsMoves()
        #expect(both.count == 2 && both.first == listed.first && both.last?.order == [2, 0, 1])
    }

    @Test func AM72b_marksOfAnotherRecordingStay() throws {
        let f = try F()
        let (id, lengths, _) = try marked(f), other = try parts.filed(f, "Another", tracks: ["1", "2"])
        try keep(f, [
            mark(id, .audible, "clip", 0.5, end: 1.5), mark(id, .own, "audible:B0:place", 0.5), mark(id, .readwise, "r", 0.5),
            mark(id, .kindle, "k", 1, kind: .page), mark(other, .player, "\(other)/1", 0.5),
        ])
        func rest() throws -> [Highlight] { try kept(f).highlights.filter { !$0.sourceId.hasPrefix("\(id)/") } }
        let before = try rest()
        #expect(before.count == 5)
        try order(f, id)
        #expect(try haveMoved(f, id, lengths) && rest() == before)
        try f.service.undoLast()
        #expect(try rest() == before)
    }

    @Test func AM72c_undoLeavesWhatHappenedInBetween() throws {
        let f = try F()
        let (id, lengths, before) = try marked(f)
        try order(f, id)
        let after = try kept(f)
        try f.store.deleteHighlight(id: try #require(after.at("\(id)/0")?.id))
        var noted = try #require(after.at("\(id)/1"))
        noted.note = "Changed since"
        let again = try #require(before.at("\(id)/2"))
        // In the part that is now the last, and was the first.
        let new = mark(id, .player, "new", lengths[1] + lengths[2] + 0.625)
        try keep(f, [noted, again, new])

        try f.service.undoLast()
        let now = try kept(f)
        #expect(now.highlights.count == 3 && now.at("\(id)/0") == nil)
        noted.location = before.at("\(id)/1")?.location
        #expect(now.at("\(id)/1") == noted && now.at("\(id)/2") == again)
        #expect(isNear(now.at("new")?.location, 0.625))
    }

    /// Where the catalogue cannot be written: before it is begun, or once the marks are.
    @Test(arguments: [false, true]) func AM72d_marksAndRowsAreWrittenTogetherOrNotAtAll(begun: Bool) throws {
        let f = try F()
        let (id, lengths, before) = try marked(f), rows = try parts.rows(f, id)
        func failing(_ event: String, _ body: () throws -> Void) throws {
            if begun {
                try f.store.dbQueue.write {
                    try $0.execute(sql: "CREATE TRIGGER stop BEFORE \(event) ON operationBatch BEGIN SELECT RAISE(ABORT, 'stop'); END")
                }
            } else {
                f.service.beforeCommit = { throw Boom() }
            }
            #expect(throws: (any Error).self) { try body() }
            f.service.beforeCommit = nil
            if begun { try f.store.dbQueue.write { try $0.execute(sql: "DROP TRIGGER stop") } }
        }
        try failing("INSERT") { _ = try f.service.putPartsInOrder(bookId: id, order: .tracks) }
        #expect(try kept(f) == before && parts.rows(f, id) == rows && f.store.partsMoves().isEmpty)

        try order(f, id)
        let (after, ordered, listed) = (try kept(f), try parts.rows(f, id), try f.store.partsMoves())
        #expect(try haveMoved(f, id, lengths) && listed.count == 1)
        try failing("DELETE") { try f.service.undoLast() }
        #expect(try kept(f) == after && parts.rows(f, id) == ordered && f.store.partsMoves() == listed)
        try f.service.undoLast()
        #expect(try kept(f) == before && parts.ids(f, id) == rows.compactMap(\.id) && f.store.partsMoves().count == 2)
    }

    @Test(arguments: [PartsOrderCheckpoint.recorded, .moved, .tagged(1), .written, .committed])
    func AM72e_anOrderCutShortMovesNoMark(stage: PartsOrderCheckpoint) throws {
        let f = try F(), recovery = PartsOrderRecoveryTests()
        let (id, lengths, before) = try marked(f)
        recovery.stop(f, id, at: stage)
        let report = try recovery.reopened(f).reconcile()
        guard stage == .committed else {
            #expect(report.partsOrderPutBack == "Parts")
            #expect(try kept(f) == before && f.store.partsMoves().isEmpty)
            return
        }
        #expect(report.partsOrderPutBack == nil)
        #expect(try haveMoved(f, id, lengths) && f.store.partsMoves().count == 1)
        try f.service.undoLast()
        #expect(try kept(f) == before)
    }

    @Test(arguments: [nil, 0, -.infinity] as [Double?])
    func AM72f_aPartWithNoLengthLeavesTheMarksAndSaysSo(length: Double?) throws {
        let f = try F()
        // Only the names are wrong, so no file is read for its tags.
        let (id, _, before) = try marked(f, tracks: ["3/3", "1/3", "2/3"]), was = try parts.sounds(f, id)
        f.service.readPartLength = { [io = f.io] url in
            url.lastPathComponent == "02 - Parts.m4a" ? length : try io.read(url).metadata.durationSeconds
        }
        guard case .saved(_, _, _, let problems)? = try f.service.putPartsInOrder(bookId: id, order: .tracks).first else {
            Issue.record("not saved")
            return
        }
        // The part is the first now, and is named as it is now.
        #expect(problems == [FileProblem(file: "01 - Parts.m4a", reason: MendReason.marksLeft, isNote: true)])
        #expect(try parts.sounds(f, id) == [was[1], was[2], was[0]])
        #expect(try kept(f) == before && f.store.partsMoves().isEmpty)
        try f.service.undoLast()
        #expect(try kept(f) == before && f.store.partsMoves().isEmpty && parts.sounds(f, id) == was)
    }

    @Test func AM72g_noLengthIsReadForABookWithNoMarks() throws {
        let f = try F()
        var read: [String] = []
        f.service.readPartLength = { [io = f.io] url in
            read.append("\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)")
            return try io.read(url).metadata.durationSeconds
        }
        let none = try parts.filed(f, "None", tracks: ["3/3", "1/3", "2/3"])
        try keep(f, [mark(none, .readwise, "r", 0.5), mark(none, .kindle, "k", 1, kind: .page)])
        try order(f, none)
        #expect(try read.isEmpty && f.store.partsMoves().isEmpty)

        let (id, lengths, _) = try marked(f, tracks: ["3/3", "1/3", "2/3"])
        try order(f, id)
        #expect(read.map { String($0.suffix(14)) }.sorted() == ["01 - Parts.m4a", "02 - Parts.m4a", "03 - Parts.m4a"])
        #expect(try haveMoved(f, id, lengths))

        // A part whose number is written is read for that, and not again.
        read = []
        let some = try marked(f, "Some", tracks: ["3/3", "1", "2/3"])
        try order(f, some.id)
        #expect(read.count == 2 && !read.contains { $0.hasSuffix("/02 - Some.m4a") })
        #expect(try haveMoved(f, some.id, some.lengths))
    }

    /// What is known of a file's length is the length a player was told.
    @Test func AM72l_aLengthThatIsKnownIsNotReadAgain() throws {
        let f = try F()
        let (id, _, _) = try marked(f, tracks: ["3/3", "1/3", "2/3"])
        var read: [String] = []
        f.service.readPartLength = { [io = f.io] url in
            read.append(url.lastPathComponent)
            return try io.read(url).metadata.durationSeconds
        }
        var rows = try parts.rows(f, id)
        let files = rows.map { f.store.url(for: $0) }
        rows[0].lengthProblem = LengthProblem(statedSeconds: 1, trueSeconds: 7, repairable: false)
        rows[1].lengthUnmeasured = UnmeasuredLength(fileAt: files[1], statedSeconds: 8)
        rows[2].lengthMeasured = MeasuredLength(fileAt: files[2], seconds: 9)
        // Of the file as it was once.
        rows[2].lengthMeasured?.size += 1
        let third = try #require(try f.io.read(files[2]).metadata.durationSeconds)
        try f.store.dbQueue.write { db in for row in rows { try row.update(db) } }
        try order(f, id)
        #expect(read == ["03 - Parts.m4a"])
        #expect(try f.store.partsMoves().first?.seconds == [7, 8, third])
    }

    @Test func AM72h_theListKeepsItsNewestForty() throws {
        let f = try F()
        func list(_ id: String, _ book: Int64) throws {
            let move = try #require(PartsMove(id: id, bookId: book, seconds: [1, 2], order: [1, 0]))
            try f.store.dbQueue.write { try LibraryStore.list(move, in: $0) }
        }
        // The key of the one book begins with that of the other.
        try list("other", 11)
        for number in 1...45 { try list("\(number)", 1) }
        #expect(try f.store.partsMoves(ofBook: 1).map(\.id) == (6...45).map { "\($0)" })
        #expect(try f.store.partsMoves(ofBook: 11).map(\.id) == ["other"] && f.store.partsMoves(ofBook: 2).isEmpty)
        #expect(try f.store.partsMoves().count == 41)
    }

    /// One book's list must not take every other book's moves away from whoever asks for them all.
    @Test(arguments: ["not a list", "[{\"id\":\"a\",\"bookId\":2,\"seconds\":[1,2],\"order\":[1,7]}]"])
    func AM72m_aListThatCannotBeReadIsPassedOverAndNotWrittenOver(text: String) throws {
        let f = try F()
        func list(_ id: String, _ book: Int64) throws {
            let move = try #require(PartsMove(id: id, bookId: book, seconds: [1, 2], order: [1, 0]))
            try f.store.dbQueue.write { try LibraryStore.list(move, in: $0) }
        }
        try list("one", 1)
        try list("three", 3)
        try f.store.dbQueue.write {
            try $0.execute(sql: "INSERT INTO librarySetting (key, value) VALUES ('partsMoves/2', ?)", arguments: [text])
        }
        #expect(try f.store.partsMoves().map(\.id) == ["one", "three"])
        #expect(try f.store.partsMoves(ofBook: 2).isEmpty && f.store.partsMoves(ofBook: 3).map(\.id) == ["three"])
        #expect(throws: (any Error).self) { try list("two", 2) }
        let kept = try f.store.dbQueue.read { try String.fetchOne($0, sql: "SELECT value FROM librarySetting WHERE key = 'partsMoves/2'") }
        #expect(kept == text)
        // A catalogue that cannot be read is another matter.
        try f.store.dbQueue.write { try $0.execute(sql: "ALTER TABLE librarySetting RENAME TO gone") }
        #expect(throws: (any Error).self) { try f.store.partsMoves() }
        #expect(throws: (any Error).self) { try f.store.partsMoves(ofBook: 1) }
    }

    @Test func AM72i_olderCodeDoesNotUndoHalfOfIt() throws {
        let f = try F()
        let plain = try parts.filed(f, "Plain", tracks: ["3", "1", "2"])
        try order(f, plain)
        #expect(try f.snapshot().version == 4 && f.snapshot().marksMoved == nil)
        let (id, _, _) = try marked(f)
        try order(f, id)
        #expect(try f.snapshot().version == 6 && f.snapshot().marksMoved?.highlights.count == 3)
    }

    /// Of two books or of thousands, only the one book's marks are looked at, by its index.
    @Test func AM72j_aBookInALibraryOfThousandsReadsOnlyItsOwnMarks() throws {
        final class Asked: @unchecked Sendable { var sql: [String] = [] }
        let f = try F(), asked = Asked()
        let (id, _, _) = try marked(f), other = try marked(f, "Another", tracks: ["1", "2", "3"]).id
        try keepOther(f, id, "p", 0.5)
        try keepOther(f, other, "q", 0.5)
        try f.store.dbQueue.inDatabase { db in
            db.trace { event in
                let sql = "\(event)"
                if sql.contains("highlight") || sql.contains("patronMark") { asked.sql.append(sql) }
            }
        }
        try order(f, id)
        try f.service.undoLast()
        try f.store.dbQueue.inDatabase { $0.trace(nil) }

        let (reads, writes) = (asked.sql.filter { $0.hasPrefix("SELECT") }, asked.sql.filter { !$0.hasPrefix("SELECT") })
        #expect(reads.contains { $0.contains("FROM highlight ") } && reads.contains { $0.contains("FROM patronMark ") })
        for sql in reads { #expect(sql.contains("WHERE bookId = "), "\(sql)") }
        #expect(writes.count == 8)
        for sql in writes { #expect(sql.hasPrefix("UPDATE") && sql.contains("WHERE id = "), "\(sql)") }
        for sql in Set(reads) {
            let plan = try f.store.dbQueue.read { try Row.fetchAll($0, sql: "EXPLAIN QUERY PLAN " + sql.replacingOccurrences(of: "?", with: "1")) }
            #expect(plan.contains { "\($0)".contains("USING INDEX") && "\($0)".contains("bookId") }, "\(sql)")
        }
    }

    // MARK: Marks made after an order

    /// A book with no marks, its parts put in order without any of them being written.
    func orderedUnmarked(_ f: F) throws -> (id: Int64, lengths: [Double], sounds: [String?]) {
        let id = try parts.filed(f, tracks: ["3/3", "1/3", "2/3"]), lengths = try seconds(f, id), was = try parts.sounds(f, id)
        try order(f, id)
        return (id, lengths, was)
    }

    /// A player's bookmark in the part that is the first now and a passage of another person's in
    /// the last, at the times they have in the new order.
    func markSince(_ f: F, _ id: Int64, _ lengths: [Double]) throws {
        let now = starts(lengths, [1, 2, 0])
        try keep(f, [mark(id, .player, "since", now[1] + 0.25)])
        try keepOther(f, id, "theirs", now[0] + 0.375, end: now[0] + 0.625)
    }

    func sinceAreBack(_ f: F, _ lengths: [Double]) throws -> Bool {
        let was = starts(lengths, [0, 1, 2]), marks = try kept(f)
        return isNear(marks.at("since")?.location, was[1] + 0.25) && isNear(marks.others.first?.location, was[0] + 0.375)
            && isNear(marks.others.first?.endLocation, was[0] + 0.625)
    }

    @Test func AM73_aMarkMadeAfterAnOrderOfABookWithNoneIsTakenBack() throws {
        let f = try F()
        var read = 0
        f.service.readPartLength = { [io = f.io] url in
            read += 1
            return try io.read(url).metadata.durationSeconds
        }
        let (id, lengths, was) = try orderedUnmarked(f)
        #expect(try read == 0 && f.store.partsMoves().isEmpty)
        // 1.2 can undo it, as the order of any book with no marks.
        #expect(try f.snapshot().version == 4 && f.snapshot().partsOrdered == PartsOrdered(bookId: id, order: [1, 2, 0]))
        try markSince(f, id, lengths)
        let since = try kept(f)

        #expect(try f.service.undoLastReporting().marksLeft == nil)
        #expect(try sinceAreBack(f, lengths) && parts.sounds(f, id) == was && read == 3)
        // Whoever keeps the same marks at the same times follows the one move to the same places.
        let listed = try f.store.partsMoves()
        #expect(listed.map(\.order) == [[2, 0, 1]] && listed.first?.bookId == id)
        let time = try #require(since.at("since")?.location)
        #expect(try listed.reduce(time) { $1.moved($0) } == kept(f).at("since")?.location)
        #expect(try f.store.keptLibraryId() != nil)
    }

    @Test func AM73b_withNoMarkByThenNothingIsReadOrListed() throws {
        let f = try F()
        var read = 0
        f.service.readPartLength = { _ in read += 1; return nil }
        let (id, _, was) = try orderedUnmarked(f)
        try keep(f, [mark(id, .readwise, "r", 0.5), mark(id, .kindle, "k", 1, kind: .page)])
        let before = try kept(f)
        #expect(try f.service.undoLastReporting().marksLeft == nil)
        #expect(try read == 0 && f.store.partsMoves().isEmpty && kept(f) == before && parts.sounds(f, id) == was)
    }

    @Test func AM73c_whereALengthCannotBeReadThenTheMarksStayAndThatIsSaid() throws {
        let f = try F()
        let (id, lengths, was) = try orderedUnmarked(f)
        try markSince(f, id, lengths)
        let since = try kept(f)
        f.service.readPartLength = { [io = f.io] url in
            url.lastPathComponent == "02 - Parts.m4a" ? nil : try io.read(url).metadata.durationSeconds
        }
        #expect(try f.service.undoLastReporting().marksLeft == "02 - Parts.m4a")
        #expect(try parts.sounds(f, id) == was && kept(f) == since && f.store.partsMoves().isEmpty)
    }

    @Test(arguments: [false, true]) func AM73d_anUndoTriedAgainMovesThemOnce(begun: Bool) throws {
        let f = try F()
        let (id, lengths, was) = try orderedUnmarked(f)
        try markSince(f, id, lengths)
        let since = try kept(f)
        if begun {
            try f.store.dbQueue.write {
                try $0.execute(sql: "CREATE TRIGGER stop BEFORE DELETE ON operationBatch BEGIN SELECT RAISE(ABORT, 'stop'); END")
            }
        } else {
            f.service.beforeCommit = { throw Boom() }
        }
        #expect(throws: (any Error).self) { try f.service.undoLast() }
        // The files are back, and the rows and the marks are not.
        #expect(try kept(f) == since && f.store.partsMoves().isEmpty)
        f.service.beforeCommit = nil
        if begun { try f.store.dbQueue.write { try $0.execute(sql: "DROP TRIGGER stop") } }
        try f.service.undoLast()
        #expect(try sinceAreBack(f, lengths) && parts.sounds(f, id) == was && f.store.partsMoves().count == 1)
    }

    /// The files were given the names of the order again by hand before the second try: whether
    /// the marks were made before the order or since, each length is of the right part.
    @Test(arguments: [false, true], [false, true])
    func AM73i_filesNamedForwardAgainInBetweenAreMeasuredWhereTheyBelong(marksFromTheStart: Bool, all: Bool) throws {
        let f = try F()
        let id: Int64, lengths: [Double], was: [String?], before: Kept
        if marksFromTheStart {
            (id, lengths, before) = try marked(f)
            was = try parts.sounds(f, id)
            try order(f, id)
        } else {
            (id, lengths, was) = try orderedUnmarked(f)
            try markSince(f, id, lengths)
            before = try kept(f)
        }
        let urls = try parts.rows(f, id).map { f.store.url(for: $0) }
        f.service.beforeCommit = { throw Boom() }
        #expect(throws: Boom.self) { try f.service.undoLast() }
        f.service.beforeCommit = nil
        // As the order has them, or only two of them exchanged.
        let aside = urls[0].deletingLastPathComponent().appendingPathComponent("aside")
        let names = all ? [1, 2, 0] : [1, 0, 2]
        for (index, url) in urls.enumerated() { try FileManager.default.moveItem(at: url, to: aside.appendingPathExtension("\(index)")) }
        for (index, url) in urls.enumerated() { try FileManager.default.moveItem(at: aside.appendingPathExtension("\(names[index])"), to: url) }

        #expect(try f.service.undoLastReporting().marksLeft == nil)
        #expect(try parts.sounds(f, id) == was && f.store.partsMoves().count == (marksFromTheStart ? 2 : 1))
        if marksFromTheStart { #expect(try kept(f) == before) } else { #expect(try sinceAreBack(f, lengths)) }
    }

    /// The drive goes once the files are back and before their lengths are read.
    @Test func AM73j_aPartThatCannotBeOpenedThenStopsTheUndoUntilItCan() throws {
        let f = try F()
        let (id, lengths, was) = try orderedUnmarked(f)
        try markSince(f, id, lengths)
        let since = try kept(f)
        let url = try f.store.url(for: parts.rows(f, id)[1])
        func lock(_ locked: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: locked ? 0 : 0o644], ofItemAtPath: url.path)
        }
        f.service.readPartLength = { [io = f.io] in
            if $0.lastPathComponent == url.lastPathComponent { try lock(true) }
            return try io.read($0).metadata.durationSeconds
        }
        let error = #expect(throws: LibraryError.self) { try f.service.undoLast() }
        guard case .undoCutShort(let why, canTryAgain: true)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(why.contains("\"\(url.lastPathComponent)\""), "\(why)")
        #expect(try kept(f) == since && f.store.partsMoves().isEmpty)
        f.service.readPartLength = nil
        try lock(false)
        #expect(try f.service.undoLastReporting().marksLeft == nil)
        #expect(try sinceAreBack(f, lengths) && parts.sounds(f, id) == was && f.store.partsMoves().count == 1)
    }

    /// The whole library is gone at that moment, its folder with it: no file is there to open,
    /// and that is not a part that was deleted.
    @Test func AM73k_aLibraryThatIsAwayThenStopsTheUndoToo() throws {
        let f = try F()
        let (id, lengths, was) = try orderedUnmarked(f)
        try markSince(f, id, lengths)
        let root = f.store.libraryRoot, away = root.deletingLastPathComponent().appendingPathComponent("Away")
        f.service.readPartLength = { _ in
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.moveItem(at: root, to: away) }
            return nil
        }
        let error = #expect(throws: LibraryError.self) { try f.service.undoLast() }
        guard case .undoCutShort(_, canTryAgain: true)? = error else { Issue.record("\(String(describing: error))"); return }
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.moveItem(at: away, to: root)
        f.service.readPartLength = nil
        try f.service.undoLast()
        #expect(try sinceAreBack(f, lengths) && parts.sounds(f, id) == was && f.store.partsMoves().count == 1)
    }

    /// A part that was deleted will not come back: the Undo goes on, and says what it left.
    @Test func AM73l_aPartThatIsGoneDoesNotHoldUpTheUndo() throws {
        let f = try F()
        let (id, lengths, _) = try orderedUnmarked(f)
        try markSince(f, id, lengths)
        let since = try kept(f), gone = try f.store.url(for: parts.rows(f, id)[0])
        f.service.readPartLength = { [io = f.io] in
            if $0.lastPathComponent == gone.lastPathComponent { try? FileManager.default.removeItem(at: $0) }
            return try io.read($0).metadata.durationSeconds
        }
        #expect(try f.service.undoLastReporting().marksLeft == gone.lastPathComponent)
        #expect(try kept(f) == since && f.store.partsMoves().isEmpty)
    }

    /// Marks that could not go with the parts are at the times of the order that comes back.
    @Test func AM73e_marksThatWereLeftByTheOrderAreNotMovedByUndo() throws {
        let f = try F()
        let (id, _, before) = try marked(f, tracks: ["3/3", "1/3", "2/3"])
        f.service.readPartLength = { _ in nil }
        _ = try f.service.putPartsInOrder(bookId: id, order: .tracks)
        f.service.readPartLength = nil
        #expect(try f.snapshot().partsOrdered == nil)
        #expect(try f.service.undoLastReporting().marksLeft == nil)
        #expect(try kept(f) == before && f.store.partsMoves().isEmpty)
    }

    // MARK: More of what can happen in between

    /// The first order with marks in the book, or before there were any.
    @Test(arguments: [true, false]) func AM73f_twoOrdersAreUndoneInTurn(marksFromTheStart: Bool) throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"]), lengths = try seconds(f, id), was = try parts.sounds(f, id)
        let (first, now) = (starts(lengths, [0, 1, 2]), starts(lengths, [1, 2, 0]))
        func marks(_ starts: [Double]) -> [Highlight] { (0..<3).map { mark(id, .player, "\($0)", starts[$0] + 0.25) } }
        if marksFromTheStart { try keep(f, marks(first)) }
        let before = try kept(f)
        try order(f, id)
        if !marksFromTheStart { try keep(f, marks(now)) }
        let between = try kept(f)
        for (track, row) in zip(["2", "3", "1"], try parts.rows(f, id)) { try parts.made.setTrack(track, in: f.store.url(for: row)) }
        try order(f, id)
        #expect(try kept(f) != between)

        try f.service.undoLast()
        #expect(try kept(f) == between)
        try f.service.undoLast()
        #expect(try parts.sounds(f, id) == was)
        if marksFromTheStart { #expect(try kept(f) == before) }
        for part in 0..<3 { #expect(isNear(try kept(f).at("\(part)")?.location, first[part] + 0.25)) }
        #expect(try f.store.partsMoves().count == (marksFromTheStart ? 4 : 3))
    }

    @Test func AM73g_anEndEditedInBetweenGoesBackAsItIsNow() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"]), lengths = try seconds(f, id)
        let was = starts(lengths, [0, 1, 2])
        try keep(f, [mark(id, .gleeman, "g", was[1] + 0.25, end: was[1] + 1)])
        try order(f, id)
        var trimmed = try #require(try kept(f).at("g"))
        trimmed.endLocation = try #require(trimmed.location) + 0.5
        try keep(f, [trimmed])
        try f.service.undoLast()
        let back = try kept(f).at("g")
        #expect(isNear(back?.location, was[1] + 0.25) && isNear(back?.endLocation, was[1] + 0.75))
    }

    @Test func AM73h_anotherPersonsMarksFollowTheSameRules() throws {
        let f = try F()
        let id = try parts.filed(f, tracks: ["3", "1", "2"]), lengths = try seconds(f, id)
        let (was, now) = (starts(lengths, [0, 1, 2]), starts(lengths, [1, 2, 0]))
        try keepOther(f, id, "again", was[1] + 0.25)
        try keepOther(f, id, "stays", was[2] + 0.25)
        let before = try kept(f)
        try order(f, id)
        // One is written again by its source, and one is new.
        try f.store.dbQueue.write {
            try $0.execute(sql: "UPDATE patronMark SET location = ? WHERE sourceId = 'again'", arguments: [was[1] + 0.25])
        }
        try keepOther(f, id, "new", now[0] + 0.625)
        try f.service.undoLast()
        let after = try kept(f).others
        #expect(Array(after.prefix(2)) == before.others && after.count == 3)
        #expect(isNear(after.last?.location, was[0] + 0.625))
    }
}
