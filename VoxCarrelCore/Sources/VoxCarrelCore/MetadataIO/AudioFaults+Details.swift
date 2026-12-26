import Foundation

// BookMend's details are written for those who know how audio files are made. Here they
// are put into the words the app uses.

extension AudioFaults {
    /// How many files that differ are named before the rest are only counted.
    static let mostFilesNamed = 3

    /// A detail of BookMend's in plain words. Nil for one in a shape not known here: it
    /// is left out, never shown as it is.
    ///
    /// - Parameter hasTwoLists: Whether the file is known to hold two chapter lists.
    public static func plainDetail(_ detail: String, of fault: FileFault, hasTwoLists: Bool = false) -> String? {
        switch fault {
        case .wrongLength:
            detail.wholeMatch(of: #/says \d+:\d\d:\d\d, sound is \d+:\d\d:\d\d/#) != nil ? detail : nil
        case .chaptersDisagree: plainDisagreement(detail)
        case .chaptersBroken: plainChapters(detail, hasTwoLists: hasTwoLists)
        case .partMissing: plainMissing(detail)
        case .partDuplicated:
            detail.wholeMatch(of: #/(?s).+ has the same sound as .+\./#) != nil ? detail : nil
        case .partsOrder: plainOrder(detail)
        case .mixedFormats: plainFormats(detail)
        default: nil
        }
    }

    /// Why damaged sound cannot be replaced with silence, in plain words, from BookMend's.
    static func plainRefusal(_ reason: String) -> String {
        if reason.wholeMatch(of: #/packet \d+ is too small to hold silence/#) != nil {
            return "a damaged stretch is too small to hold silence"
        }
        let known = [
            "the sound is not AAC", "HE-AAC is not mended yet", "damage in a second sound format is not mended",
            "only mono and stereo are mended", "the sound could not be listened through",
        ]
        return known.contains(reason) ? reason : refusedForReasonUnknown
    }

    static let refusedForReasonUnknown = "this damage cannot be mended"

    /// Why a file's index, length or chapters were not mended, in plain words, from BookMend's.
    static func plainStructureRefusal(_ reason: String) -> String {
        let words = [
            "the file is too large to move the index": "the file is too large for its index to be moved",
            "the length is too long to be stored in this file": "its length is too long to be stored in this file",
            "the QuickTime list cannot be read": "one of its chapter lists cannot be read",
            "the Nero list cannot be read": "one of its chapter lists cannot be read",
            "no chapter would be left": "no chapter would be left",
            "the chapters cannot be put in order": "the chapters cannot be put in order",
            "the chapter times are too large for the Nero list": "the chapter times are too large for one of its chapter lists",
            "there are too many chapters for the Nero list": "there are too many chapters for one of its chapter lists",
        ]
        return words[reason] ?? notMendedForReasonUnknown
    }

    static let notMendedForReasonUnknown = "this file is put together in a way that cannot be mended"

    /// Why a file was not re-encoded, in plain words, from BookMend's.
    static func plainReencodeRefusal(_ reason: String) -> String {
        if reason.contains(", and the copy of the original at ") {
            return "the new file could not take its place, and a copy of the file as it was is left beside it"
        }
        let words = [
            "an earlier original is still kept beside this file":
                "the file as it was before an earlier re-encode is still beside it",
            "the rest of the book is not AAC-LC, so no part is re-encoded to it":
                "the rest of the book is in a format that files are not re-encoded to",
        ]
        if let plain = words[reason] { return plain }
        let known = [
            "MP3 books are not re-encoded", stillDiffers, "there is no sound track", "the sound cannot be read",
            "the sound could not be read through", "the new file cannot be written", "the new file could not be written",
            "the new file has no sound", "the new file does not decode cleanly", "the new file is not as long as the original",
            "the new file still has more than one format", "the chapters cannot be written",
            "the chapters do not read back as written",
        ]
        return known.contains(reason) ? reason : notReencoded
    }

    /// What BookMend says of a part it did re-encode, to no avail.
    static let stillDiffers = "the re-encoded part still differs from the rest of the book"
    static let notReencoded = "it could not be re-encoded"

    private static func plainDisagreement(_ detail: String) -> String? {
        if let m = detail.wholeMatch(of: #/QuickTime list has (\d+) chapters, Nero list (\d+)/#) {
            return "one of its two chapter lists has \(m.1) chapters, the other \(m.2)"
        }
        if let m = detail.wholeMatch(
            of: #/chapter (\d+) starts at (\d+:\d\d:\d\d) in the QuickTime list, (\d+:\d\d:\d\d) in the Nero list/#) {
            return "chapter \(m.1) starts at \(m.2) in one of its two chapter lists, \(m.3) in the other"
        }
        return nil
    }

    private static func plainChapters(_ detail: String, hasTwoLists: Bool) -> String? {
        if detail.wholeMatch(of: #/(?:QuickTime|Nero) list cannot be read/#) != nil {
            return hasTwoLists ? "one of its two chapter lists cannot be read" : "it cannot be read"
        }
        guard let m = detail.wholeMatch(
            of: #/(?:QuickTime|Nero) list: chapter (\d+) (starts after the end|starts before chapter \d+|has no length|has wrapped past 24 hours)/#)
        else { return nil }
        let what = m.2 == "has wrapped past 24 hours" ? "is counted from zero again after 24 hours" : String(m.2)
        return (hasTwoLists ? "in one of its two chapter lists, " : "") + "chapter \(m.1) \(what)"
    }

    private static func plainMissing(_ detail: String) -> String? {
        let known = #/(?:Track numbers? \d+(?:, \d+)*(?: and \d+ more)? missing(?: on disc \d+)?\.|The tags say \d+ parts(?: on disc \d+)? but only \d+ (?:file is|files are) there\.)(?: |$)/#
        var rest = detail[...]
        while !rest.isEmpty {
            guard let m = rest.prefixMatch(of: known) else { return nil }
            rest = rest[m.range.upperBound...]
        }
        // Files that give no disc number, in a book where others do.
        return detail.replacing(#/ on disc 0\b/#, with: " among the files with no disc number")
    }

    private static func plainOrder(_ detail: String) -> String? {
        let one = #/(?s)(?:Sorted plainly, ".+?" comes where ".+?" should|By track number ".+?" comes where ".+?" does by name|Track numbers start over at ".+?" with no disc number)\.(?: |$)/#
        var rest = detail[...]
        while !rest.isEmpty {
            guard let m = rest.prefixMatch(of: one) else { return nil }
            rest = rest[m.range.upperBound...]
        }
        return detail
    }

    /// The sound of a file as BookMend writes it: "mp4a.40.2, 44100 Hz, stereo".
    private struct Format {
        var codec: Substring
        var hertz: Substring
        var channels: Substring

        /// Nil for a kind of sound that has no name here.
        var name: String? {
            switch codec {
            case "mp3": "MP3"
            case "mp4a.40.2": "AAC"
            case "mp4a.40.5", "mp4a.40.29": "HE-AAC"
            case "alac": "Apple Lossless"
            default: nil
            }
        }

        /// "AAC, 44.1 kHz", and with the channels "AAC, 44.1 kHz, stereo".
        func words(withChannels: Bool) -> String? {
            guard let name else { return nil }
            var words = [name]
            if let hertz = Int(hertz), hertz > 0 {
                let whole = hertz / 1000
                var part = String(String(hertz % 1000 + 1000).dropFirst())
                while part.hasSuffix("0") { part.removeLast() }
                words.append(part.isEmpty ? "\(whole) kHz" : "\(whole).\(part) kHz")
            }
            if withChannels, channels != "0 channels" { words.append(String(channels)) }
            return words.joined(separator: ", ")
        }
    }

    private static func plainFormats(_ detail: String) -> String? {
        // One file that holds more than one format.
        if let m = detail.wholeMatch(of: #/(\d+) sample descriptions/#) { return "it holds \(m.1) formats" }

        guard let start = detail.prefixMatch(of: #/Most of the book is ([^,;()]+), (\d+) Hz, (mono|stereo|\d+ channels); /#),
              detail.hasSuffix(" differ.")
        else { return nil }
        let most = Format(codec: start.1, hertz: start.2, channels: start.3)
        var rest = detail[start.range.upperBound...].dropLast(" differ.".count)
        var files: [(path: Substring, format: Format)] = []
        let one = #/(?s)(.+?) \(([^,;()]+), (\d+) Hz, (mono|stereo|\d+ channels)\)(?:, |$)/#
        while !rest.isEmpty {
            guard let m = rest.prefixMatch(of: one) else { return nil }
            files.append((m.1, Format(codec: m.2, hertz: m.3, channels: m.4)))
            rest = rest[m.range.upperBound...]
        }
        guard !files.isEmpty else { return nil }

        let channelsDiffer = files.contains { $0.format.channels != most.channels }
        let mostWords = most.words(withChannels: channelsDiffer)
        let named = files.prefix(mostFilesNamed).map { file in
            let words = file.format.words(withChannels: file.format.channels != most.channels)
            // Two kinds that have the same name here are still not one format.
            let same = words == most.words(withChannels: false)
            return "\(file.path) is \((same ? nil : words) ?? "another format")"
        }
        let more = files.count - named.count
        let list = named.joined(separator: "; ") + (more > 0 ? "; and \(more) more differ" : "")
        return mostWords.map { "most of the book is \($0); \(list)" } ?? list
    }
}
