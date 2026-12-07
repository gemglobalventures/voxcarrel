import GRDB
import Testing
@testable import VoxCarrelCore

/// The database's own errors told apart by kind, so that only a damaged one is called damaged.
@Suite struct DatabaseProblemTests {
    @Test func anErrorOfTheDatabaseIsToldApartByItsKind() {
        func kind(_ code: ResultCode) -> DatabaseProblem? {
            LibraryStore.databaseProblem(DatabaseError(resultCode: code))
        }
        #expect(kind(.SQLITE_BUSY) == .inUse && kind(.SQLITE_LOCKED) == .inUse)
        #expect(kind(.SQLITE_READONLY) == .notReached && kind(.SQLITE_CANTOPEN) == .notReached)
        #expect(kind(.SQLITE_IOERR) == .notReached && kind(.SQLITE_FULL) == .notReached)
        #expect(kind(.SQLITE_CORRUPT) == .damaged && kind(.SQLITE_NOTADB) == .damaged)
        // A change the database would not accept is no fault of the file's.
        #expect(kind(.SQLITE_CONSTRAINT) == .refused && kind(.SQLITE_ERROR) == .refused)
        // An extended code is told by the kind it belongs to.
        #expect(kind(.SQLITE_CONSTRAINT_FOREIGNKEY) == .refused && kind(.SQLITE_BUSY_SNAPSHOT) == .inUse)
        struct Other: Error {}
        #expect(LibraryStore.databaseProblem(Other()) == nil)
    }
}
