import Foundation

/// The words about a smart shelf that the window says.
public enum ShelfText {
    static func unreadable(_ name: String) -> String {
        "“\(name)” was made with a later version of VoxCarrel, and its rules cannot be read here. Change it there, or delete it."
    }
}
