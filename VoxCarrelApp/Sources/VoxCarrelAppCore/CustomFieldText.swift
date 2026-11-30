import Foundation
import VoxCarrelCore

/// A value of one of the owner's own fields as the text typed for it, and back.
public enum CustomFieldText {
    /// What is typed for a value.
    public static func text(for value: CustomValue?) -> String {
        switch value {
        case nil: ""
        case .text(let text): text
        case .names(let names): NameListText.text(from: names)
        case .number(let number): number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .yesNo(let said): said ? yes : no
        case .rating(let halves): halves % 2 == 0 ? String(halves / 2) : String(Double(halves) / 2)
        case .date(let day): day
        case .series(let name, let number): number.map { "\(name) #\($0)" } ?? name
        }
    }

    public static let yes = "Yes"
    public static let no = "No"

    /// What a text typed for a field of this kind comes to.
    public enum Read: Equatable {
        /// Nothing typed: the book has no value for the field.
        case none
        case value(CustomValue)
        /// Not something a field of this kind can hold, with why.
        case problem(String)
    }

    public static func read(_ text: String, as kind: CustomFieldKind, options: [String] = []) -> Read {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return .none }
        switch kind {
        case .text, .longText: return .value(.text(typed))
        case .choice:
            guard options.isEmpty || options.contains(typed) else { return .problem("Choose one of the list.") }
            return .value(.text(typed))
        case .names:
            let names = NameListText.names(from: typed)
            return names.isEmpty ? .none : .value(.names(names))
        case .number:
            guard let number = Double(typed.replacingOccurrences(of: ",", with: ".")), number.isFinite else {
                return .problem("A number, such as 3 or 9.99.")
            }
            return .value(.number(number))
        case .yesNo:
            switch typed.lowercased() {
            case "yes", "y", "true", "1": return .value(.yesNo(true))
            case "no", "n", "false", "0": return .value(.yesNo(false))
            default: return .problem("Yes or No.")
            }
        case .rating:
            guard let stars = Double(typed.replacingOccurrences(of: ",", with: ".")), stars >= 0, stars <= 5,
                  (stars * 2).rounded() == stars * 2
            else { return .problem("Stars from 0 to 5, by halves: 3.5.") }
            return stars == 0 ? .none : .value(.rating(Int(stars * 2)))
        case .date:
            return CustomValue.isDay(typed) ? .value(.date(typed)) : .problem("A day, written 2026-03-14.")
        case .series:
            guard let mark = typed.range(of: " #", options: .backwards) else { return .value(.series(name: typed, number: nil)) }
            let name = typed[..<mark.lowerBound].trimmingCharacters(in: .whitespaces)
            let number = typed[mark.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .problem("A series' name, then # and the number: Cosmere #2.") }
            return .value(.series(name: name, number: number.isEmpty ? nil : number))
        }
    }

    /// What to say under a field's box, for the kinds whose form is not plain.
    public static func hint(for kind: CustomFieldKind) -> String? {
        switch kind {
        case .names: "Separate with semicolons"
        case .date: "Written 2026-03-14"
        case .rating: "Stars, 0 to 5"
        case .series: "The name, then # and the number"
        case .text, .longText, .number, .yesNo, .choice: nil
        }
    }

    /// What a kind is called where the owner chooses one.
    public static func title(of kind: CustomFieldKind) -> String {
        switch kind {
        case .text: "Text"
        case .names: "Several names"
        case .longText: "Long text"
        case .number: "Number"
        case .yesNo: "Yes or no"
        case .rating: "Rating"
        case .date: "Date"
        case .choice: "One of a list"
        case .series: "Series"
        }
    }
}
