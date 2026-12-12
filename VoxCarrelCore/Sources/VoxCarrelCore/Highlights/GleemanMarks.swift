import Foundation

/// Reads the file Gleeman, the iPhone audiobook player, makes of the marks kept in it:
/// each a passage heard, written out on the phone, with a note and its moment in the
/// book. The file is only read.
public enum GleemanMarks {
    /// What the file says it is.
    public static let format = "gleeman-marks"
    /// The newest layout of the file this code reads.
    public static let version = 1

    public enum Problem: Error, Equatable {
        /// The file is not one of Gleeman's.
        case notGleemanMarks
        /// The file is Gleeman's, of a layout newer than this code knows.
        case newerVersion
    }

    private struct File: Decodable {
        var format: String
        var version: Int
        var books: [Book]
    }

    private struct Book: Decodable {
        var title: String
        var authors: [String]?
        var marks: [Mark]
    }

    private struct Mark: Decodable {
        var id: String
        var start: Double
        var end: Double?
        var text: String?
        var note: String?
        var made: Date?
    }

    /// Whether these bytes begin a file of Gleeman's marks, by its opening alone.
    public static func looksLikeMarks(_ data: Data) -> Bool {
        guard data.prefix(1) == Data("{".utf8) || data.prefix(4).contains(UInt8(ascii: "{")) else { return false }
        return (try? JSONDecoder().decode(Named.self, from: data))?.format == format
    }

    private struct Named: Decodable { var format: String }

    /// The books of the file that have marks, each with them in the order of the book.
    /// A mark's place is the second its passage begins at, in the book's own audio.
    public static func books(from data: Data) throws -> [HighlightedBook] {
        guard looksLikeMarks(data) else { throw Problem.notGleemanMarks }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(File.self, from: data) else {
            // Its name is right and its body is not what this code reads.
            let said = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? Int ?? 0
            throw said > version ? Problem.newerVersion : Problem.notGleemanMarks
        }
        guard file.version <= version else { throw Problem.newerVersion }
        return file.books.compactMap { book in
            let highlights = book.marks.sorted { $0.start < $1.start }.compactMap { mark -> IncomingHighlight? in
                let text = mark.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let note = mark.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !text.isEmpty || !note.isEmpty, mark.start.isFinite, mark.start >= 0 else { return nil }
                var highlight = IncomingHighlight(sourceId: mark.id, text: text)
                highlight.note = note.isEmpty ? nil : note
                highlight.location = mark.start
                highlight.endLocation = mark.end.flatMap { $0.isFinite && $0 > mark.start ? $0 : nil }
                highlight.locationKind = .time
                highlight.madeAt = mark.made
                return highlight
            }
            let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !highlights.isEmpty, !title.isEmpty else { return nil }
            return HighlightedBook(title: title, authors: book.authors ?? [], source: .gleeman, highlights: highlights)
        }
    }
}
