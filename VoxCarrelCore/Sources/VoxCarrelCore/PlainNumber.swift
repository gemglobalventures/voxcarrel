import Foundation

extension Double {
    /// The number as it is written: "3" for a whole one, "3.5" for another. One too large
    /// to be counted is written as it stands, and stops nothing.
    public var plainText: String {
        Int(exactly: self).map(String.init) ?? String(self)
    }
}
