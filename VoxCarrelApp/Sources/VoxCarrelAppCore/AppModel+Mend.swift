import Foundation
import VoxCarrelCore

// Finding and mending damaged audio: the words of it. Nothing here is inline in a view.

public enum MendText {
    static let listenTitle = "Listen Through for Damage"
    public static let lockedListen =
        "Listening through a book for damage is part of VoxCarrel Pro. The free bookmend command can do it too: bookmend listen <file>."

    /// Asked before the files of a book that differ in format are re-encoded.
    public static let reencodeQuestion =
        "Re-encode the parts that differ? This loses a little quality and cannot be undone. "
        + "The files as they are now go to the Trash, so you can put one back if you prefer its sound."
    public static let reencodeButton = "Re-encode"
    public static let reencodeCancel = "Cancel"

    static func listenTitle(unlocked: Bool) -> String {
        unlocked ? listenTitle : listenTitle + " (Pro)"
    }

    /// "Listening for damage: 34%…", and with several books "Listening for damage: book 2 of 5, 34%…"
    static func listening(_ done: Double, book: Int, of books: Int) -> String {
        let percent = "\(Int(done * 100))%"
        return "Listening for damage: " + (books > 1 ? "book \(book + 1) of \(books), " : "") + percent + "…"
    }

    /// What is said when the listen ends, of every book it was asked for.
    static func listened(_ reports: [ListenReport], stopped: Bool) -> String {
        func count(_ number: Int) -> String { number == 1 ? "1 file" : "\(number) files" }
        let files = reports.reduce(0) { $0 + $1.files }
        let damaged = reports.reduce(0) { $0 + $1.damaged.count }
        let reasons = reports.flatMap(\.notListened).map(\.reason)
        var parts: [String] = []
        if stopped || reports.contains(where: \.stopped) {
            parts.append("Stopped. \(count(files)) listened to so far; the rest will be listened to next time.")
        } else if files > 0 {
            parts.append("\(count(files)) listened to.")
        } else if reasons.isEmpty {
            parts.append("Nothing has changed since it was last listened to.")
        }
        if damaged > 0 {
            parts.append("Damaged sound was found in \(count(damaged)). The book's details say where.")
        } else if files > 0 {
            parts.append("No damaged sound was found.")
        }
        if !reasons.isEmpty { parts.append("\(count(reasons.count)) could not be listened to.") }
        // Each reason once.
        var said: Set<String> = []
        parts += reasons.filter { said.insert($0).inserted }
        return parts.joined(separator: " ")
    }
}
