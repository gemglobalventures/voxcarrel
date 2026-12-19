import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// The "Read" list of the inspector: each time the book was finished, with a date to change,
/// "Date Unknown" and "Remove" on its line, and "Add a Reading…". A change applies at once,
/// as the read status does, and is not part of the inspector's Save.
struct ReadingsEditor: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var draft = ReadingDraft()
    /// Whose reading is being added; nil is the owner.
    @State private var reader: Int64?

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
                reader = nil
                adding = true
            }
            .help("Record another time you finished this book")
            .accessibilityIdentifier("inspector.addReading")
            .popover(isPresented: $adding) {
                ReadingPopover(
                    draft: $draft, confirm: "Add", allowsUnknown: true,
                    people: model.patrons.count > 1 ? model.patrons : [], reader: $reader
                ) {
                    adding = false
                } done: {
                    adding = false
                    let day = draft.chosen, person = reader
                    Task { await model.addReading(on: day, for: person) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector.readings")
    }
}

/// The time sat with the book, from the sessions brought in: there only when it has any.
struct TimeSpentOnBook: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let spent = model.timeSpentOnSelected {
            VStack(alignment: .leading, spacing: 2) {
                Text(ReadwiseText.timeSpentTitle)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 4)
                Text(spent.total)
                Text(spent.when)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("inspector.timeSpent")
        }
    }
}

/// The popover that asks for a day: a date picker, optionally a "Date unknown" tick,
/// "Cancel" and the confirming button.
private struct ReadingPopover: View {
    @Binding var draft: ReadingDraft
    let confirm: String
    let allowsUnknown: Bool
    /// Who the reading can be for, the owner first; empty when the library has one person.
    var people: [Patron] = []
    @Binding var reader: Int64?
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !people.isEmpty {
                Picker("For", selection: $reader) {
                    ForEach(people) { patron in
                        Text(patron.name).tag(patron.idUnlessOwner)
                    }
                }
                .accessibilityIdentifier("inspector.reading.for")
            }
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
        // The date and its buttons on one line where the inspector is wide enough, else the
        // buttons under the date: the date itself is never broken over two lines.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                date
                Spacer(minLength: 4)
                buttons
            }
            VStack(alignment: .leading, spacing: 2) {
                date
                HStack(spacing: 8) { buttons }
            }
            VStack(alignment: .leading, spacing: 2) {
                date
                buttons
            }
        }
        .font(.callout)
        .popover(isPresented: $setting) {
            ReadingPopover(draft: $draft, confirm: "Set", allowsUnknown: false, reader: .constant(nil)) {
                setting = false
            } done: {
                setting = false
                let day = draft.day
                Task { await model.changeReading(id: line.id, to: day) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(line.shown)
    }

    private var date: some View {
        Text(line.shown)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(line.date == nil ? .secondary : .primary)
    }

    @ViewBuilder private var buttons: some View {
        Button(line.date == nil ? "Set Date…" : "Change Date…") {
            draft = ReadingDraft(day: line.date ?? Date())
            setting = true
        }
        .buttonStyle(.link)
        .fixedSize()
        .accessibilityIdentifier(line.date == nil ? "inspector.reading.setDate" : "inspector.reading.changeDate")
        if line.date != nil {
            Button("Date Unknown") {
                Task { await model.changeReading(id: line.id, to: nil) }
            }
            .buttonStyle(.link)
            .fixedSize()
            .accessibilityIdentifier("inspector.reading.unknown")
        }
        Button("Remove") {
            Task { await model.removeReading(id: line.id) }
        }
        .buttonStyle(.link)
        .fixedSize()
        .accessibilityIdentifier("inspector.reading.remove")
    }
}
