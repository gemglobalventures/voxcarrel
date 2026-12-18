import Foundation
import VoxCarrelCore

/// What the People tab of Settings says.
public enum PatronsText {
    public static let intro =
        "The people who read and listen from this library. Readings and Statistics are kept apart for each of them. "
        + "The first is you, and cannot be removed."
    public static let nameField = "Name"
    public static let add = "Add"
    public static let rename = "Rename…"
    public static let remove = "Remove…"
    public static let cancel = "Cancel"
    public static let confirmRemove = "Remove"
    public static let confirmRename = "Rename"
    /// Who a reading or line is said to be by when its person has no name here.
    public static let someoneElse = "Someone else"
    public static let noLibrary = "Open a library to see its people."
    public static let devicesNote = "A device of theirs is offered no books until you give it to someone else."

    public static let confirmRestore = "Bring Back"

    public static func removeTitle(_ name: String) -> String { "Remove \(name)?" }
    public static func renamePrompt(_ name: String) -> String { "Write “\(name)” as:" }
    /// - Parameter devices: whether devices can be given to people here (Pro); the free
    ///   app has none to speak of.
    public static func removalWarning(_ name: String, devices: Bool) -> String {
        let readings = "\(name)'s readings stay in the books' histories, with the name. \(name) leaves Statistics."
        return devices ? "\(readings)\n\n\(devicesNote)" : readings
    }
    public static func restoreTitle(_ name: String) -> String { "Bring back \(name)?" }
    public static func restoreMessage(_ name: String, devices: Bool) -> String {
        let readings = "\(name) was removed before. The readings kept for \(name) come back, and \(name) is in Statistics again."
        return devices ? "\(readings) A device given to \(name) is offered books again, as before." : readings
    }
}

extension AppModel {
    /// True when the person was added; false when the name was refused (the alert says why)
    /// or nothing could be done now.
    @discardableResult
    public func addPatron(named name: String) async -> Bool {
        var added = false
        await perform("Updating…") {
            try await $0.addPatron(named: name)
            added = true
        }
        return added
    }

    public func renamePatron(id: Int64, to name: String) async {
        await perform("Updating…") { try await $0.renamePatron(id: id, to: name) }
    }

    public func removePatron(id: Int64) async {
        await perform("Updating…") { try await $0.removePatron(id: id) }
    }

    /// The person last removed under this name, whom adding it again can bring back.
    public func removedPatron(named name: String) async -> Patron? {
        await performQuietly(changing: false) { try await $0.removedPatron(named: name) } ?? nil
    }

    public func restorePatron(id: Int64) async {
        await perform("Updating…") { try await $0.restorePatron(id: id) }
    }
}
