/// The kinds of trouble the library's database can give, as far as they are told apart
/// for the owner.
public enum DatabaseProblem: Equatable, Sendable, CaseIterable {
    /// Another copy of the app, or another program, has it just now.
    case inUse
    /// Its file could not be opened or written: a drive that is away or full, or a
    /// folder that may not be written to.
    case notReached
    /// It is damaged, or is not a library's database at all.
    case damaged
    /// It would not accept a change. Nothing is wrong with the database itself.
    case refused
}
