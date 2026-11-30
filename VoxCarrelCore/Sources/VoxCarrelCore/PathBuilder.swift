import Foundation

/// Pure rules for where a book lives inside the library folder.
public enum PathBuilder {
    /// Subfolder of a book folder that holds its extras.
    public static let extrasFolderName = "Extras"

    /// The folder every comic is filed under, whatever the library's folder pattern.
    public static let comicsFolderName = "Comics"
    /// The folder, under that one, of comics that are of no series.
    public static let oneShotsFolderName = "One-Shots"

    /// Longest allowed path component, in characters.
    public static let maxComponentLength = 200

    /// Makes a string safe to use as one path component.
    ///
    /// "/" and ":" are replaced, and leading dots and spaces stripped, one Unicode
    /// scalar at a time: followed by a combining mark any of them reads as a single
    /// character, but the disk still sees the "/" or the leading dot.
    public static func sanitise(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) {
            scalars.append(scalar == "/" || scalar == ":" ? "-" : scalar)
        }
        var s = String(scalars)
        s = String(s.prefix(maxComponentLength))
        // One scalar at a time, as above: a "." before a combining mark reads as one
        // character with it, but the name would still begin with a dot on disk.
        var kept = s.unicodeScalars
        while let first = kept.first, first == "." || first == " " { kept.removeFirst() }
        s = String(kept)
        while let last = s.last, last == "." || last == " " { s.removeLast() }
        return s
    }

    /// Shortens an already sanitised string to `length` characters, without
    /// leaving a trailing space or dot.
    private static func capped(_ sanitised: String, to length: Int) -> String {
        var s = String(sanitised.prefix(max(length, 1)))
        while let last = s.last, last == "." || last == " " { s.removeLast() }
        return s
    }

    /// Folder for a book, relative to the library root, under a folder pattern: with
    /// the standard one, `Author/Title` or `Author/Series/N - Title`.
    /// Returns nil when the book lacks something the pattern needs (for the standard
    /// one, a usable title or first author).
    public static func bookFolder(values: FolderPatternValues, pattern: FolderPattern) -> String? {
        pattern.folder(for: values)
    }

    /// Folder for a comic, relative to the library root: its series' folder, which it
    /// shares with the other issues of the series, or the folder of comics that are of
    /// no series. Nil for a comic with neither a series nor a title.
    public static func comicFolder(metadata: BookMetadata) -> String? {
        let series = sanitise(metadata.series ?? "")
        if !series.isEmpty { return "\(comicsFolderName)/\(series)" }
        return sanitise(metadata.title).isEmpty ? nil : "\(comicsFolderName)/\(oneShotsFolderName)"
    }

    /// What a comic's file is named, without its ending: its series and number, as
    /// comic tools write them ("Saga (2012) #003", or "Akira v02" for a collected
    /// volume), the series alone for one with no
    /// number, and its title for one of no series.
    public static func comicFileStem(metadata: BookMetadata) -> String {
        let series = (metadata.series ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitise(series).isEmpty else { return metadata.title }
        let number = (metadata.seriesNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if number.isEmpty { return series }
        // A collected volume is written "v02", as comic tools read a volume.
        if let volume = ComicName.volume(in: number) { return "\(series) \(ComicName.paddedVolume(volume))" }
        return "\(series) #\(ComicName.padded(number))"
    }

    /// File names for a book's files, relative to the book folder, in the same
    /// order as `files`.
    /// - audio: `Title.ext`, or `01 - Title.ext` when the book has several audio parts
    /// - ebook: `Title.ext`
    /// - extra: `Extras/<original name>.ext`
    ///
    /// No name is returned twice (compared ignoring case): a later file that would
    /// repeat one gets " 2", " 3"… before its extension. Each name, extension
    /// included, is at most `maxComponentLength` characters.
    /// - Parameter taken: Names in the folder that are other books' (compared ignoring
    ///   case), for a folder that books share: none of them is given.
    public static func fileNames(title: String, files: [CandidateFile], taken: Set<String> = []) -> [String] {
        let base = sanitise(title)
        let audioCount = files.filter { $0.role == .audio }.count
        let width = max(2, String(audioCount).count)
        var audioIndex = 0
        var used = Set(taken.map { $0.lowercased() })

        return files.map { file in
            let ext = sanitise(file.url.pathExtension.lowercased())
            var folder = ""
            let stem: String
            switch file.role {
            case .audio where audioCount > 1:
                audioIndex += 1
                let number = String(audioIndex)
                let padded = String(repeating: "0", count: width - number.count) + number
                stem = "\(padded) - \(base)"
            case .audio, .ebook:
                stem = base
            case .extra:
                folder = "\(extrasFolderName)/"
                let name = sanitise(file.url.deletingPathExtension().lastPathComponent)
                stem = name.isEmpty ? "Extra" : name
            }

            var copy = 1
            while true {
                let ending = (copy == 1 ? "" : " \(copy)") + (ext.isEmpty ? "" : ".\(ext)")
                let name = folder + capped(stem, to: maxComponentLength - ending.count) + ending
                if used.insert(name.lowercased()).inserted { return name }
                copy += 1
            }
        }
    }
}
