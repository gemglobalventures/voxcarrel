import Foundation

/// What Quill, Gleeman's raven, says about a year of reading: one odd, true fact about
/// the time listened, as Gleeman says it each week. The facts are Gleeman's.
public enum QuillFacts {
    public static let name = "Quill"

    enum Kind: CaseIterable { case heart, blinks, hair, bamboo, earth, paint, birthday, eggs }

    /// The fact for `year` (nil for all years), from the hours of finished audiobooks;
    /// with none, from the pages read; with neither, a line that says so. The kind of
    /// fact changes with the year.
    public static func year(seconds: Double, pages: Double, year: Int?) -> String {
        if seconds >= 60 {
            let kinds = Kind.allCases
            let index = (((year ?? 0) + 2) % kinds.count + kinds.count) % kinds.count
            return line(kinds[index], seconds: seconds)
        }
        if pages >= 1 {
            // A sheet of paper is about a tenth of a millimetre, and holds two pages.
            return "The \(pages.formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_GB")))) pages you read would make a stack of paper \(number(pages * 0.05 / 10)) cm high."
        }
        return "Nothing finished yet. \(name) is saving a fact for you."
    }

    static func line(_ kind: Kind, seconds: Double) -> String {
        let minutes = seconds / 60, hours = seconds / 3600
        switch kind {
        case .heart: return "Your heart beat about \(number(72 * minutes)) times to a story."
        case .blinks: return "You blinked around \(number(20 * minutes)) times and missed nothing."
        case .hair: return "Your hair grew \(number(0.35 * seconds / 86_400)) mm. Entirely to stories."
        case .bamboo: return "A bamboo plant grew \(number(91 * seconds / 86_400)) cm while you listened. Show-off."
        case .earth:
            return "The Earth carried you \(number(107_000 * hours)) km around the Sun while you listened, and you didn't even notice."
        case .paint:
            let times = Int(hours.rounded())
            return times < 1 ? "Long enough to watch paint start to dry. You chose better."
                : "Long enough to watch paint dry \(times == 1 ? "once" : "\(number(Double(times))) times"). You chose better."
        case .birthday: return "That's \(number(seconds / 10)) rounds of Happy Birthday. You're welcome."
        case .eggs:
            let eggs = Int((minutes / 10).rounded())
            return eggs < 1 ? "Not quite long enough to boil an egg. Nearly."
                : "You could have boiled \(number(Double(eggs))) \(eggs == 1 ? "egg" : "eggs"), and forgotten every one."
        }
    }

    /// As people say numbers: 27,000 not 27,360; 3 not 3.1; 0.6 when it is under one.
    static func number(_ value: Double) -> String {
        if value < 0.05 { return "0.1" }
        if value < 0.95 { return String(format: "%.1f", (value * 10).rounded() / 10) }
        var whole = value.rounded()
        if whole >= 1000 {
            let digits = Double(Int(log10(whole)) - 1)
            let step = pow(10, digits)
            whole = (whole / step).rounded() * step
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_GB")
        return f.string(from: NSNumber(value: whole)) ?? String(Int(whole))
    }
}
