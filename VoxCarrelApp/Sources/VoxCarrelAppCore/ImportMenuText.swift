import Foundation

/// The words of File ▸ Import From, the submenu that holds the ways of bringing in a
/// library kept somewhere else.
public enum ImportMenuText {
    public static let submenuTitle = "Import From"

    /// A command's title as the submenu has it: without the words the submenu's own
    /// title already says. "Import Audible Library…" is "Audible Library…" there, and
    /// "Books from a List File…" is "List File…". A title that begins otherwise, such
    /// as "Link Audible Account…", is left as it is.
    public static func short(_ title: String) -> String {
        for start in ["Import from ", "Import ", "Books from a "] where title.hasPrefix(start) {
            return String(title.dropFirst(start.count))
        }
        return title
    }

    /// Where the Audible command is, for a sentence that sends someone to it.
    public static let audiblePath = "File ▸ \(submenuTitle) ▸ \(short("Import Audible Library…").dropLast())"
}
