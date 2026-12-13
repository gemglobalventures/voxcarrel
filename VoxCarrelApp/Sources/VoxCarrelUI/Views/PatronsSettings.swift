import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// The people of the open library: adding, renaming and removing them.
struct PatronsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var newName = ""
    @State private var renaming: Patron?
    @State private var renameText = ""
    @State private var removing: Patron?

    var body: some View {
        Form {
            if model.isLibraryOpen {
                Section {
                    Text(PatronsText.intro)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    ForEach(model.patrons) { patron in
                        HStack {
                            Text(patron.name)
                            Spacer()
                            Button(PatronsText.rename) {
                                renameText = patron.name
                                renaming = patron
                            }
                            .accessibilityIdentifier("settings.people.rename.\(patron.id)")
                            if !patron.isOwner {
                                Button(PatronsText.remove) { removing = patron }
                                    .accessibilityIdentifier("settings.people.remove.\(patron.id)")
                            }
                        }
                    }
                    HStack {
                        TextField(PatronsText.nameField, text: $newName)
                            .onSubmit(add)
                            .accessibilityIdentifier("settings.people.name")
                        Button(PatronsText.add, action: add)
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("settings.people.add")
                    }
                }
            } else {
                Text(PatronsText.noLibrary)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
        .fixedSize(horizontal: false, vertical: true)
        .alert(
            renaming.map { PatronsText.renamePrompt($0.name) } ?? "",
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
        ) {
            TextField(PatronsText.nameField, text: $renameText)
            Button(PatronsText.rename.replacingOccurrences(of: "…", with: "")) {
                if let patron = renaming {
                    let name = renameText
                    Task { await model.renamePatron(id: patron.id, to: name) }
                }
                renaming = nil
            }
            Button(PatronsText.cancel, role: .cancel) { renaming = nil }
        }
        .confirmationDialog(
            removing.map { PatronsText.removeTitle($0.name) } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button(PatronsText.confirmRemove, role: .destructive) {
                if let patron = removing { Task { await model.removePatron(id: patron.id) } }
                removing = nil
            }
            Button(PatronsText.cancel, role: .cancel) { removing = nil }
        } message: {
            if let patron = removing { Text(PatronsText.removalWarning(patron.name)) }
        }
    }

    private func add() {
        let name = newName
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // What was typed stays until the person is added, so a refused name can be mended.
        Task {
            if await model.addPatron(named: name), newName == name { newName = "" }
        }
    }
}
