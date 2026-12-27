import Foundation
import GRDB

/// What hangs on an entry besides its files, its collections and its sent records, when
/// the entry is merged into another: every one of these rows goes with a deleted book.
extension LibraryStore {
    /// What undoing a merge needs to know of an entry that is about to be removed.
    func addAttachments(to removed: inout MergeSnapshot.RemovedBook) throws {
        guard let id = removed.book.id else { return }
        try dbQueue.read { db in
            removed.highlightIds = try Int64.fetchAll(db, sql: "SELECT id FROM highlight WHERE bookId = ? ORDER BY id", arguments: [id])
            removed.markIds = try Int64.fetchAll(db, sql: "SELECT id FROM patronMark WHERE bookId = ? ORDER BY id", arguments: [id])
            removed.broughtHighlightIds = try BroughtMarks.new(in: .highlights, ofBook: id, db)
            removed.broughtMarkIds = try BroughtMarks.new(in: .marks, ofBook: id, db)
            removed.hardcoverTie = try Self.hardcoverTie(ofBook: id, in: db)
            removed.upNextPosition = try Int.fetchOne(db, sql: "SELECT position FROM upNext WHERE bookId = ?", arguments: [id])
        }
    }

    /// Decides whose tie to Hardcover the kept book has after the merge, and whether it
    /// takes a place in Up Next. It keeps its own of each, but for a tie the owner has not
    /// asked to be kept in step when an entry that goes has one that is.
    func settleAttachments(of merge: inout MergeSnapshot, keptId: Int64) throws {
        let (own, isInUpNext) = try dbQueue.read { db in
            (
                try Self.hardcoverTie(ofBook: keptId, in: db),
                try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM upNext WHERE bookId = ?)", arguments: [keptId]) == true
            )
        }
        let ties = merge.removed.compactMap(\.hardcoverTie)
        let taken = ties.first(where: \.tracked) ?? ties.first
        if let taken, own == nil || (taken.tracked && own?.tracked == false) {
            merge.tieTakenFrom = taken.bookId
            merge.keptTieBefore = own
        }
        merge.tookPlaceInUpNext = !isInUpNext && merge.removed.contains { $0.upNextPosition != nil }
    }

    /// Gives the kept book what hangs on the entries that are about to be deleted.
    static func takeOver(from removedIds: [Int64], _ merge: MergeSnapshot, to keptId: Int64, in db: Database) throws {
        try BroughtMarks.add(merge.removed.flatMap(\.broughtHighlightIds), to: .highlights, db)
        try BroughtMarks.add(merge.removed.flatMap(\.broughtMarkIds), to: .marks, db)
        for id in removedIds {
            try db.execute(sql: "UPDATE highlight SET bookId = ? WHERE bookId = ?", arguments: [keptId, id])
            try db.execute(sql: "UPDATE patronMark SET bookId = ? WHERE bookId = ?", arguments: [keptId, id])
        }
        if let from = merge.tieTakenFrom {
            try db.execute(sql: "DELETE FROM hardcoverLink WHERE bookId = ?", arguments: [keptId])
            try db.execute(sql: "UPDATE hardcoverLink SET bookId = ? WHERE bookId = ?", arguments: [keptId, from])
        }
        if merge.tookPlaceInUpNext, let place = merge.removed.compactMap(\.upNextPosition).min() {
            try db.execute(sql: "INSERT OR IGNORE INTO upNext (bookId, position) VALUES (?, ?)", arguments: [keptId, place])
        }
    }

    /// Gives the entries a merge removed, which are back under their ids, what the kept
    /// book took of them. What was added to the kept book since stays with it.
    static func giveBack(_ merge: MergeSnapshot, from keptId: Int64, in db: Database) throws {
        for removed in merge.removed {
            guard let id = removed.book.id else { continue }
            for row in removed.highlightIds {
                try db.execute(sql: "UPDATE highlight SET bookId = ? WHERE id = ? AND bookId = ?", arguments: [id, row, keptId])
            }
            for row in removed.markIds {
                try db.execute(sql: "UPDATE patronMark SET bookId = ? WHERE id = ? AND bookId = ?", arguments: [id, row, keptId])
            }
            if let tie = removed.hardcoverTie, merge.tieTakenFrom != id { try saveHardcoverTie(tie, in: db) }
        }
        try BroughtMarks.remove(merge.removed.flatMap(\.broughtHighlightIds), from: .highlights, db)
        try BroughtMarks.remove(merge.removed.flatMap(\.broughtMarkIds), from: .marks, db)
        if let from = merge.tieTakenFrom {
            // As it stands now: the two may have been put in step since.
            try db.execute(sql: "UPDATE hardcoverLink SET bookId = ? WHERE bookId = ?", arguments: [from, keptId])
            if let own = merge.keptTieBefore { try saveHardcoverTie(own, in: db) }
        }
        if merge.tookPlaceInUpNext {
            try db.execute(sql: "DELETE FROM upNext WHERE bookId = ?", arguments: [keptId])
        }
        for removed in merge.removed {
            guard let id = removed.book.id, let place = removed.upNextPosition else { continue }
            try db.execute(sql: "INSERT OR IGNORE INTO upNext (bookId, position) VALUES (?, ?)", arguments: [id, place])
        }
    }
}
