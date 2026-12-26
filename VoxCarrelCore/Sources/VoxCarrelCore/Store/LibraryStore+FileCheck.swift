import Foundation
import GRDB

extension LibraryStore {
    /// Records what reading files through found, each under its file's number. A file
    /// that is no longer in the library keeps nothing.
    public func setChecked(_ results: [Int64: FileChecked?]) throws {
        guard !results.isEmpty else { return }
        try dbQueue.write { db in
            for (fileId, result) in results {
                guard var file = try BookFile.fetchOne(db, key: fileId) else { continue }
                file.checked = result
                try file.update(db)
            }
        }
    }

    /// Changes part of what is known of some files, each as its row is at that moment, so
    /// that nothing recorded since the caller read them is lost. A file that is no longer
    /// in the library is passed over.
    func changeChecked(ofFiles ids: [Int64], _ change: (Int64, inout FileChecked?) -> Void) throws {
        try dbQueue.write { db in
            for id in ids {
                guard var file = try BookFile.fetchOne(db, key: id) else { continue }
                change(id, &file.checked)
                try file.update(db)
            }
        }
    }
}
