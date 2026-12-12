import SwiftUI
import VoxCarrelAppCore

/// The "Read" list of the inspector: each time the book was finished, with a date to change,
/// "Date Unknown" and "Remove" on its line, and "Add a Reading…". A change applies at once,
/// as the read status does, and is not part of the inspector's Save.
struct ReadingsEditor: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var draft = ReadingDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Read")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(model.readingsOfSelected) { line in
                ReadingRow(line: line)
            }
            Button("Add a Reading…") {
                draft = ReadingDraft()
                adding = true
            }
            .help("Record another time you finished this book")
            .accessibilityIdentifier("inspector.addReading")
            .popover(isPresented: $adding) {
                ReadingPopover(draft: $draft, confirm: "Add", allowsUnknown: true) {
                    adding = false
                } done: {
                    adding = false
                    let day = draft.chosen
                    Task { await model.addReading(on: day) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector.readings")
    }
}

/// The popover that asks for a day: a date picker, optionally a "Date unknown" tick,
/// "Cancel" and the confirming button.
private struct ReadingPopover: View {
    @Binding var draft: ReadingDraft
    let confirm: String
    let allowsUnknown: Bool
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker("Date finished", selection: $draft.day, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .disabled(draft.isUnknown)
            if allowsUnknown {
                Toggle("Date unknown", isOn: $draft.isUnknown)
                    .accessibilityIdentifier("inspector.reading.unknownTick")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirm, action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 260)
    }
}

private struct ReadingRow: View {
    @Environment(AppModel.self) private var model
    let line: ReadingLine
    @State private var setting = false
    @State private var draft = ReadingDraft()

    var body: some View {
        HStack(spacing: 8) {
            Text(line.text)
                .foregroundStyle(line.date == nil ? .secondary : .primary)
            Spacer(minLength: 4)
            Button(line.date == nil ? "Set Date…" : "Change Date…") {
                draft = ReadingDraft(day: line.date ?? Date())
                setting = true
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("inspector.reading.setDate")
            .popover(isPresented: $setting) {
                ReadingPopover(draft: $draft, confirm: "Set", allowsUnknown: false) {
                    setting = false
                } done: {
                    setting = false
                    let day = draft.day
                    Task { await model.changeReading(id: line.id, to: day) }
                }
            }
            if line.date != nil {
                Button("Date Unknown") {
                    Task { await model.changeReading(id: line.id, to: nil) }
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("inspector.reading.unknown")
            }
            Button("Remove") {
                Task { await model.removeReading(id: line.id) }
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("inspector.reading.remove")
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
    }
}
