import SwiftUI
import VoxCarrelAppCore

/// The chapters a mend would write, shown before anything is written.
struct MendChaptersSheet: View {
    let model: AppModel
    let sheet: MendChapters

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sheet.heading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mend.chapters.heading")
            Text(sheet.note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("mend.chapters.note")
            List {
                ForEach(sheet.files) { file in
                    Section(file.name) {
                        ForEach(Array(file.lines.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(line.startText)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 60, alignment: .trailing)
                                Text(line.title)
                                    .lineLimit(2)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(height: 260)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 1)
            }
            .accessibilityIdentifier("mend.chapters.list")
            HStack {
                Spacer()
                Button(MendText.cancel) { model.cancelChapters() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("mend.chapters.cancel")
                Button(sheet.writeTitle) { Task { await model.writeChapters() } }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("mend.chapters.write")
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled()
    }
}

/// The choice of an order for a book's parts, with what is to be known before it is done.
struct PartsOrderSheet: View {
    let model: AppModel
    let sheet: PartsToOrder

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(MendText.orderHeading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mend.parts.heading")
            Text(MendText.orderNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(sheet.placesNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("mend.parts.places")
            Picker(selection: Binding(get: { sheet.order }, set: { model.choosePartsOrder($0) })) {
                ForEach(sheet.orders, id: \.self) { Text($0.title).tag($0) }
            } label: {
                EmptyView()
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("mend.parts.order")
            if let note = sheet.noTracksNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mend.parts.noTracks")
            }
            List(Array(sheet.names.enumerated()), id: \.offset) { index, name in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, alignment: .trailing)
                    Text(name)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
            }
            .listStyle(.inset)
            .frame(height: 220)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 1)
            }
            .accessibilityIdentifier("mend.parts.list")
            ForEach(Array(sheet.warnings.enumerated()), id: \.offset) { index, warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mend.parts.warning.\(index)")
            }
            HStack {
                Spacer()
                Button(MendText.cancel) { model.cancelPartsOrder() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("mend.parts.cancel")
                Button(MendText.orderButton) { Task { await model.putPartsInOrder(order: sheet.order) } }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("mend.parts.write")
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled()
    }
}
