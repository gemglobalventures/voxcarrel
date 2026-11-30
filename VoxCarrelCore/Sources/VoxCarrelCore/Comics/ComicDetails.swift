import Foundation

/// What the library makes of a comic's own details: the same fields any book has.
public enum ComicDetails {
    /// A series' name with the run it is of, so that two runs of one name are two
    /// series and are filed apart: "Saga (2012)" for a run named by the year it began,
    /// "Akira v2" for a second volume, the name alone for a first volume or none.
    public static func seriesName(_ series: String, volume: Int?) -> String {
        let name = series.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let volume, volume > 1, !name.isEmpty else { return name }
        let run = (1900...2999).contains(volume) ? "(\(volume))" : "v\(volume)"
        return name.lowercased().hasSuffix(run.lowercased()) ? name : "\(name) \(run)"
    }

    /// The title of an issue that has none of its own: "Saga #3", and of a collected
    /// volume, "Saga Vol. 3".
    public static func title(series: String, number: String?) -> String {
        let name = series.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = number?.trimmingCharacters(in: .whitespaces), !number.isEmpty else { return name }
        if let volume = ComicName.volume(in: number) { return "\(name) Vol. \(volume)" }
        return "\(name) #\(number)"
    }

    /// A comic's details from what it says of itself. A field the file does not say is
    /// left empty; an issue with no title of its own is named for its series and number.
    public static func metadata(from info: ComicInfo) -> BookMetadata {
        var metadata = BookMetadata()
        // A collected volume's number is a volume's: kept apart from the issues' numbers.
        let number = info.number.map { info.isCollected ? ComicName.volumeNumber($0) : ComicName.plain($0) }
        if let series = info.series {
            metadata.series = seriesName(series, volume: info.volume)
            metadata.seriesNumber = number
            metadata.title = info.title ?? title(series: series, number: number)
        } else {
            metadata.title = info.title ?? ""
        }
        metadata.authors = info.writers
        metadata.year = info.year
        metadata.publisher = info.publisher
        metadata.summary = info.summary
        metadata.language = info.language
        metadata.genres = info.genres
        metadata.isbn = info.isbn
        return metadata
    }

    /// A comic's details from where it is: its file's name, and the name of the folder
    /// it is in for a file named by its number alone ("003.cbz" in "Saga (2012)"). A
    /// volume with no issue number is a collected volume, as manga is: number "v2".
    public static func metadata(fileName: String, folderName: String?) -> BookMetadata {
        var metadata = BookMetadata()
        let stem = (fileName as NSString).deletingPathExtension
        var name = ComicName(stem)
        let digits = stem.trimmingCharacters(in: CharacterSet(charactersIn: " #"))
        if name.number == nil, !digits.isEmpty, digits.count <= 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
           let folderName, !folderName.isEmpty {
            let folder = ComicName(folderName)
            // The folder's own number, if it ends in one, is part of its name: "2000 AD".
            name = ComicName(folderName)
            name.series = folder.number == nil ? folder.series : folderName.trimmingCharacters(in: .whitespaces)
            name.year = nil
            if folder.volume == nil, let year = folder.year { name.volume = year }
            name.number = ComicName.plain(digits)
        }
        metadata.year = name.year
        if let number = name.number {
            metadata.series = seriesName(name.series, volume: name.volume)
            metadata.seriesNumber = number
            metadata.title = title(series: name.series, number: number)
        } else if let volume = name.volume {
            metadata.series = name.series
            metadata.seriesNumber = ComicName.volumeNumber(String(volume))
            metadata.title = title(series: name.series, number: metadata.seriesNumber)
        } else {
            metadata.title = name.series
        }
        return metadata
    }

    /// The writer a file's name gives for a comic whose own details name its series but
    /// no writer: what stands before the series in a name shaped "Writer - Series…".
    /// Nothing is taken from a name of any other shape: "A - B" is as often a series.
    public static func writer(inFileName fileName: String, series: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension
        var base = series.trimmingCharacters(in: .whitespaces)
        // Without the run the library added to the series' name.
        base = base.replacingOccurrences(of: #"\s+(\(\d{4}\)|v\d+)$"#, with: "", options: .regularExpression)
        guard !base.isEmpty, let found = stem.range(of: " - " + base, options: [.caseInsensitive]) else { return nil }
        let writer = stem[stem.startIndex..<found.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !writer.isEmpty, writer.count <= 60, !writer.contains(" - "), !writer.contains(where: \.isNumber)
        else { return nil }
        return writer
    }

    /// The details of a comic as it comes in: what it says of itself, and for what it
    /// does not say, what its name says.
    public static func metadata(info: ComicInfo?, fileName: String, folderName: String?) -> BookMetadata {
        let named = metadata(fileName: fileName, folderName: folderName)
        guard let info else { return named }
        var metadata = metadata(from: info)
        if metadata.series == nil, info.title == nil {
            // The file says something, but not what it is an issue of.
            metadata.series = named.series
            metadata.seriesNumber = named.seriesNumber
        }
        if metadata.title.isEmpty { metadata.title = named.title }
        if metadata.year == nil { metadata.year = named.year }
        return metadata
    }
}
