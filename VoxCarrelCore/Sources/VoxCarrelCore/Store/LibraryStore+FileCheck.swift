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
}
