import SwiftUI
import VoxCarrelAppCore

/// The "Read" list of the inspector: each time the book was finished, with a date to change,
/// "Date Unknown" and "Remove" on its line, and "Add a Reading…". A change applies at once,
/// as the read status does, and is not part of the inspector's Save.
struct ReadingsEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Read")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(model.readingsOfSelected) { line in
                ReadingRow(line: line)
            }
            Button("Add a Reading…") {
                Task { await model.addReading(on: Date()) }
            }
            .help("Record another time you finished this book, on today’s date; change the date afterwards")
            .accessibilityIdentifier("inspector.addReading")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector.readings")
    }
}

private struct ReadingRow: View {
    @Environment(AppModel.self) private var model
    let line: ReadingLine

    var body: some View {
        HStack(spacing: 8) {
            if let date = line.date {
                DatePicker(
                    line.text,
                    selection: Binding(
                        get: { date },
                        set: { day in Task { await model.changeReading(id: line.id, to: day) } }),
                    displayedComponents: .date
                )
                .labelsHidden()
                .accessibilityLabel("Date finished")
                .accessibilityValue(line.text)
            } else {
                Text(line.text)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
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
