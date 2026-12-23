import Foundation
import VoxCarrelCore

/// The fields the owner defines for the books of the library: making, naming, ordering
/// and removing them. Their values are edited on each book, in the inspector.
extension AppModel {
    /// The owner's fields, in their order.
    public var customFields: [CustomField] { sidebar.fields }

    /// The fields the inspector shows: those of a kind this version knows.
    public var shownCustomFields: [CustomField] { customFields.filter { $0.kind != nil } }

    /// The kinds a field can be made as, in the order they are offered.
    public static let customFieldKinds: [CustomFieldKind] = [
        .text, .names, .longText, .number, .yesNo, .rating, .date, .choice, .series,
    ]

    /// A name for a field as it would be kept; nil for none, or for one another field has.
    func customFieldName(_ name: String, for id: Int64?) -> String? {
        guard let name = name.trimmedOrNil else { return nil }
        let taken = customFields.contains { $0.id != id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
        return taken ? nil : name
    }

    /// Whether a field of this name can be made.
    public func canAddCustomField(named name: String) -> Bool {
        isLibraryOpen && busyLabel == nil && customFieldName(name, for: nil) != nil
    }

    /// Makes a field, last among the others. A field that is one of a list starts with
    /// the choices given.
    public func addCustomField(named name: String, kind: CustomFieldKind, options: [String] = []) async {
        guard busyLabel == nil, worker != nil, let name = customFieldName(name, for: nil) else { return }
        await perform("Adding field…") { worker in
            try await worker.saveCustomField(CustomField(name: name, kind: kind, options: Self.choices(options)))
        }
    }

    /// Gives a field another name. Its values are untouched: they are kept by the field, not its name.
    public func renameCustomField(id: Int64, to name: String) async {
        guard busyLabel == nil, worker != nil, var field = customFields.first(where: { $0.id == id }),
              let name = customFieldName(name, for: id), name != field.name
        else { return }
        field.name = name
        let renamed = field
        await perform("Renaming field…") { worker in try await worker.saveCustomField(renamed) }
    }

    /// Sets the list a field is one of. A book whose value is no longer on the list keeps it.
    public func setChoices(_ options: [String], ofCustomField id: Int64) async {
        guard busyLabel == nil, worker != nil, var field = customFields.first(where: { $0.id == id }) else { return }
        let kept = Self.choices(options)
        guard kept != field.options else { return }
        field.options = kept
        let changed = field
        await perform("Changing field…") { worker in try await worker.saveCustomField(changed) }
    }

    /// Takes a field away, with what the books held for it. No file is touched.
    public func deleteCustomField(id: Int64) async {
        guard busyLabel == nil, worker != nil else { return }
        await perform("Removing field…") { worker in try await worker.deleteCustomField(id: id) }
        // Books ordered by a field that is gone are ordered by what they were before it.
        if let ordered = sort.fieldKey, !customFields.contains(where: { $0.key == ordered }) { sort.fieldKey = nil }
    }

    /// Moves a field one place up or down among the others.
    public func moveCustomField(id: Int64, up: Bool) async {
        var ids = customFields.compactMap(\.id)
        guard busyLabel == nil, worker != nil, let index = ids.firstIndex(of: id) else { return }
        let other = up ? index - 1 : index + 1
        guard ids.indices.contains(other) else { return }
        ids.swapAt(index, other)
        let ordered = ids
        await perform("Moving field…") { worker in try await worker.orderCustomFields(ordered) }
    }

    /// A list of choices as it is kept: each once, without the spaces around it.
    static func choices(_ options: [String]) -> [String] {
        var seen = Set<String>()
        return options.compactMap(\.trimmedOrNil).filter { seen.insert($0.lowercased()).inserted }
    }

    /// A field's list as one line to edit: "Keep; Lend".
    public static func choicesText(of field: CustomField) -> String {
        field.options.joined(separator: "; ")
    }

    /// The choices typed as one line, separated by semicolons.
    public static func choices(fromText text: String) -> [String] {
        choices(text.split(separator: ";").map(String.init))
    }
}
