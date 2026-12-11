import Foundation

/// The link that names one book of the library, `voxcarrel://book/<id>`. Notes in other
/// apps hold these, and the system hands them to VoxCarrel when they are followed.
public enum BookLink {
    static let scheme = "voxcarrel"
    static let host = "book"

    /// The book a link names: `voxcarrel://book/<id>`, id a whole number above zero. nil for anything else.
    public static func bookId(from url: URL) -> Int64? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
            url.query == nil, url.fragment == nil, url.user == nil, url.port == nil
        else { return nil }
        let path = url.path
        guard path.hasPrefix("/") else { return nil }
        var digits = path.dropFirst()
        // One slash at the end is the same link.
        if digits.hasSuffix("/") { digits = digits.dropLast() }
        // Plain digits only, so a sign, a second part or a dot-dot never counts.
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
            let id = Int64(digits), id > 0
        else { return nil }
        return id
    }

    /// The link that names this book.
    public static func url(forBook id: Int64) -> URL {
        URL(string: "\(scheme)://\(host)/\(id)")!
    }
}
